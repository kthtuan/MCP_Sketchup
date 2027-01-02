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
      # A plan entry: { 'id', 'entity', 'house', 'origin' => [x, y], 'box' => [x0, y0, z0, x1, y1, z1], 'openings' => [[from, to, sill, head], ...] }
      # house is the top group the walls were built in. Parts of one house belong together: an id is used once in it,
      # and it may be moved as one. Another house in the same file has nothing to do with that.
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
        again = entries.map { |e| e.values_at('house', 'id') }
        kept = stored(model).reject { |e| again.include?(e.values_at('house', 'id')) }
        # A house deleted before it is built again starts afresh, also when its parts now have other ids.
        kept = kept.group_by { |e| e['house'] }.reject do |house, old|
          entries.any? { |e| e['house'] == house } && old.none? { |e| model.find_entity_by_persistent_id(e['entity'].to_i) }
        end.values.flatten
        write(model, kept + entries)
      end

      # Parts that became other entities when their group was parted from its copies: { id => entity }.
      def renew(model, house, ids)
        write(model, stored(model).each { |e| e['entity'] = ids[e['id']] if e['house'] == house && ids[e['id']] })
      end

      # The 2D plan took these parts out of the house.
      def forget(model, house, ids)
        write(model, stored(model).reject { |e| e['house'] == house && ids.include?(e['id']) })
      end

      # The 2D plan drew a part of a house it did not build again, in one or more pieces, or took it away.
      def swap(model, entity_id, groups)
        list = stored(model)
        entry = list.find { |e| e['entity'] == entity_id }
        return unless entry

        back = AISketchBridge.path_transform(model, entry['house'] ? [entry['house']] : []).inverse
        places = AISketchBridge.collect_instances_with_tr(model.entities).to_h { |e, tr| [e.persistent_id, tr] }
        fresh = groups.each_with_index.map do |g, i|
          tr = back * (places[g.persistent_id] || IDENTITY)
          box = AISketchBridge.world_bounds_mm(g, tr)
          wall = AISketchBridge.read_wall(g, tr)
          entry.merge('id' => i.zero? ? entry['id'] : "#{entry['id']}.#{i + 1}", 'entity' => g.persistent_id.to_s, 'box' => box['min'] + box['max'], 'openings' => wall ? openings(WallOpenings.rows(wall[:state][:openings])) : [])
        end
        at = list.index(entry)
        list[at, 1] = fresh
        write(model, list)
      end

      # edit_openings changes the plan on purpose: the new openings are the approved ones from now on.
      def change_openings(model, entity_id, rows)
        list = stored(model)
        entry = list.find { |e| e['entity'] == entity_id }
        return unless entry

        entry['openings'] = openings(rows)
        write(model, list)
      end

      # fit_to_part cuts a wall to the part above it on purpose: its new box is the approved one.
      def change_box(model, entity, tr)
        list = stored(model)
        entry = list.find { |e| e['entity'] == entity.persistent_id.to_s }
        return unless entry

        box = AISketchBridge.world_bounds_mm(entity, AISketchBridge.path_transform(model, entry['house'] ? [entry['house']] : []).inverse * tr)
        entry['box'] = box['min'] + box['max']
        write(model, list)
      end

      # measured: [house, id] => { box:, openings: (nil when it cannot be read), entity: } for the parts that were found,
      # in the axes of their house. places: house => { 'mm' => [x, y, z], 'rotated_deg' => } (rotated_deg only when turned) for a house group that was moved or turned.
      def report(plan, measured, places = {})
        fail = []
        missing = []
        unread = []
        moved = []
        removed = []
        houses = plan.group_by { |e| e['house'] }
        houses.each do |house, entries|
          within = house && houses.size > 1 ? { 'in' => house } : {}
          found = entries.select { |e| measured[e.values_at('house', 'id')] }
          # Nothing of it is left: deleted as a whole, which is told but is not a fault of the parts that remain.
          next removed << { 'in' => house, 'parts' => entries.size } if found.empty?

          missing.concat((entries - found).map { |e| within.any? ? "#{house} / #{e['id']}" : e['id'] })
          off, move = best_place(found, measured)
          move = move.map { |v| v.abs > TOL ? v : 0.0 }
          stands = places[house] || {}
          if stands.any? || move.any? { |v| v != 0 }
            # The axes of a turned house may stand far from it, so their distance would only mislead.
            how = stands['rotated_deg'] ? {} : { 'mm' => (stands['mm'] || [0.0, 0.0, 0.0]).zip(move).map { |a, b| (a + b).round(1) } }
            moved << within.merge(stands.slice('rotated_deg'), how)
          end
          fail.concat(off.map { |f| f.merge(within) })
          unread.concat(found.select { |e| e['openings'].any? && measured[e.values_at('house', 'id')][:openings].nil? }.map { |e| e['id'] })
        end
        out = { 'parts' => plan.size, 'openings' => plan.sum { |e| e['openings'].size }, 'pass' => plan.size - fail.size - missing.size - removed.sum { |r| r['parts'] },
                'fail_count' => fail.size, 'fail' => fail.first(MAX_ROWS), 'missing' => missing.first(MAX_ROWS), 'missing_count' => missing.size }
        out['openings_not_read'] = unread.first(MAX_ROWS) if unread.any?
        out['deleted_as_a_whole'] = removed if removed.any?
        out['moved_as_a_whole'] = moved if moved.any?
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

      # A house moved as a whole still matches its plan. It is held against the plan where it was built, where most of
      # it stands now, and by the coordinates of the drawing (a storey added after the move has another origin_mm);
      # the place where most parts fit counts. Returns the parts that do not fit there and how far the house moved.
      def best_place(found, measured)
        now = found.map { |e| measured[e.values_at('house', 'id')] }
        built = found.map { [0.0, 0.0, 0.0] }
        drawn = found.map { |e| [*(e['origin'] || [0, 0]), 0].map { |v| -v.to_f } }
        places = [[built, [0.0, 0.0, 0.0]]]
        [built, drawn].each do |offsets|
          shift = common_shift(found, now, offsets)
          places << [offsets.map { |o| o.zip(shift).map(&:sum) }, shift.zip(offsets[0]).map(&:sum)] if shift
        end
        places.map do |shifts, move|
          off = found.each_with_index.map do |e, i|
            list = differences(e, now[i], shifts[i])
            { 'id' => e['id'], 'entity_id' => now[i][:entity], 'differences' => list } if list.any?
          end
          [off.compact, move]
        end.min_by.with_index { |(off, _), i| [off.size, i] }
      end

      # The distance most parts are off by, or nil.
      def common_shift(found, now, offsets)
        return nil if found.size < 3

        moves = found.each_with_index.map { |e, i| (0..2).map { |k| now[i][:box][k] - e['box'][k] - offsets[i][k] } }
        middle = (0..2).map { |k| moves.map { |m| m[k] }.sort[moves.size / 2] }
        same = moves.count { |m| (0..2).all? { |k| (m[k] - middle[k]).abs <= TOL } }
        same * 2 > moves.size ? middle : nil
      end
    end

    # nil when nothing was built with create_walls. A part is found by its id, or by a name only one part has.
    def self.check(model)
      plan = stored(model)
      return nil if plan.empty?

      axes = Hash.new { |h, house| h[house] = AISketchBridge.path_transform(model, house ? [house] : []) }
      pairs = AISketchBridge.collect_instances_with_tr(model.entities)
      by_id = pairs.to_h { |e, tr| [e.persistent_id.to_s, [e, tr]] }
      by_name = pairs.group_by { |e, _| e.name.to_s }
      taken = plan.map { |e| e['entity'] }
      measured = {}
      plan.each do |entry|
        # A wall of another house may carry the same name.
        named = (by_name[entry['id']] || []).reject { |e, _| taken.include?(e.persistent_id.to_s) }
        entity, tr = by_id[entry['entity']] || (named.size == 1 ? named.first : nil)
        next unless entity

        tr = axes[entry['house']].inverse * tr
        box = AISketchBridge.world_bounds_mm(entity, tr)
        wall = AISketchBridge.read_wall(entity, tr)
        measured[entry.values_at('house', 'id')] = { box: box['min'] + box['max'], entity: entity.persistent_id.to_s, openings: wall && openings(WallOpenings.rows(wall[:state][:openings])) }
      end
      report(plan, measured, axes.reject { |_, tr| tr.identity? }.transform_values { |tr| place(tr) })
    end

    def self.place(tr)
      turned = AISketchBridge.entity_rotation_z_deg(tr)
      { 'mm' => tr.origin.to_a.map { |v| v.to_mm.round(1) } }.merge(turned.zero? ? {} : { 'rotated_deg' => turned })
    end

    # The openings of a changed wall as its house sees them: from the start of the wall, also in a house turned round.
    def self.rows_in_house(model, entity, tr)
      entry = stored(model).find { |e| e['entity'] == entity.persistent_id.to_s }
      wall = entry && AISketchBridge.read_wall(entity, AISketchBridge.path_transform(model, entry['house'] ? [entry['house']] : []).inverse * tr)
      wall && WallOpenings.rows(wall[:state][:openings])
    end
  end
end
