require 'json'

module AISketchBridge
  # What create_walls was asked to build stays in the .skp, so any later check, in any chat, can hold the
  # model against the approved plan again: every wall and column, its box and its openings.
  # The comparison is plain Ruby: tests/test_plan_check.rb.
  module PlanCheck
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[DICT KEY TOL MAX_ROWS SIDES EDGES].each { |c| remove_const(c) if const_defined?(c, false) }
    DICT = 'ai_sketch_bridge_project'
    KEY = 'plan'
    TOL = 1.0
    MAX_ROWS = 40
    SIDES = %w[left front bottom right back top].freeze
    EDGES = %w[from to sill head].freeze

    class << self
      # A plan entry: { 'id', 'entity', 'box' => [x0, y0, z0, x1, y1, z1], 'openings' => [[from, to, sill, head], ...] }
      def openings(rows)
        rows.map { |r| r.values_at('from_mm', 'to_mm', 'sill_mm', 'head_mm') }
      end

      def stored(model)
        raw = model.get_attribute(DICT, KEY)
        list = raw.is_a?(String) && !raw.empty? ? JSON.parse(raw) : []
        list.is_a?(Array) ? list.select { |e| e.is_a?(Hash) && e['box'].is_a?(Array) && e['box'].size == 6 } : []
      rescue JSON::ParserError
        []
      end

      # Runs inside the operation of the edit it belongs to, so Undo takes both back.
      def remember(model, entries)
        ids = entries.map { |e| e['id'] }
        write(model, stored(model).reject { |e| ids.include?(e['id']) } + entries)
      end

      # edit_openings changes the plan on purpose: the new openings are the approved ones from now on.
      def change_openings(model, entity_id, rows)
        list = stored(model)
        entry = list.find { |e| e['entity'] == entity_id }
        return unless entry

        entry['openings'] = openings(rows)
        write(model, list)
      end

      # measured: id => { box:, openings: (nil when it cannot be read), entity: } for the parts that were found.
      def report(plan, measured)
        shift = common_shift(plan, measured)
        fail = []
        missing = []
        unread = []
        plan.each do |entry|
          now = measured[entry['id']]
          next missing << entry['id'] unless now

          found = differences(entry, now, shift)
          fail << { 'id' => entry['id'], 'entity_id' => now[:entity], 'differences' => found } if found.any?
          unread << entry['id'] if now[:openings].nil? && entry['openings'].any?
        end
        out = { 'parts' => plan.size, 'openings' => plan.sum { |e| e['openings'].size }, 'pass' => plan.size - fail.size - missing.size,
                'fail_count' => fail.size, 'fail' => fail.first(MAX_ROWS), 'missing' => missing.first(MAX_ROWS), 'missing_count' => missing.size }
        out['openings_not_read'] = unread.first(MAX_ROWS) if unread.any?
        out['whole_plan_moved_mm'] = shift.map { |v| v.round(1) } if shift.any? { |v| v.abs > TOL }
        out
      end

      def differences(entry, now, shift = [0.0, 0.0, 0.0])
        out = []
        entry['box'].zip(now[:box], SIDES).each_with_index do |(want, is, side), i|
          d = is - want - shift[i % 3]
          out << "#{side} #{sign(d)} mm" if d.abs > TOL
        end
        return out unless now[:openings]

        left = now[:openings].dup
        # Pair each planned opening with the one that overlaps it most, so a moved door reads as moved.
        lost = entry['openings'].reject do |want|
          match = left.max_by { |is| overlap(want, is) }
          next false unless match && overlap(want, match).positive?

          left.delete_at(left.index(match))
          off = EDGES.each_with_index.map { |edge, k| (d = match[k] - want[k]).abs > TOL ? "#{edge} #{sign(d)}" : nil }.compact
          out << "opening #{label(want)}: #{off.join(', ')} mm" if off.any?
          true
        end
        lost.each { |o| out << "opening #{label(o)} is not there" }
        left.each { |o| out << "opening #{label(o)} is not in the plan" }
        out
      end

      private

      def write(model, list)
        model.set_attribute(DICT, KEY, JSON.generate(list))
      end

      def sign(value)
        format('%+g', value.round(1))
      end

      def label(o)
        "#{o[0].round}-#{o[1].round}"
      end

      def overlap(a, b)
        w = [a[1], b[1]].min - [a[0], b[0]].max
        h = [a[3], b[3]].min - [a[2], b[2]].max
        w.positive? && h.positive? ? w * h : 0
      end

      # A house moved as a whole still matches its plan: most parts are then off by the same distance.
      def common_shift(plan, measured)
        moves = plan.map { |e| (m = measured[e['id']]) && (0..2).map { |k| m[:box][k] - e['box'][k] } }.compact
        return [0.0, 0.0, 0.0] if moves.size < 3

        middle = (0..2).map { |k| moves.map { |m| m[k] }.sort[moves.size / 2] }
        same = moves.count { |m| (0..2).all? { |k| (m[k] - middle[k]).abs <= TOL } }
        same >= moves.size * 0.6 ? middle : [0.0, 0.0, 0.0]
      end
    end

    # nil when nothing was built with create_walls. A part is found by its id, or by a name only one part has.
    def self.check(model)
      plan = stored(model)
      return nil if plan.empty?

      pairs = AISketchBridge.collect_instances_with_tr(model.entities)
      by_id = pairs.to_h { |e, tr| [e.persistent_id.to_s, [e, tr]] }
      by_name = pairs.group_by { |e, _| e.name.to_s }
      measured = {}
      plan.each do |entry|
        named = by_name[entry['id']] || []
        entity, tr = by_id[entry['entity']] || (named.size == 1 ? named.first : nil)
        next unless entity

        box = AISketchBridge.world_bounds_mm(entity, tr)
        wall = AISketchBridge.read_wall(entity, tr)
        measured[entry['id']] = { box: box['min'] + box['max'], entity: entity.persistent_id.to_s, openings: wall && openings(WallOpenings.rows(wall[:state][:openings])) }
      end
      report(plan, measured)
    end
  end
end
