require 'json'
require 'digest'
require 'time'

# Write receipts: a small journal, kept next to the bridge session files (never in the model, so it
# does not mark the file modified or add Undo steps), of every editing request:
#   id, tool, request hash, model token, started, committed / rolled_back, created ids, time.
# It is written before the edit starts and again when it ends. When an AI client times out it can
# look the id up (model_info receipt_id) instead of sending the command again, and a request sent
# again with the same request_id gets the old receipt back and builds nothing.
# Plain Ruby, no SketchUp calls: tests/test_receipts.rb runs without SketchUp.
module AISketchBridge
  module Receipts
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[ID_RE MAX_ENTRIES MAX_IDS MAX_ERROR FILE_NAME EDIT_TOOLS ID_KEYS].each { |c| remove_const(c) if const_defined?(c, false) }
    ID_RE = /\A[0-9a-f]{32}\z/.freeze
    MAX_ENTRIES = 200
    MAX_IDS = 500
    MAX_ERROR = 300
    FILE_NAME = 'receipts.json'
    EDIT_TOOLS = %w[create_boxes create_extrusions create_walls create_finishes hide_seams edit_openings fit_to_part place_doors create_mesh create_curves setup_tags follow_me boolean_solid
                    apply_materials group_entities transform_entities clone_entities delete_entities place_component
                    create_section update_section create_scene_set create_build_scenes create_key_board place_entourage run_ruby extrude_svg
                    save_project edit_plan2d place_objects annotate_plans].freeze
    ID_KEYS = %w[id created created_ids ids results clones placements sections].freeze

    class Error < StandardError; end

    def self.edit_tool?(tool)
      EDIT_TOOLS.include?(tool)
    end

    def self.valid_id?(id)
      id.is_a?(String) && ID_RE.match?(id)
    end

    # Hash of what the request asks for: the tool and its arguments, without the deadline and ids.
    def self.request_hash(request)
      body = request.reject { |k, _| %w[deadline request_id].include?(k) }
      Digest::SHA256.hexdigest(JSON.generate(canonical(body)))
    end

    def self.canonical(value)
      case value
      when Hash then value.map { |k, v| [k.to_s, canonical(v)] }.sort_by(&:first)
      when Array then value.map { |v| canonical(v) }
      else value
      end
    end

    # Persistent ids of the parts an edit made, as its result lists them.
    def self.created_ids(result, out = [], depth = 0)
      return out if depth > 5 || out.size >= MAX_IDS

      case result
      when Hash
        result.each do |k, v|
          if k.to_s == 'id' && (v.is_a?(String) || v.is_a?(Integer)) && v.to_s =~ /\A\d+\z/
            out << v.to_s
          elsif ID_KEYS.include?(k.to_s)
            if v.is_a?(Array) && v.all? { |x| x.is_a?(String) || x.is_a?(Integer) }
              v.each { |x| out << x.to_s if x.to_s =~ /\A\d+\z/ }
            else
              created_ids(v, out, depth + 1)
            end
          end
        end
      when Array
        result.each { |v| created_ids(v, out, depth + 1) }
      end
      out.uniq!
      out.first(MAX_IDS)
    end

    class Journal
      attr_reader :path

      def initialize(path, clock: -> { Time.now })
        @path = path
        @clock = clock
      end

      def entries
        return [] unless File.file?(@path) && !File.symlink?(@path) && File.size(@path) <= 2 * 1024 * 1024

        data = JSON.parse(File.read(@path, encoding: 'UTF-8'))
        data.is_a?(Array) ? data.select { |e| e.is_a?(Hash) && Receipts.valid_id?(e['id']) } : []
      rescue JSON::ParserError, SystemCallError
        []
      end

      def lookup(id)
        raise ArgumentError, 'receipt_id must be 32 lowercase hex characters.' unless Receipts.valid_id?(id)

        entries.reverse.find { |e| e['id'] == id }
      end

      # Runs the block once for this request id and records how it ended. A request id seen before
      # returns the old receipt with replayed: true and does not run the block.
      def run(id, tool, request, model_token)
        raise ArgumentError, 'request_id must be 32 lowercase hex characters.' unless Receipts.valid_id?(id)

        digest = Receipts.request_hash(request)
        old = lookup(id)
        if old
          unless old['request_sha256'] == digest && old['tool'] == tool
            raise Error, "request_id #{id} was already used for a different request (#{old['tool']}). Use a new request_id."
          end

          return { 'replayed' => true, 'receipt' => old,
                   'note' => replay_note(old) }
        end

        entry = { 'id' => id, 'tool' => tool, 'request_sha256' => digest, 'model_token' => model_token.to_s,
                  'state' => 'started', 'started_at' => now, 'finished_at' => nil, 'seconds' => nil,
                  'created_ids' => [], 'error' => nil }
        save(entries << entry)
        started = @clock.call.to_f
        begin
          result = yield
        rescue Exception => e # rubocop:disable Lint/RescueException
          finish(id, 'rolled_back', started, error: e.message.to_s[0, MAX_ERROR])
          raise
        end
        ids = Receipts.created_ids(result)
        finish(id, 'committed', started, created_ids: ids)
        result
      end

      def replay_note(old)
        case old['state']
        when 'committed'
          'This request already ran and was committed: nothing was built again. The ids it made are in receipt.created_ids.'
        when 'rolled_back'
          "This request already ran and was undone (#{old['error']}): nothing was built. Fix the request and send it with a new request_id."
        else
          'This request started but did not report an end (SketchUp may have stopped): inspect the model before sending anything new.'
        end
      end

      private

      def now
        @clock.call.utc.iso8601(3)
      end

      def finish(id, state, started, created_ids: [], error: nil)
        list = entries
        entry = list.reverse.find { |e| e['id'] == id }
        return unless entry

        entry['state'] = state
        entry['finished_at'] = now
        entry['seconds'] = (@clock.call.to_f - started).round(2)
        entry['created_ids'] = created_ids
        entry['error'] = error
        save(list)
      end

      def save(list)
        list = list.last(MAX_ENTRIES)
        dir = File.dirname(@path)
        return unless File.directory?(dir)

        tmp = "#{@path}.#{Process.pid}.tmp"
        File.write(tmp, JSON.generate(list), encoding: 'UTF-8')
        File.rename(tmp, @path)
      rescue SystemCallError
        nil
      end
    end
  end
end
