require 'digest'

# The user's say over AI edits: Yes/No boxes that stay valid until they are answered, and the
# auto-approve run with the parts it made. Plain Ruby apart from UI.messagebox and UI.inputbox:
# tests/test_approvals.rb runs without SketchUp.
module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[AUTO_APPROVE_CHOICES AUTO_APPROVE_RUBY_SECONDS].each { |c| remove_const(c) if const_defined?(c, false) }
  AUTO_APPROVE_CHOICES = { '30 minutes' => 30 * 60, '2 hours' => 2 * 3600, '8 hours' => 8 * 3600 }.freeze
  # A longer run is for building overnight with the checked tools. Scripts can do anything the
  # user can, so they stop running unasked after this long whatever was chosen.
  AUTO_APPROVE_RUBY_SECONDS = 30 * 60

  # Parts made while auto-approve is on, each with a fingerprint of how the edit left it. Only
  # these can be deleted without asking, and only while the fingerprint still matches: anything
  # the user moved, painted or drew in since then is theirs too, so the question comes back.
  class RunParts
    %i[CREATING_TOOLS MAX_PIECES].each { |c| remove_const(c) if const_defined?(c, false) }
    # Not group_entities, transform_entities or run_ruby: those can wrap or touch the user's own parts.
    CREATING_TOOLS = %w[create_boxes create_extrusions create_walls create_finishes create_mesh create_curves follow_me clone_entities
                        place_component place_entourage place_objects annotate_plans extrude_svg].freeze
    # A detailed library tree can hold a million edges; reading 250,000 takes about 1.5 s. Past this many pieces in one pass a part is
    # not remembered, which only means deleting it asks.
    MAX_PIECES = 250_000

    def initialize
      @prints = {}
      @containers = {}
    end

    def size
      @prints.size
    end

    def record(entities)
      cache = {}
      @left = MAX_PIECES
      entities.each do |e|
        print = print_of(e, cache)
        @prints[e.persistent_id.to_s] = print if print
      end
    end

    # A house, storey or tag group this run made to hold its parts.
    def record_container(group)
      @containers[group.persistent_id.to_s] = shell(group)
    end

    def untouched?(entities)
      cache = {}
      @left = MAX_PIECES
      !entities.empty? && entities.all? { |e| own?(e, cache) }
    end

    # A part the user brings back with Undo after a delete is kept on purpose: ask next time.
    def forget(ids)
      ids.each do |id|
        @prints.delete(id.to_s)
        @containers.delete(id.to_s)
      end
    end

    private

    # A container counts as made by this run while it is where it was put and holds nothing but parts of this run.
    def own?(entity, cache)
      id = entity.persistent_id.to_s
      return @prints[id] == print_of(entity, cache) if @prints.key?(id)
      return false unless @containers.key?(id) && @containers[id] == shell(entity)

      entity.definition.entities.all? { |e| e.respond_to?(:definition) && own?(e, cache) }
    end

    def shell(entity)
      [entity.name.to_s, label(entity.layer), label(entity.material), entity.hidden?, entity.locked?, entity.transformation.to_a.map { |v| v.round(5) }]
    end

    def print_of(entity, cache)
      inside = contents(entity.definition, cache)
      return nil unless inside

      Digest::SHA256.hexdigest([*shell(entity), inside].inspect)
    end

    def contents(definition, cache)
      return cache[definition] if cache.key?(definition)

      @left -= definition.entities.length
      return cache[definition] = nil if @left.negative?

      pieces = definition.entities.map { |e| piece(e, cache) }
      cache[definition] = pieces.include?(nil) ? nil : Digest::SHA256.hexdigest(pieces.sort.join("\n"))
    end

    def piece(entity, cache)
      if entity.respond_to?(:definition)
        inner = print_of(entity, cache)
        inner && "i#{inner}"
      elsif entity.respond_to?(:area)
        "f#{entity.area.round(4)}|#{label(entity.material)}|#{label(entity.back_material)}|#{label(entity.layer)}|#{point(entity.bounds.center)}"
      elsif entity.respond_to?(:length)
        "e#{entity.length.to_f.round(4)}|#{point(entity.bounds.center)}"
      else
        "o#{entity.class}"
      end
    end

    def point(pt)
      pt.to_a.map { |v| v.to_f.round(3) }.join(',')
    end

    def label(thing)
      thing ? thing.name.to_s : ''
    end
  end

  def self.auto_approve?
    !@auto_approve_until.nil? && Time.now < @auto_approve_until
  end

  def self.auto_approve_ruby?
    auto_approve? && Time.now < @auto_approve_since + AUTO_APPROVE_RUBY_SECONDS
  end

  def self.end_auto_approve
    @auto_approve_until = nil
    @auto_approve_since = nil
    @run_parts = nil
  end

  # Auto-approve: one opt-in for a whole build. It turns off after the time the user picks, on
  # file switch, on Stop bridge and when SketchUp closes. Only the user can turn it on.
  def self.toggle_auto_approve
    return end_auto_approve if auto_approve?

    picked = UI.inputbox(['Run without asking for:'], [AUTO_APPROVE_CHOICES.keys.first], [AUTO_APPROVE_CHOICES.keys.join('|')], 'Auto-approve AI edits')
    seconds = picked && AUTO_APPROVE_CHOICES[picked.first]
    return unless seconds

    msg = "Auto-approve AI edits in this file for #{picked.first}?\n\n" \
          "Create, modify, material, group, transform, clone and tag commands will run without asking.\n" \
          "Delete runs without asking only for parts made during this time that nobody has changed since. " \
          "Deleting anything else, and every Solid Boolean, still asks.\n" \
          "#{seconds > AUTO_APPROVE_RUBY_SECONDS ? "Ruby scripts, if you allow them, ask again after 30 minutes.\n" : ''}" \
          "It also turns off when you open or create another file, or stop the bridge.\n" \
          'Every edit can still be undone with Ctrl+Z.'
    return unless UI.messagebox(msg, MB_YESNO) == IDYES

    end_auto_approve
    @run_parts = RunParts.new
    @auto_approve_since = Time.now
    @auto_approve_until = @auto_approve_since + seconds
  end

  def self.confirm_edit(message, always_ask: false)
    return true if auto_approve? && !always_ask
    # The parts of a library door, drawn into its own new component: the user has said yes to the door.
    return true if @unit_entities && !always_ask

    ask_user(message)
  end

  # The box stays valid however long the user takes: the time it is open does not count towards the
  # request's deadline, so Yes always runs the edit it describes. While it is open the model cannot
  # change, and poll tells AI clients that SketchUp is waiting (see poll).
  def self.ask_user(message)
    opened = Time.now
    @prompt = { title: message.lines.first.to_s.strip[0, 160], opened: opened }
    UI.messagebox(message, MB_YESNO) == IDYES
  ensure
    @prompt = nil
    @current_request['deadline'] = @current_request['deadline'].to_f + (Time.now - opened) if @current_request && @current_request.key?('deadline')
  end

  def self.waiting_note
    return nil unless @prompt

    "SketchUp is waiting for the user: a Yes/No box is open (\"#{@prompt[:title]}\", #{(Time.now - @prompt[:opened]).round} s). " \
      'Ask the user to answer it in the SketchUp window. The box does not expire: Yes runs that edit, No cancels it.'
  end

  # Remembers what an edit built while auto-approve is on. Never lets bookkeeping break an edit.
  def self.remember_run_parts(model, tool, result)
    return unless auto_approve? && @run_parts && RunParts::CREATING_TOOLS.include?(tool)
    return if result.is_a?(Hash) && result['replayed']

    found = Receipts.created_ids(result).map { |id| model.find_entity_by_persistent_id(id.to_i) }
    @run_parts.record(found.select { |e| e && e.valid? && e.respond_to?(:definition) })
  rescue StandardError => e
    warn "[AI Sketch Bridge] Could not note the new parts: #{e.class}: #{e.message}"
  end

  # True when every part to delete was made by this auto-approved run and is still as it was left.
  def self.run_made_all?(entities)
    auto_approve? && !@run_parts.nil? && @run_parts.untouched?(entities)
  rescue StandardError
    false
  end
end
