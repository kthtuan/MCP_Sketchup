require 'json'

module AISketchBridge
  # The 2D plan and the solids in the model as two views of one thing: what was moved, stretched, copied or deleted in
  # 3D goes back into the list of parts (pull), and the walls, columns, beams and slabs of a file that has no plan yet
  # are read into one (recognise).
  # A link says which solid stands for which parts: { 'ids' => bodies it was drawn from, 'entity' => persistent id,
  # 'house' => PLAN-2D or nil for a solid the plan did not draw, and the solid as the plan last saw it }.
  # A solid is { 'box' => [x0, y0, z0, x1, y1, z1], 'openings' => [[from, to, sill, head]], 'along' => x or y of an upright
  # one, 'contour' => corners [along, up] when it is no rectangle, 'points', 'holes' => outline of a flat one that is none,
  # 'odd' => why it cannot be a part }, all in mm. A wall that turns corners is { 'box', 'stretches' => [solid] }.
  # Plain Ruby: tests/test_plan_sync.rb.
  module PlanSync
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TOL SHAPE BOX PREFIX STOREY NOT_A_PART KIND_WORDS OTHER_WORDS DOORS].each { |c| remove_const(c) if const_defined?(c, false) }
    TOL = 1.0
    SHAPE = %w[box openings along contour points holes stretches odd].freeze
    BOX = %w[x_from y_from z0 x_to y_to z1].freeze
    PREFIX = { 'wall' => 'W', 'column' => 'C', 'beam' => 'B', 'slab' => 'SL', 'door' => 'D', 'window' => 'S' }.freeze
    # Words in names and tags, without accents. Layers that lie on the structure and parts under the ground are never read.
    # A-DOOR, A. DOOR, 6_door and "Cửa" all say the same; 7_finishing_wall and A. COVERING WALL are no walls.
    NOT_A_PART = /finish|covering|\bzones?\b|\bopening\b|hoan thien|foot|ground|blinding|plinth|lintel|lanh to|\bmong\b|\bgiang\b|curtain|op tuong|\blat\b|skirting|phao/.freeze
    STOREY = /\A(lvl-|tang\b|ham\b|tret\b|level\b|floor\b|storey\b|3 \d\d-|3\. (level|ground|basement|roof|attic|technical|mezzanine)\b)/.freeze
    DOORS = /\bdoors?\b|\bwindows?\b|\bcua\b/.freeze
    KIND_WORDS = { 'wall' => /wall|\bpartition\b|\btuong\b|\bvach\b/, 'column' => /column|\bcot\b/, 'beam' => /beam|\bdam\b/, 'slab' => /slab|\bsan\b/ }.freeze
    OTHER_WORDS = /stair|thang|roof|\bmai\b|rail|lan can|ceiling|\btran\b|furn|noi that|door|window|\bcua\b|glass|\bkinh\b|kitchen|\bbep\b|light|\bden\b|plant|\bcay\b|car\b|\bxe\b|equip|sanitary|site|terrain|anno|symbol/.freeze

    class << self
      # ---- solids
      # What a body of WallPlan is as a solid, drawn or not.
      def expected(body)
        x, y, z = body[:origin]
        deep = body[:depth]
        if body[:plane] == 'XY'
          at = ->(ring) { ring.map { |p| [num(x + p[0]), num(y + p[1])] } }
          ring = at.call(body[:outer])
          xs, ys = ring.transpose
          out = { 'box' => [xs.min, ys.min, z, xs.max, ys.max, z + deep].map { |v| num(v) }, 'openings' => [] }
          out['points'] = ring unless rectangle?(ring)
          out['holes'] = body[:holes].map(&at) if body[:holes].any?
          return out
        end
        state = WallOpenings.read(body[:outer].map { |p| p.first(2) }, body[:holes].map { |r| r.map { |p| p.first(2) } })
        us, vs = state[:contour].transpose
        along = body[:plane] == 'XZ'
        box = along ? [x + us.min, y, z + vs.min, x + us.max, y + deep, z + vs.max] : [x, y + us.min, z + vs.min, x + deep, y + us.max, z + vs.max]
        upright(box, along ? 'x' : 'y', state)
      end

      def upright(box, along, state)
        out = { 'box' => box.map { |v| num(v) }, 'along' => along, 'openings' => PlanCheck.openings(WallOpenings.rows(state[:openings])) }
        corners = WallOpenings.outline(state)
        out['contour'] = corners if corners
        out
      end

      def link(ids, entity, house, solid)
        { 'ids' => ids, 'entity' => entity.to_s, 'house' => house }.merge(solid.slice(*SHAPE))
      end

      # A wall that turns corners as straight walls, from BentWalls.stretches: each runs between inner corners there, so one
      # of the two walls at a corner takes the corner. area: of the whole wall in plan, mm2. nil when straight walls do not make it up.
      def bent(stretches, area)
        return nil if stretches.empty? || stretches.any? { |s| s[:along].all? { |v| v.abs > 0.001 } || s[:rest].flatten.any? { |o| o[:from] > 1 && o[:to] < s[:length] - 1 } }

        list = stretches.map do |s|
          x, y, z = s[:origin]
          along = s[:along][0].abs > 0.5
          box = along ? [x, y, z, x + s[:length], y + s[:thickness], z + s[:height]] : [x - s[:thickness], y, z, x, y + s[:length], z + s[:height]]
          upright(box, along ? 'x' : 'y', s[:state])
        end
        list.each do |a|
          k = a['along'] == 'x' ? 0 : 1
          list.each do |b|
            next if a.equal?(b) || a['along'] == b['along']

            # The corner lies at the end of a, in the thickness of b, and b does not have it yet.
            [[k, -1], [k + 3, 1]].each do |i, way|
              face = b['box'][way.positive? ? k : k + 3]
              next unless (a['box'][i] - face).abs <= TOL
              next if b['box'][1 - k] < a['box'][1 - k] + TOL && b['box'][4 - k] > a['box'][4 - k] - TOL
              next unless b['box'][1 - k] <= a['box'][4 - k] + TOL && b['box'][4 - k] >= a['box'][1 - k] - TOL

              by = b['box'][way.positive? ? k + 3 : k] - a['box'][i]
              a['box'][i] = num(a['box'][i] + by)
              # Openings and corners count from the start of the wall.
              a['openings'].each { |o| [0, 1].each { |n| o[n] = num(o[n] - by) } } if way.negative?
              return nil if a['contour']
            end
          end
        end
        covered = list.sum { |a| (a['box'][3] - a['box'][0]) * (a['box'][4] - a['box'][1]) }
        (covered - area).abs <= area * 0.01 + 100 ? list : nil
      end

      # What is different now, in words; empty when the solid is as the plan knows it.
      def differences(was, now)
        return ['không còn là khối của bảng'] if now['odd'] && !was['odd']

        out = PlanCheck.differences({ 'box' => was['box'], 'openings' => was['openings'] || [] }, { box: now['box'], openings: now['openings'] || [] })
        out << 'đổi hình dạng' if out.empty? && (!same_ring?(was['contour'], now['contour']) || !same_ring?(was['points'], now['points']) || !same_rings?(was['holes'], now['holes']) ||
                                                 !same_list?(was['stretches'], now['stretches']))
        out
      end

      def same?(was, now)
        !now.nil? && differences(was, now).empty?
      end

      def num(value)
        r = value.to_f.round(1)
        r == r.to_i ? r.to_i : r
      end

      def rectangle?(ring)
        xs, ys = ring.map { |p| p.first(2) }.transpose
        ring.size == 4 && ring.all? { |x, y| [xs.min, xs.max].any? { |v| (v - x).abs <= TOL } && [ys.min, ys.max].any? { |v| (v - y).abs <= TOL } }
      end

      # ---- from 3D into the plan
      # now: entity => its solid, nil when it is gone. fresh: solids that are in the groups of the plan and in no link:
      # [{ 'entity', 'name', 'type', 'solid', 'house' }].
      # Returns [doc, links, what was done]. doc and links stay as they are. A solid that cannot be a part any more keeps its
      # old link, so a build asks about it.
      def pull(doc, links, now, fresh = [])
        done = { 'changed' => [], 'added' => [], 'removed' => [], 'odd' => [] }
        here = links.select { |l| now[l['entity']] }
        # The whole house was deleted or taken apart: that is no change to the drawing.
        return [doc, links, done.merge('lost' => true)] if links.any? && here.empty? && fresh.none? { |f| links.any? { |l| l['ids'] == [f['name']] } }

        doc = copy(doc)
        links = copy(links)
        now = now.dup
        fresh = back_again(links, now, fresh)
        touched = links.reject { |l| same?(l, now[l['entity']]) }
        parts = doc['parts'].to_h { |p| [p['id'], p] }
        rest = {}
        touched.flat_map { |l| owners(l, parts) }.uniq.each do |id|
          part = parts[id]
          mine = links.select { |l| owners(l, parts).include?(id) }
          next if mine.any? { |l| rest[l['entity']] }

          if mine.any? { |l| now[l['entity']] && !fits?(part, l, now[l['entity']]) }
            mine.each { |l| rest[l['entity']] = true }
            next done['odd'] << id
          end
          if mine.any? { |l| l['stretches'] }
            mine.each { |l| rest[l['entity']] = true }
            turned(doc, links, mine, now, parts, done)
          else
            solids(doc, links, part, mine, now, done)
          end
        end
        links.each do |l|
          next if l['house'] || l['stretches'] || l['ids'].size > 1 || !done['changed'].include?(l['ids'][0])

          (p = doc['parts'].find { |q| q['id'] == l['ids'][0] }) && p['as_is'] && crown(p, l)
        end
        # Links to parts the panel has dropped meanwhile stay: the next build erases their solids.
        sizes_back(doc, links, now, done['changed'])
        add_fresh(doc, links, fresh, done) if fresh.any?
        [doc, links, done]
      end

      # What to keep of the solids that were deleted in 3D, in case Undo brings them back: { entity => what stood for it }.
      # before, after: [doc, links] around a pull.
      def lost(before, after, now)
        left = after[1].to_h { |l| [l['entity'], true] }
        before[1].reject { |l| now[l['entity']] || left[l['entity']] }.to_h do |l|
          ids = l['ids'].flat_map { |id| [id, id.sub(/\.\d+\z/, '')] }.uniq
          [l['entity'], { 'ids' => ids, 'was' => copy(around(*before, ids)), 'then' => copy(around(*after, ids)) }]
        end
      end

      # kept: of lost, for solids that are there again. [doc, links, ids that came back]. What the user has changed in the
      # drawing since the solid was deleted stays as it is.
      def returned(doc, links, kept)
        doc = copy(doc)
        links = copy(links)
        back = []
        kept.each do |entity, k|
          next if links.any? { |l| l['entity'] == entity }

          parts, solids = around(doc, links, k['ids'])
          # An undo in the panel may have brought the part back already, without its solid.
          again = same_places?(parts, k['was'][0])
          next unless again || (same_places?(parts, k['then'][0]) && solids.map { |l| l['entity'] }.sort == k['then'][1].map { |l| l['entity'] }.sort)

          links = links - solids + copy(k['was'][1])
          next if again

          here = parts.to_h { |p| [p['id'], true] }
          taken = (doc['parts'] + doc['grids'].to_a).to_h { |p| [p['id'], true] }
          put = copy(k['was'][0]).reject { |p| taken[p['id']] && !here[p['id']] }
          doc['parts'] = doc['parts'].reject { |p| here[p['id']] } + put
          back.concat(put.map { |p| p['id'] })
        end
        [doc, links, back]
      end

      # Parts of solids the plan did not draw are marked, with the sizes the solids have.
      def marked(doc, links)
        theirs = links.reject { |l| l['house'] }
        parts = doc['parts'].to_h { |p| [p['id'], p] }
        return doc if theirs.all? { |l| owners(l, parts).all? { |id| parts[id]['as_is'] } }

        doc = copy(doc)
        parts = doc['parts'].to_h { |p| [p['id'], p] }
        theirs.each do |l|
          owners(l, parts).each do |id|
            next if parts[id]['as_is']

            solid = l['stretches'] ? l['stretches'].find { |s| s['id'] == id } : l
            as_is(doc, parts[id], solid) if solid && theirs.one? { |o| owners(o, parts).include?(id) }
          end
        end
        doc
      end

      def as_is(doc, part, solid)
        part['as_is'] = true
        floor = doc['storeys'].find { |s| s['storey'] == part['storey'] }['base_mm']
        low, high = solid['box'].values_at(2, 5)
        part['height_mm'] = num(high - low)
        %w[beam slab].include?(part['type']) ? optional(part, 'top_mm', high - floor) : optional(part, 'base_mm', low - floor)
        crown(part, solid)
      end

      # The stepped or sloped top of a wall that was read.
      def crown(part, solid)
        part.delete('top_points_mm')
        return unless part['type'] == 'wall' && solid['contour']

        line = solid['contour'].map { |u, v| [u.abs < 0.5 ? 0 : u, v.abs < 0.5 ? 0 : v] }
        long = line.map(&:first).max
        [line, line.reverse].each do |ring|
          i = ring.index([0, 0]) or next
          ring = ring.rotate(i)
          next unless ring[1][1].zero? && (ring[1][0] - long).abs < 0.5

          top = ring.drop(2).reverse
          part['top_points_mm'] = top if top.size > 1 && top.each_cons(2).all? { |a, b| b[0] >= a[0] } && top[0][0].zero? && (top[-1][0] - long).abs < 0.5 && top.all? { |p| p[1] >= 50 }
        end
      end

      # Its top on the length it has now; a height the user gave it makes it level.
      def topped(part)
        line = part['top_points_mm'] or return part
        level = part['height_mm'] && (line.map(&:last).max - part['height_mm']).abs > TOL
        return part.reject { |k, _| k == 'top_points_mm' } if level

        by = [part['x_to'] - part['x_from'], part['y_to'] - part['y_from']].max.to_f / line[-1][0]
        (by - 1).abs < 0.0001 ? part : part.merge('top_points_mm' => line.map { |u, v| [u * by, v] })
      end

      def any?(done)
        %w[changed added removed].any? { |k| done[k].any? }
      end

      # ---- a plan from a model that has none
      # found: [{ 'entity', 'name', 'type' => nil when nothing says it, 'level' => name of its storey or nil, 'solid' }].
      # doc: a drawing that is there already, or nil. Returns { 'ops' => for PlanEdit.merge, 'links', 'left_out' => { why => number } }.
      def recognise(found, doc = nil)
        left = Hash.new(0)
        items = found.filter_map do |f|
          solid = f['solid']
          next (left[solid['odd']] += 1) && nil if solid['odd'] && f['type']
          next if solid['odd']

          type = f['type'] || guess(solid)
          next unless type
          next (left['là móng'] += 1) && nil if type == 'column' && footing?(solid)
          next (left['không phải khối hộp'] += 1) && nil unless shape_of?(type, solid)

          f.merge('type' => type)
        end
        return { 'ops' => {}, 'links' => [], 'left_out' => left } if items.empty?

        storeys, more = floors(items, doc ? doc['storeys'] : [])
        low, items = items.partition { |f| f['type'] == 'beam' && lintel?(f['solid'], storeys) }
        left['là đà cửa, lanh tô'] += low.size if low.any?
        used = ((doc && (doc['parts'] + doc['grids'].to_a)) || []).to_h { |p| [p['id'], true] }
        names = items.map { |f| f['name'] }.tally
        add = []
        links = items.map do |f|
          own = f['name'].to_s
          own = nil if names[f['name']] > 1 || !own.size.between?(1, 64) || own.match?(/\.\d+\z/) || used[own]
          made = (f['solid']['stretches'] || [f['solid']]).flat_map do |s|
            part, *doors = parts_of(f['type'], s, storeys, used, f['solid']['stretches'] ? nil : own)
            part['as_is'] = true
            crown(part, s)
            add.push(part, *doors)
            part['id']
          end
          link(made, f['entity'], f['house'], f['solid']).tap { |l| number_stretches(l) }
        end
        ops = { 'add' => add }
        ops['storeys'] = more if more.any?
        { 'ops' => ops, 'links' => links, 'left_out' => left }
      end

      # Parts whose height is the one the storey gives them anyway go back to that. bodies: of this doc without their heights.
      def sizes_back(doc, links, now, ids)
        tried = doc['parts'].select { |p| ids.include?(p['id']) && %w[wall column].include?(p['type']) && p['height_mm'] && !p['top_points_mm'] }
        return if tried.empty?

        free = tried.to_h { |p| [p['id'], true] }
        plain = doc.merge('parts' => doc['parts'].map { |p| free[p['id']] ? p.reject { |k, _| k == 'height_mm' } : p })
        made = begin
          Plan2d.bodies(plain)[0].to_h { |b| [b[:id], b] }
        rescue ArgumentError
          return
        end
        of = {}
        links.each { |l| l['ids'].each { |id| (of[id] ||= []) << l } unless l['stretches'] }
        tried.each do |p|
          mine = of[p['id']]
          body = made[p['id']]
          next unless mine&.size == 1 && body && (solid = now[mine[0]['entity']]) && !made["#{p['id']}.2"]

          want = expected(body)
          p.delete('height_mm') if (want['box'][5] - solid['box'][5]).abs <= TOL && same_ring?(want['contour'], solid['contour'])
        end
      end

      # The sort of part a name or tag speaks of: a type, false for something else, nil when it says nothing.
      def named(text)
        plain = bare(text)
        return nil if plain.empty?
        return false if plain.match?(NOT_A_PART)

        KIND_WORDS.each { |type, words| return type if plain.match?(words) }
        plain.match?(OTHER_WORDS) ? false : nil
      end

      # Wide and low: what a column stands on, also when it is drawn among the columns.
      def footing?(solid)
        x, y, z = (0..2).map { |k| solid['box'][k + 3] - solid['box'][k] }
        [x, y].max >= 600 && z < 1000 && z < [x, y].max * 1.25
      end

      # A short beam at the height of a door, far from every floor.
      def lintel?(solid, storeys)
        x0, y0, _, x1, y1, top = solid['box']
        at = storeys.select { |s| s['base_mm'] < top }.max_by { |s| s['base_mm'] }
        [x1 - x0, y1 - y0].max <= 6000 && at && (top - at['base_mm']).between?(1500, 3000) && storeys.all? { |s| (s['base_mm'] - top).abs > 450 } && top < storeys.map { |s| s['top_mm'] }.max
      end

      # Not the lift, nor what only belongs to a stair.
      def stair?(text)
        bare(text).match?(/\bstairs?\b|\bcau thang\b|\bthang bo\b/) && !bare(text).match?(/rail|lan can|wall|tuong|line|graphic/)
      end

      def door?(text)
        bare(text).match?(DOORS) && !never?(text)
      end

      # 3_03-1F and 3. LEVEL 1 as a person says them.
      def level_name(text)
        text.to_s.sub(/\A3_\d\d-/, '').sub(/\A3\. /, '')
      end

      # Nothing with such a name is read, nor what is in it.
      def never?(text)
        bare(text).match?(NOT_A_PART)
      end

      def storey?(text)
        bare(text).match?(STOREY)
      end

      def bare(text)
        text.to_s.downcase.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').tr('đ', 'd').tr('_', ' ')
      end

      # A solid nobody named: only the sizes that leave no doubt.
      def guess(solid)
        return 'wall' if solid['stretches']

        x, y, z = (0..2).map { |k| solid['box'][k + 3] - solid['box'][k] }
        long, short = [x, y].minmax.reverse
        if z >= 2000
          return 'wall' if solid['along'] && short.between?(60, 350) && long >= short * 2.5
          return 'column' if short >= 150 && long <= 1200 && long < short * 2.5 && solid['openings'].to_a.empty?
        elsif z.between?(60, 400) && short >= 1500
          return 'slab' if x * y >= 4_000_000
        elsif z.between?(200, 1000) && short.between?(100, 500) && long >= 1500 && solid['box'][2] >= 1800
          return 'beam'
        end
        nil
      end

      private

      def copy(value)
        JSON.parse(JSON.generate(value))
      end

      # The parts of these ids with their doors, and the links to them.
      def around(doc, links, ids)
        [doc['parts'].select { |p| ids.include?(p['id']) || ids.include?(p['in']) }, links.select { |l| l['ids'].any? { |id| ids.include?(id) || ids.include?(id.sub(/\.\d+\z/, '')) } }]
      end

      def same_places?(a, b)
        at = ->(list) { list.map { |p| p.values_at('id', 'storey', 'x_from', 'x_to', 'y_from', 'y_to').map { |v| v.is_a?(Numeric) ? v.to_f.round(1) : v } }.sort_by(&:first) }
        at.call(a) == at.call(b)
      end

      def same_ring?(a, b)
        a ||= []
        b ||= []
        a.size == b.size && a.all? { |p| b.any? { |q| (p[0] - q[0]).abs <= TOL && (p[1] - q[1]).abs <= TOL } }
      end

      def same_rings?(a, b)
        a ||= []
        b ||= []
        a.size == b.size && a.all? { |r| b.any? { |s| same_ring?(r, s) } }
      end

      def same_list?(a, b)
        a ||= []
        b ||= []
        a.size == b.size && a.zip(b).all? { |s, t| differences(s, t).empty? }
      end

      # The parts a solid stands for. W1.2 is the second piece of W1.
      def owners(link, parts)
        link['ids'].map { |id| parts[id] ? id : id.sub(/\.\d+\z/, '') }.uniq.select { |id| parts[id] }
      end

      # Can this solid still be this part? The panel draws rectangles and, for slabs, any outline.
      def fits?(part, link, solid)
        return false if solid['odd']
        return part['type'] == 'wall' && !solid['stretches'].nil? if link['stretches']
        return false if solid['stretches']
        return false unless shape_of?(part['type'], solid, link)

        # A wall laid on its side, a column as thin as a board: no longer what it was.
        part['type'] != 'wall' || solid['box'][5] - solid['box'][2] >= 50
      end

      def shape_of?(type, solid, was = nil)
        case type
        when 'wall'
          return true if solid['stretches']
          return false unless solid['along']
          # A stepped top comes from the beams over it; the panel cannot draw another one.
          return true if solid['contour'].nil? || was.nil?

          tops = [was['contour'], solid['contour']].map { |c| c.to_a.map { |p| p[1].round }.uniq.sort }
          tops[0] == tops[1]
        when 'column', 'beam' then solid['points'].nil? && solid['holes'].nil? && solid['contour'].nil? && solid['stretches'].nil? && solid['openings'].to_a.empty?
        else solid['stretches'].nil? && solid['contour'].nil? && solid['openings'].to_a.empty?
        end
      end

      def axis(part)
        part['x_to'] - part['x_from'] >= part['y_to'] - part['y_from'] ? 0 : 1
      end

      # ---- pull: one part
      # A part cut and pasted in place, or taken into another group of the house, is a new entity with its old name.
      def back_again(links, now, fresh)
        fresh.reject do |f|
          old = links.find { |l| now[l['entity']].nil? && l['ids'] == [f['name']] }
          next false unless old

          old['entity'] = f['entity']
          now[f['entity']] = f['solid']
          true
        end
      end

      def solids(doc, links, part, mine, now, done)
        left = mine.select { |l| now[l['entity']] }
        links.reject! { |l| mine.include?(l) && !left.include?(l) }
        if left.empty?
          drop(doc, part['id'])
          return done['removed'] << part['id']
        end
        k = axis(part)
        left.sort_by! { |l| l['box'][k] }
        moves = left.map { |l| l['box'].zip(now[l['entity']]['box']).map { |a, b| (b - a).abs > TOL ? b - a : 0 } }
        if left.size == mine.size && (left.size == 1 || as_one?(moves, k))
          reshape(doc, part, left, now, moves, k)
          done['changed'] << part['id']
        else
          split(doc, part, left, now, done)
        end
        left.each { |l| seen(l, now[l['entity']]) }
      end

      # The pieces of a wall between columns went the same way, and only its two ends were pulled.
      def as_one?(moves, k)
        sides = (0..5).reject { |i| i % 3 == k }
        return false unless moves.all? { |m| sides.all? { |i| (m[i] - moves[0][i]).abs <= TOL } }

        rigid = moves.flat_map { |m| [m[k], m[k + 3]] }
        inner = rigid[1..-2]
        inner.all?(&:zero?) || rigid.all? { |v| (v - rigid[0]).abs <= TOL }
      end

      def reshape(doc, part, left, now, moves, k)
        first, last = left[0], left[-1]
        ends = [now[first['entity']]['box'], now[last['entity']]['box']]
        before = part.dup
        inner = left.size > 1 ? moves.flat_map { |m| [m[k], m[k + 3]] }[1..-2] : []
        [0, 1].each do |i|
          low = i == k ? moves[0] : moves[0]
          high = i == k ? moves[-1] : moves[0]
          part[BOX[i]] = i == k && inner.any?(&:nonzero?) ? num(part[BOX[i]] + low[i]) : ends[0][i] if low[i].nonzero?
          part[BOX[i + 3]] = i == k && inner.any?(&:nonzero?) ? num(part[BOX[i + 3]] + high[i + 3]) : ends[1][i + 3] if high[i + 3].nonzero?
        end
        solid = now[first['entity']]
        outline(part, solid) if part['type'] == 'slab'
        upright_sizes(doc, part, solid, moves[0][2], moves[0][5])
        left.each { |l| doors(doc, part, l, now[l['entity']]) } if part['type'] == 'wall'
        kind(doc, part) if sizes(before) != sizes(part)
      end

      def sizes(part)
        x = num(part['x_to'] - part['x_from'])
        y = num(part['y_to'] - part['y_from'])
        case part['type']
        when 'wall' then [[x, y].min]
        when 'column' then [x, y]
        when 'beam' then [[x, y].min, part['height_mm']]
        else [part['height_mm']]
        end
      end

      def outline(part, solid)
        { 'points_mm' => solid['points'], 'holes_mm' => solid['holes'] }.each { |key, v| v ? part[key] = v : part.delete(key) }
      end

      def upright_sizes(doc, part, solid, low, high)
        return if low.zero? && high.zero?

        floor = doc['storeys'].find { |s| s['storey'] == part['storey'] }
        if %w[beam slab].include?(part['type'])
          # height_mm counts from the top of the slab, which a beam under it does not reach.
          part['height_mm'] = num(part['height_mm'] + high - low)
          optional(part, 'top_mm', (part['top_mm'] || 0) + high)
        else
          optional(part, 'base_mm', solid['box'][2] - floor['base_mm'])
          part['height_mm'] = num(solid['box'][5] - solid['box'][2]) unless solid['contour'] && !part['height_mm']
        end
      end

      def optional(part, key, value)
        value.abs <= 0.5 ? part.delete(key) : part[key] = num(value)
      end

      # A piece that went its own way is a wall, beam or column of its own from now on.
      def split(doc, part, left, now, done)
        held = doc['parts'].select { |p| p['in'] == part['id'] }
        k = axis(part)
        taken = ids(doc)
        left.each_with_index do |l, i|
          solid = now[l['entity']]
          piece = i.zero? ? part : part.dup
          unless i.zero?
            piece['id'] = fresh_id(taken, part['type'])
            doc['parts'] << piece
            done['added'] << piece['id']
          end
          old = l['box']
          held.each { |o| o['in'] = piece['id'] if (o[BOX[k]] + o[BOX[k + 3]]) / 2.0 > old[k] && (o[BOX[k]] + o[BOX[k + 3]]) / 2.0 < old[k + 3] }
          whole_box(piece, solid)
          upright_sizes(doc, piece, solid, solid['box'][2] - old[2], solid['box'][5] - old[5])
          l['ids'] = [piece['id']]
          kind(doc, piece)
        end
        # Openings of a piece that is gone go with it.
        lost = held.select { |o| left.none? { |l| (m = (o[BOX[k]] + o[BOX[k + 3]]) / 2.0) > l['box'][k] && m < l['box'][k + 3] } }.map { |o| o['id'] }
        doc['parts'].reject! { |p| lost.include?(p['id']) }
        left.each { |l| doors(doc, doc['parts'].find { |p| p['id'] == l['ids'][0] }, l, now[l['entity']]) } if part['type'] == 'wall'
        done['changed'] << part['id']
      end

      def whole_box(part, solid)
        [0, 1, 3, 4].each { |i| part[BOX[i]] = solid['box'][i] }
      end

      def seen(link, solid)
        solid = copy(solid)
        SHAPE.each { |k| solid.key?(k) ? link[k] = solid[k] : link.delete(k) }
        link['fresh'] = true
      end

      # Doors and windows of a wall: those the plan has follow their hole, new holes become new ones, filled ones go.
      def doors(doc, wall, link, solid)
        k = axis(wall)
        lo, hi, low, high = k.zero? ? %w[x_from x_to y_from y_to] : %w[y_from y_to x_from x_to]
        floor = doc['storeys'].find { |s| s['storey'] == wall['storey'] }['base_mm']
        was, is = [link, solid].map { |s| s['openings'].map { |o| [s['box'][k] + o[0], s['box'][k] + o[1], s['box'][2] + o[2], s['box'][2] + o[3]] } }
        pairs = pair(was, is, solid['box'][k] - link['box'][k])
        mine = doc['parts'].select { |p| p['in'] == wall['id'] }
        mine.each { |o| o.merge!(low => wall[low], high => wall[high]) }
        gone = []
        was.each_with_index do |old, i|
          part = mine.max_by { |o| [o[hi], old[1]].min - [o[lo], old[0]].max }
          next unless part && [part[hi], old[1]].min - [part[lo], old[0]].max > 0

          new = pairs[i] && is[pairs[i]]
          next gone << part['id'] unless new

          before = part.values_at(lo, hi, 'height_mm', 'base_mm')
          part[lo] = num(new[0]) if (new[0] - old[0]).abs > TOL
          part[hi] = num(new[1]) if (new[1] - old[1]).abs > TOL
          part['base_mm'] = num(new[2] - floor) if (new[2] - old[2]).abs > TOL && (part['type'] == 'window' || part['base_mm'] || new[2] - floor > 150)
          part['height_mm'] = num(new[3] - (part['base_mm'] || 0) - floor) if (new[3] - old[3]).abs > TOL || (new[2] - old[2]).abs > TOL
          next if (part[hi] - part[lo] - before[1] + before[0]).abs <= 0.5 && before[2, 2] == part.values_at('height_mm', 'base_mm')

          kind(doc, part, wall)
        end
        doc['parts'].reject! { |p| gone.include?(p['id']) }
        (is.each_index.to_a - pairs.values).each { |i| doc['parts'] << opening(doc, wall, is[i], floor, ids(doc)) }
      end

      # Which opening is now which: by their order when none came or went, else by where they are.
      def pair(was, is, shift)
        return was.each_index.to_h { |i| [i, i] } if was.size == is.size

        [0, shift].uniq.map do |by|
          free = is.each_index.to_a
          sum = 0
          found = was.each_with_index.filter_map do |o, i|
            best = free.max_by { |j| over(o, is[j], by) }
            next unless best && over(o, is[best], by).positive?

            sum += over(o, is[best], by)
            [i, free.delete(best)]
          end
          [sum, found.to_h]
        end.max_by(&:first)[1]
      end

      def over(old, new, by)
        [old[1] + by, new[1]].min - [old[0] + by, new[0]].max
      end

      def opening(doc, wall, at, floor, taken)
        k = axis(wall)
        lo, hi, low, high = k.zero? ? %w[x_from x_to y_from y_to] : %w[y_from y_to x_from x_to]
        up = at[2] - [floor, 0].first
        type = up <= 150 ? 'door' : 'window'
        up = 0 if type == 'door'
        part = { 'id' => fresh_id(taken, type), 'type' => type, 'storey' => wall['storey'], 'in' => wall['id'], lo => num(at[0]), hi => num(at[1]), low => wall[low], high => wall[high],
                 'height_mm' => num(at[3] - floor - up) }
        part['base_mm'] = num(up) if type == 'window'
        kind(doc, part, wall) if doc['types']
        part
      end

      def kind(doc, part, wall = nil)
        doc['types'] ||= {}
        part['kind'] = PlanEdit.kind(doc, part, wall ? { wall['id'] => wall } : {})
      end

      def drop(doc, id)
        doc['parts'].reject! { |p| p['id'] == id || p['in'] == id }
      end

      def ids(doc)
        (doc['parts'] + doc['grids'].to_a + doc['cuts'].to_a + doc['frames'].to_a).to_h { |p| [p['id'], true] }
      end

      def fresh_id(taken, type)
        n = (1..).find { |i| !taken["#{PREFIX[type]}#{i}"] }
        taken["#{PREFIX[type]}#{n}"] = true
        "#{PREFIX[type]}#{n}"
      end

      # ---- pull: a wall that turns corners, one solid for several walls of the plan
      def turned(doc, links, mine, now, parts, done)
        mine.each do |l|
          solid = now[l['entity']]
          if solid.nil?
            owners(l, parts).each { |id| drop(doc, id) && done['removed'] << id }
            links.delete(l)
            next
          end
          if solid['stretches'].size == l['stretches'].size
            l['stretches'].zip(solid['stretches']).each do |old, new|
              part = parts[old['id']]
              next unless part && !same?(old, new)

              way = { 'entity' => '0' }.merge(old)
              moves = old['box'].zip(new['box']).map { |a, b| (b - a).abs > TOL ? b - a : 0 }
              reshape(doc, part, [way], { '0' => new }, [moves], axis(part))
              done['changed'] << part['id']
            end
            names = l['stretches'].map { |s| s['id'] }
            seen(l, solid)
            l['stretches'] = solid['stretches'].zip(names).map { |s, id| s.merge('id' => id) }
          else
            owners(l, parts).each { |id| drop(doc, id) && done['removed'] << id }
            taken = ids(doc)
            l['ids'] = solid['stretches'].map do |s|
              part, *holes = parts_of('wall', s, doc['storeys'], taken, nil)
              part['as_is'] = true unless l['house']
              doc['parts'].push(part, *holes)
              ([part] + holes).each { |p| kind(doc, p, p['in'] && part) }
              done['added'] << part['id']
              part['id']
            end
            seen(l, solid)
            number_stretches(l)
          end
        end
      end

      def number_stretches(link)
        link['stretches'] = link['stretches'].zip(link['ids']).map { |s, id| s.merge('id' => id) } if link['stretches']
      end

      # Walls and columns copied or drawn in the groups of the plan. When the plan cannot be built with them they stay out.
      def add_fresh(doc, links, fresh, done)
        kinds = doc['parts'].to_h { |p| [p['id'], p['kind']] }
        before = doc['parts'].dup
        taken = ids(doc)
        more = []
        fresh.each do |f|
          next if f['solid']['odd'] || !shape_of?(f['type'], f['solid'])

          made = (f['solid']['stretches'] || [f['solid']]).map do |s|
            part, *holes = parts_of(f['type'], s, doc['storeys'], taken, nil)
            unless f['house']
              part['as_is'] = true
              crown(part, s)
            end
            part['kind'] = kinds[f['name']]
            ([part] + holes).each { |p| kind(doc, p, p['in'] && part) }
            doc['parts'].push(part, *holes)
            part['id']
          end
          more << link(made, f['entity'], f['house'], f['solid']).merge('fresh' => true).tap { |l| number_stretches(l) }
        end
        begin
          Plan2d.bodies(doc)
        rescue ArgumentError
          return doc['parts'] = before
        end
        links.concat(more)
        done['added'].concat(more.flat_map { |l| l['ids'] })
      end

      # ---- a solid as a part, with its doors and windows
      def parts_of(type, solid, storeys, used, name)
        box = solid['box']
        hang = %w[beam slab].include?(type)
        at = hang ? storeys.min_by { |s| (s['base_mm'] - box[5]).abs } : (storeys.select { |s| s['base_mm'] <= box[2] + 300 }.max_by { |s| s['base_mm'] } || storeys.min_by { |s| s['base_mm'] })
        name ? used[name] = true : name = fresh_id(used, type)
        part = { 'id' => name, 'type' => type, 'storey' => at['storey'] }
        whole_box(part, solid)
        if hang
          top = box[5]
          optional(part, 'top_mm', top - at['base_mm'])
          part['height_mm'] = num(top - box[2])
          outline(part, solid) if type == 'slab'
        else
          optional(part, 'base_mm', box[2] - at['base_mm'])
          part['height_mm'] = num(box[5] - box[2])
        end
        return [part] unless type == 'wall'

        k = axis(part)
        # A pier wider than long still has its doors along the way it was read.
        return [part] if solid['along'] != %w[x y][k]

        [part] + solid['openings'].map { |o| opening({}, part, [box[k] + o[0], box[k] + o[1], box[2] + o[2], box[2] + o[3]], at['base_mm'], used) }
      end

      # ---- storeys of a model
      # Returns [all storeys, those that are new].
      def floors(items, old)
        stand, hang = items.partition { |f| %w[wall column].include?(f['type']) }
        named = stand.count { |f| f['level'] } > stand.size * 0.8
        groups = named ? stand.select { |f| f['level'] }.group_by { |f| f['level'] }.values : by_height(stand)
        rows = groups.map do |list|
          walls = list.select { |f| f['type'] == 'wall' }
          walls = list if walls.empty?
          { 'base_mm' => usual(walls, 2), 'top_mm' => usual(walls, 5), 'name' => named ? level_name(list[0]['level']) : nil }
        end
        rows.sort_by! { |r| r['base_mm'] }
        # Two houses side by side with other names for the same floor.
        rows = rows.each_with_object([]) { |r, out| out << r unless out.any? && r['base_mm'] - out[-1]['base_mm'] < 300 }
        known = ->(z) { (rows + old).any? { |r| (r['base_mm'] - z).abs <= 900 } }
        if rows.empty? && old.empty?
          hang.map { |f| f['solid']['box'][5] }.sort.each { |z| rows << { 'base_mm' => num(z), 'top_mm' => num(z + 3000), 'name' => nil } unless known.call(z) }
        else
          # Slabs and beams belong to the floors the walls stand on. Only what lies over the last of them is a floor more: the roof.
          last = (rows + old).map { |r| r['base_mm'] }.max
          over = hang.select { |f| f['solid']['box'][5] > last + 1800 }
          flat = over.select { |f| f['type'] == 'slab' }.max_by { |f| f['solid']['box'].then { |b| (b[3] - b[0]) * (b[4] - b[1]) } } || over.max_by { |f| f['solid']['box'][5] }
          z = flat && flat['solid']['box'][5]
          rows << { 'base_mm' => num(z), 'top_mm' => num(z + 3000), 'name' => 'Mái' } if z && !known.call(z)
        end
        rows.sort_by! { |r| r['base_mm'] }
        rows.each_cons(2) { |a, b| a['top_mm'] = num(b['base_mm']) if a['top_mm'] > b['base_mm'] && b['base_mm'] - a['base_mm'] >= 300 }
        rows.each { |r| r['top_mm'] = num(r['base_mm'] + 3000) if r['top_mm'] - r['base_mm'] < 300 }
        fresh = rows.reject { |r| old.any? { |s| (s['base_mm'] - r['base_mm']).abs <= 300 } }
        raise ArgumentError, 'Mô hình này có hơn 60 cao độ nền, bảng 2D chưa đọc được.' if old.size + fresh.size > 60

        names(fresh, old)
        [(old + fresh).sort_by { |s| s['base_mm'] }, fresh]
      end

      def names(fresh, old)
        number = (1..60).to_a - old.map { |s| s['storey'] }
        taken = old.map { |s| s['name'] }
        below = fresh.count { |r| r['base_mm'] < -500 && r['name'].nil? }
        up = 0
        fresh.each do |r|
          name = r['name'] || (r['base_mm'] < -500 ? "Hầm #{below}".tap { below -= 1 } : "Tầng #{up += 1}")
          name = (2..).lazy.map { |n| "#{name} (#{n})" }.find { |t| !taken.include?(t) } if taken.include?(name)
          taken << name
          r['name'] = name
          r['storey'] = number.shift
        end
      end

      # Feet of walls and columns less than a storey apart belong together; a few low walls are no storey.
      def by_height(stand)
        groups = []
        stand.sort_by { |f| f['solid']['box'][2] }.each do |f|
          groups.any? && f['solid']['box'][2] - groups[-1][0]['solid']['box'][2] < 1800 ? groups[-1] << f : groups << [f]
        end
        most = groups.map { |g| g.sum { |f| weight(f) } }.max
        groups.each_with_object([]) do |g, out|
          tall = g.map { |f| f['solid']['box'][5] - f['solid']['box'][2] }.max
          out.any? && (tall < 1800 || g.sum { |f| weight(f) } < most * 0.08) ? out[-1].concat(g) : out << g
        end
      end

      def weight(item)
        box = item['solid']['box']
        item['type'] == 'wall' ? [box[3] - box[0], box[4] - box[1]].max : 500.0
      end

      # The height most of the length of the walls has.
      def usual(list, side)
        list.group_by { |f| f['solid']['box'][side].round(-1) }.max_by { |_, l| l.sum { |f| weight(f) } }[1].map { |f| f['solid']['box'][side] }.tally.max_by(&:last)[0].then { |v| num(v) }
      end
    end
  end
end
