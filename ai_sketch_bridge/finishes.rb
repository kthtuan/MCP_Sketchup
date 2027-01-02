module AISketchBridge
  # Floor finish, wall tiles, ceiling and cladding, worked out from the walls, columns, beams and slabs that create_walls
  # or the 2D plan built: a room is the space around a point, a panel lies against the walls that stand there and stops
  # at doors, windows, beams and slabs. Plain Ruby on boxes in mm: tests/test_finishes.rb.
  module FinishPlan
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TOL MADE_OF ROOM_KEYS FACE_KEYS LAYER_KEYS MAX_ROOMS MAX_FACES MIN_SIDE SIDES STANDS].each { |c| remove_const(c) if const_defined?(c, false) }
    TOL = 1.0
    MIN_SIDE = 5.0     # mm, a strip narrower than this is left out
    STANDS = 300.0     # mm above the floor a wall has to reach to close a room
    MAX_ROOMS = 60
    MAX_FACES = 100
    MADE_OF = { 'tile' => 'm_ceramic', 'stone' => 'm_stone', 'wood' => 'm_wood', 'gypsum' => 'm_gypsum', 'paint' => 'm_plaster', 'board' => 'm_board', 'metal' => 'm_metal' }.freeze
    ROOM_KEYS = %w[id storey at_mm points_mm floor walls ceiling].freeze
    FACE_KEYS = %w[id storey wall side from_mm to_mm base_mm height_mm thick_mm kind material whole].freeze
    LAYER_KEYS = { 'floor' => %w[thick_mm kind material threshold], 'walls' => %w[thick_mm height_mm kind material], 'ceiling' => %w[thick_mm height_mm kind material] }.freeze
    # side of a wall in plan => [axis it faces, which way]
    SIDES = { 'front' => [1, -1], 'back' => [1, 1], 'left' => [0, -1], 'right' => [0, 1] }.freeze

    class << self
      # solids: [{ id:, type:, box: [x0, y0, z0, x1, y1, z1], openings: [[from, to, sill, head], ...], rings: [outer, *holes] of a slab }]
      # in the mm of the plan; floors: { storey name => level its walls start on }. laid: floor finishes drawn before, [{ box:, rings: }].
      # Returns { pieces: [...], rooms: [...], notes: [...] }. A piece: { name:, layer:, storey:, tag:, material:, at: [x, y, z], plane:, outer:, holes:, depth:, area: }.
      # stairs: the edges [[x, y, z], [x, y, z]] of every solid of the stairs; the floor stops where they go down to the slab.
      def read(rooms, faces, solids, floors, laid = [], stairs = [])
        rooms ||= []
        faces ||= []
        raise ArgumentError, "Give rooms (up to #{MAX_ROOMS}) or faces (up to #{MAX_FACES})." unless rooms.is_a?(Array) && faces.is_a?(Array) && (rooms + faces).any? && rooms.size <= MAX_ROOMS && faces.size <= MAX_FACES

        out = { pieces: [], rooms: [], notes: [], stairs: stairs }
        problems = []
        doors = {}
        rooms.each { |r| attempt(r, problems) { room(r, solids, floors, doors, out) } }
        # Front and back sheets fit themselves to those of the sides, so these come first.
        first = faces.select { |f| f.is_a?(Hash) && f['whole'] && %w[left right].include?(f['side']) }
        laid += out[:pieces].select { |p| p[:layer] == 'floor' }.map { |p| laid_floor(p) }
        (first + faces.reject { |f| first.any? { |g| g.equal?(f) } }).each { |f| attempt(f, problems) { face(f, solids, floors, out, laid) } }
        twice = out[:pieces].map { |p| p[:name] }.tally.select { |_, n| n > 1 }.keys
        problems << "These names come twice, give other ids: #{twice.first(10).join(', ')}." if twice.any?
        raise ArgumentError, "Nothing was drawn. Correct these first: #{problems.first(20).join(' ')}" if problems.any?

        out[:notes].uniq!
        out
      end

      # The parts of a grid where the block says yes, joined where they touch: [{ outer:, holes:, area: }].
      def regions(xs, ys, start = nil)
        nx, ny = xs.size - 1, ys.size - 1
        return [] if nx < 1 || ny < 1

        free = Array.new(nx) { |i| Array.new(ny) { |j| yield((xs[i] + xs[i + 1]) / 2.0, (ys[j] + ys[j + 1]) / 2.0) } }
        seen = Array.new(nx) { Array.new(ny, false) }
        from = start ? [start] : (0...nx).to_a.product((0...ny).to_a)
        from.filter_map do |i, j|
          next if seen[i][j] || !free[i][j]

          seen[i][j] = true
          cells = [[i, j]]
          cells.each do |a, b|
            [[a - 1, b], [a + 1, b], [a, b - 1], [a, b + 1]].each do |c, d|
              next if c.negative? || d.negative? || c >= nx || d >= ny || seen[c][d] || !free[c][d]

              seen[c][d] = true
              cells << [c, d]
            end
          end
          trace(cells, xs, ys)
        end
      end

      # SketchUp lays a texture from the origin of the group, on a face that looks to +y or -x towards what is the left of
      # somebody standing before it. The origin goes to that person's left end, so that the first tile there is a whole one.
      # Facades that touch in one plane share the origin of the lowest and leftmost, so that their joints meet.
      def from_left(pieces)
        reach = lambda do |p|
          us, zs = p[:outer].transpose.map(&:minmax)
          k = p[:plane] == 'XZ' ? 0 : 1
          [p[:at][k] + us[0], p[:at][2] + zs[0], p[:at][k] + us[1], p[:at][2] + zs[1]]
        end
        upright = pieces.select { |p| p.key?(:from_end) }
        start = {}.compare_by_identity
        upright.reject { |p| p[:room] }.group_by { |p| [p[:plane], p[:at][p[:plane] == 'XZ' ? 1 : 0].round, p[:from_end], p[:material]] }.each_value do |list|
          until list.empty?
            held = [list.shift]
            held.each do |p|
              a = reach.(p)
              near, list = list.partition { |q| b = reach.(q); [0, 1].all? { |i| a[i] <= b[i + 2] + TOL && b[i] <= a[i + 2] + TOL } }
              held.concat(near)
            end
            all = held.map(&reach).transpose
            held.each { |p| start[p] = [p[:from_end] ? all[2].max : all[0].min, all[1].min] }
          end
        end
        moved = upright.to_h do |p|
          own = reach.(p)
          u, z = start[p] || [own[p[:from_end] ? 2 : 0], own[1]]
          k = p[:plane] == 'XZ' ? 0 : 1
          by = [p[:at][k] - u, p[:at][2] - z]
          shift = ->(ring) { ring.map { |a, b| [a + by[0], b + by[1]] } }
          at = p[:at].dup
          at[k], at[2] = u, z
          [p.object_id, p.merge(at: at, outer: shift.(p[:outer]), holes: p[:holes].map(&shift))]
        end
        pieces.map { |p| moved[p.object_id] || p }
      end

      # What lies between the walls around a point, or inside an outline ({ 'at_mm', 'points_mm' }): [square metres, its corners in order].
      def room_area(spec, solids, base)
        found = space(spec, standing_on(solids, base))
        [m2(found.sum { |a| a[:area] }), found.flat_map { |a| a[:outer] }.sort]
      end

      private

      def standing_on(solids, base)
        solids.select { |s| %w[wall column].include?(s[:type]) && s[:box][2] <= base + 100 && s[:box][5] >= base + STANDS }
      end

      def attempt(item, problems)
        name = item.is_a?(Hash) && item['id'].is_a?(String) ? item['id'] : nil
        return problems << 'Every room and face needs an id.' unless name

        yield
      rescue ArgumentError => e
        problems << "#{name}: #{e.message}"
      end

      def known!(hash, keys, name)
        raise ArgumentError, "#{name} must be an object." unless hash.is_a?(Hash)

        extra = hash.keys - keys
        raise ArgumentError, "unknown key #{extra.first} in #{name}." if extra.any?
      end

      def number!(value, name, range)
        raise ArgumentError, "#{name} must be a number from #{range.begin} to #{range.end} mm." unless value.is_a?(Numeric) && value.finite? && range.cover?(value)

        value.to_f
      end

      def layer!(spec, name)
        known!(spec, LAYER_KEYS[name], name)
        number!(spec['thick_mm'], "#{name} thick_mm", 1..300)
        tag!(spec['kind'])
        spec
      end

      def tag!(kind)
        MADE_OF[kind] || raise(ArgumentError, "kind must be one of #{MADE_OF.keys.join(', ')}.")
      end

      def level!(item, floors)
        name = item['storey'] || (floors.size == 1 ? floors.keys.first : nil)
        floors[name] || raise(ArgumentError, "storey must be one of #{floors.keys.join(', ')}.")
        [name, floors[name]]
      end

      def room(r, solids, floors, doors, out)
        known!(r, ROOM_KEYS, 'the room')
        level, base = level!(r, floors)
        wanted = LAYER_KEYS.keys.select { |k| r[k] }
        raise ArgumentError, 'give floor, walls or ceiling.' if wanted.empty?

        wanted.each { |k| layer!(r[k], k) }
        standing = standing_on(solids, base)
        areas = space(r, standing)
        ground = solids.select { |s| s[:type] == 'slab' && s[:box][5].between?(base - 400, base + 10) }
        # A beam level with the slab beside it is ground as well, and so is the head of a column that ends there.
        ground += solids.select { |s| %w[beam column].include?(s[:type]) && ground.any? { |g| (g[:box][5] - s[:box][5]).abs <= TOL } && ground.none? { |g| g[:box][5] > s[:box][5] + TOL && on?(g, (s[:box][0] + s[:box][3]) / 2.0, (s[:box][1] + s[:box][4]) / 2.0) } }
        tops = floor(r, level, areas, ground, base, standing, doors, out)
        top = tops.max || base
        lid = r['ceiling'] && (top + number!(r['ceiling']['height_mm'], 'ceiling height_mm', 500..20_000))
        ceiling(r, level, areas, lid, solids, out) if lid
        tiles(r, level, areas, top, lid, standing, solids, out) if r['walls']
        got = out[:pieces].select { |p| p[:room] == r['id'] }
        out[:rooms] << { 'id' => r['id'], 'storey' => level, 'room_m2' => m2(areas.sum { |a| a[:area] }) }.merge(LAYER_KEYS.keys.to_h { |k| ["#{k}_m2", m2(got.select { |p| p[:layer] == k }.sum { |p| p[:area] })] }.reject { |k, _| r[k.delete_suffix('_m2')].nil? })
      end

      def m2(mm2)
        (mm2 / 1_000_000.0).round(2)
      end

      # The outline of a room: the space around at_mm that walls and columns close, or what of points_mm they leave free.
      def space(r, standing)
        boxes = standing.map { |s| s[:box].values_at(0, 1, 3, 4) }
        limit = r['points_mm']
        raise ArgumentError, 'no walls or columns stand on this storey.' if boxes.empty? && !limit

        if limit
          square!(limit)
          near = boxes.select { |b| overlap?(b, bounds(limit)) }
          xs, ys = [0, 1].map { |k| ticks(near.flat_map { |b| b.values_at(k, k + 2) } + limit.map { |p| p[k] }, bounds(limit).values_at(k, k + 2)) }
          found = regions(xs, ys) { |x, y| inside?(limit, x, y) && near.none? { |b| within?(b, x, y) } }
          raise ArgumentError, 'points_mm leaves nothing free between the walls.' if found.empty?

          return found
        end
        at = r['at_mm']
        raise ArgumentError, 'give at_mm, a point [x, y] inside the room, or points_mm, its outline.' unless at.is_a?(Array) && at.size == 2 && at.all? { |v| v.is_a?(Numeric) && v.finite? }
        raise ArgumentError, "at_mm lies in #{standing.find { |s| within?(s[:box].values_at(0, 1, 3, 4), *at) }[:id]}." if boxes.any? { |b| within?(b, *at) }

        around = boxes.reduce { |a, b| [[a[0], b[0]].min, [a[1], b[1]].min, [a[2], b[2]].max, [a[3], b[3]].max] }
        edge = [around[0] - 1000, around[1] - 1000, around[2] + 1000, around[3] + 1000]
        open = 'the room is not closed by walls. Give points_mm, its outline as the user sees it.'
        raise ArgumentError, open unless within?(edge, *at)

        xs, ys, blocked = plan_grid(boxes, edge)
        cell = [[xs, at[0]], [ys, at[1]]].map { |list, v| (list.index { |t| t > v } || list.size - 1) - 1 }
        found = regions(xs, ys, cell) { |x, y| !blocked.(x, y) }
        raise ArgumentError, open if found.empty? || found[0][:outer].any? { |x, y| x < around[0] || y < around[1] || x > around[2] || y > around[3] }

        found
      end

      def square!(ring)
        good = ring.is_a?(Array) && (4..200).cover?(ring.size) && ring.all? { |p| p.is_a?(Array) && p.size == 2 && p.all? { |v| v.is_a?(Numeric) && v.finite? } } &&
               ring.each_index.all? { |i| (0..1).one? { |k| (ring[i][k] - ring[i - 1][k]).abs > 0.01 } }
        raise ArgumentError, 'points_mm needs 4-200 points [x, y] with sides along x and y.' unless good
      end

      # Distinct values in order; two closer than a millimetre are one, so that walls that touch leave no slit.
      def ticks(values, (low, high))
        ([low, high] + values.select { |v| v > low && v < high }).sort.each_with_object([]) { |v, out| out << v.to_f if out.empty? || v - out.last > TOL }
      end

      def span(list, from, to)
        (0...list.size - 1).select { |i| (list[i] + list[i + 1]) / 2.0 > from && (list[i] + list[i + 1]) / 2.0 < to }
      end

      # The finish lies on the slab under it, which may be lower in a wet room. Returns its upper levels.
      def floor(r, level, areas, ground, base, standing, doors, out)
        spec = r['floor']
        under = slabs_under(areas, ground)
        return under.map { |s| s[:box][5] }.uniq unless spec

        n = 0
        tops = []
        (under.empty? ? [nil] : under.map { |s| s[:box][5] }.uniq).each do |z|
          here = z ? under.select { |s| s[:box][5] == z } : []
          feet = feet_in(out[:stairs], z || base, (z || base) + spec['thick_mm'])
          areas.each do |a|
            points = [*feet.map { |f| corners([f[0], f[1], 0, f[2], f[3], 0]) }, a[:outer], *a[:holes], *here.flat_map { |s| s[:rings] || [corners(s[:box])] }].flatten(1)
            out[:notes] << "#{r['id']}: a slab here has slanted edges, look at the edge of the finish." if here.any? { |s| (s[:rings] || []).any? { |ring| ring.each_index.any? { |i| (0..1).all? { |k| (ring[i][k] - ring[i - 1][k]).abs > TOL } } } }
            xs, ys = [0, 1].map { |k| ticks(points.map { |p| p[k] }, bounds(a[:outer]).values_at(k, k + 2)) }
            regions(xs, ys) { |x, y| free?(a, x, y) && feet.none? { |f| within?(f, x, y) } && (z.nil? || here.any? { |s| on?(s, x, y) }) }.each do |part|
              n += 1
              bottom = z || base
              tops << bottom + spec['thick_mm']
              out[:pieces] << flat("#{r['id']}_FLOOR#{".#{n}" if n > 1}", 'floor', r, level, spec, part, bottom)
            end
          end
        end
        raise ArgumentError, 'there is no slab under this room for its floor.' if n.zero?

        thresholds(r, level, areas, spec, tops, standing, doors, out) unless spec['threshold'] == false
        tops
      end

      # The boxes [x0, y0, x1, y1] that stairs fill between two levels.
      def feet_in(stairs, low, high)
        stairs.filter_map do |edges|
          next if edges.flatten(1).map(&:last).then { |z| z.empty? || z.min > high - TOL || z.max < low + TOL }

          spots = edges.flat_map do |p, q|
            cuts = [low, high].filter_map { |z| [0, 1].map { |k| p[k] + (q[k] - p[k]) * (z - p[2]) / (q[2] - p[2]) } if (p[2] - z) * (q[2] - z) < 0 }
            [p, q].select { |v| v[2].between?(low - TOL, high + TOL) }.map { |v| v.first(2) } + cuts
          end
          spots.transpose.map(&:min) + spots.transpose.map(&:max) if spots.any?
        end
      end

      def slabs_under(areas, ground)
        ground.select { |s| areas.any? { |a| overlap?(bounds(a[:outer]), s[:box].values_at(0, 1, 3, 4)) } }
      end

      # The finish runs through the doors of the room, once per door.
      def thresholds(r, level, areas, spec, tops, standing, doors, out)
        n = 0
        edges(areas).each do |e|
          standing.select { |s| s[:type] == 'wall' && touches?(s[:box], e) }.each do |w|
            along, across = long(w[:box])
            next unless along == e[:axis]

            w[:openings].each do |from, to, sill, _|
              low, high = w[:box][along] + from, w[:box][along] + to
              bottom = w[:box][2] + sill
              top = tops.max
              next if sill > TOL || doors[[w[:id], from]] || high <= e[:from] + TOL || low >= e[:to] - TOL || top - bottom < 1

              doors[[w[:id], from]] = true
              n += 1
              box = [nil, nil, nil, nil]
              box[along], box[along + 2], box[across], box[across + 2] = low, high, w[:box][across], w[:box][across + 3]
              part = { outer: corners([box[0], box[1], 0, box[2], box[3], 0]), holes: [], area: (high - low) * (box[across + 2] - box[across]) }
              out[:pieces] << flat("#{r['id']}_SILL#{n}", 'floor', r, level, spec.merge('thick_mm' => top - bottom), part, bottom)
              out[:sills] = (out[:sills] || []) << w[:id]
            end
          end
        end
      end

      def ceiling(r, level, areas, lid, solids, out)
        spec = r['ceiling']
        areas.each_with_index do |a, i|
          out[:pieces] << flat("#{r['id']}_CEILING#{".#{i + 1}" if i.positive?}", 'ceiling', r, level, spec, a, lid)
          low = solids.select { |s| %w[beam slab].include?(s[:type]) && s[:box][2] < lid + spec['thick_mm'] - TOL && s[:box][5] > lid + TOL && overlap?(bounds(a[:outer]), s[:box].values_at(0, 1, 3, 4)) }
          out[:notes] << "#{r['id']}: the ceiling runs into #{low.map { |s| s[:id] }.first(5).join(', ')}, which hang lower." if low.any?
        end
      end

      def flat(name, layer, r, level, spec, part, bottom)
        x, y = part[:outer].transpose.map(&:min)
        shift = ->(ring) { ring.map { |p| [p[0] - x, p[1] - y] } }
        { name: name, layer: layer, room: r['id'], storey: level, tag: MADE_OF[spec['kind']], material: spec['material'], at: [x, y, bottom], plane: 'XY',
          outer: shift.(part[:outer]), holes: part[:holes].map(&shift), depth: spec['thick_mm'].to_f, area: part[:area] }
      end

      # One panel per stretch of wall. Where two meet in a corner the one along x runs through.
      def tiles(r, level, areas, top, lid, standing, solids, out)
        spec = r['walls']
        thick = spec['thick_mm'].to_f
        high = spec['height_mm'] ? top + number!(spec['height_mm'], 'walls height_mm', 50..20_000) : nil
        n = 0
        edges(areas).each do |e|
          behind = standing.select { |s| touches?(s[:box], e) }
          next if behind.empty?

          from, to = [[e[:from], e[:turn_from], -1], [e[:to], e[:turn_to], 1]].map do |v, turn, way|
            next v unless turn[:met]

            e[:axis].zero? ? (turn[:inner] ? v : v + way * thick) : (turn[:inner] ? v - way * thick : v)
          end
          upper = [high, lid, behind.map { |s| s[:box][5] }.max].compact.min
          panel(e[:axis], e[:at], e[:way], from, to, top, upper, thick, behind, solids - behind).each do |p|
            n += 1
            out[:pieces] << p.merge(name: "#{r['id']}_WALL#{n}", layer: 'walls', room: r['id'], storey: level, tag: MADE_OF[spec['kind']], material: spec['material'])
          end
        end
        raise ArgumentError, 'no wall was found to put the finish on.' if n.zero?
      end

      def laid_floor(p)
        x, y, z = p[:at]
        rings = [p[:outer], *p[:holes]].map { |ring| ring.map { |u, v| [x + u, y + v] } }
        xs, ys = rings[0].transpose
        { box: [xs.min, ys.min, z, xs.max, ys.max, z + p[:depth]], rings: rings }
      end

      # What a floor finish takes of a sheet that lies between near and far: a balcony is laid up to the wall, and the sheet stands on it.
      def floor_before(laid, axis, near, far)
        laid.flat_map do |s|
          next [] unless s[:box][axis] < far - 0.01 && s[:box][axis + 3] > near + 0.01

          rings = s[:rings].map { |ring| ring.map { |p| [p[axis], p[1 - axis]] } }
          runs_at(rings, [near, s[:box][axis]].max / 2.0 + [far, s[:box][axis + 3]].min / 2.0).map do |from, to|
            box = s[:box].dup
            box[1 - axis], box[4 - axis] = from, to
            { box: box }
          end
        end
      end

      def face(f, solids, floors, out, laid = [])
        known!(f, FACE_KEYS, 'the face')
        level, base = level!(f, floors)
        tag = tag!(f['kind'])
        thick = number!(f['thick_mm'], 'thick_mm', 1..300)
        wall = solids.find { |s| s[:id] == f['wall'] && s[:type] != 'slab' } || raise(ArgumentError, "there is no wall #{f['wall']}.")
        axis, way = SIDES[f['side']] || raise(ArgumentError, "side must be #{SIDES.keys.join(', ')}: front is the side with the smaller y, left with the smaller x.")
        along = 1 - axis
        raise ArgumentError, 'whole must be true or false.' unless [nil, true, false].include?(f['whole'])
        raise ArgumentError, "side #{f['side']} is an end of #{f['wall']}, not one of its faces." unless wall[:type] == 'column' || long(wall[:box])[0] == along

        at = wall[:box][way.positive? ? axis + 3 : axis]
        start = wall[:box][along]
        low = base + (f['base_mm'] ? number!(f['base_mm'], 'base_mm', -5000..50_000) : (f['whole'] ? 0.0 : wall[:box][2] - base))
        # From below its floor a sheet also covers the slab edge and the walls under it.
        flush = f['whole'] ? flush_with(at, axis, way, base, solids, floors, [low, base].min) : [wall]
        others = solids.reject { |s| flush.any? { |b| b[:id] == s[:id] && b[:type] == s[:type] } }
        others += floor_before(laid, axis, *[at, at + way * thick].minmax)
        air = nil
        if f['whole']
          if along.zero?
            carry, stop = corners_with((out[:sheets] || []).select { |p| p[:storey] == level }, at, way, thick)
            flush += carry
            others += stop
          end
          standing = solids.select { |s| %w[wall column].include?(s[:type]) && s[:box][2] <= base + 100 && s[:box][5] >= base + STANDS }
          air = air_before(wall, standing, along, at + way * 5) if standing.any?
          ends = [flush.map { |s| s[:box][along] }.min, flush.map { |s| s[:box][along + 3] }.max]
        end
        from = f['from_mm'] ? number!(f['from_mm'], 'from_mm', -1000..1_000_000) : (ends ? ends[0] - start : 0.0)
        to = f['to_mm'] ? number!(f['to_mm'], 'to_mm', 0..1_001_000) : (ends ? ends[1] : wall[:box][along + 3]) - start
        high = f['height_mm'] ? low + number!(f['height_mm'], 'height_mm', 20..50_000) : flush.map { |s| s[:box][5] }.max
        made = panel(along, at, way, start + from, start + to, low, high, thick, flush, others, air)
        made.select! { |p| overlap?([p[:at][along], p[:at][2], p[:at][along] + p[:outer].map(&:first).max, p[:at][2] + p[:outer].map(&:last).max], [wall[:box][along], [low, wall[:box][2]].min, *wall[:box].values_at(along + 3, 5)]) } if f['whole']
        raise ArgumentError, 'nothing of this face is free.' if made.empty?

        out[:notes] << 'A facade thinner than 10 mm lets the edges of columns and beams behind it show as dots from afar. Make it 15 mm.' if f['whole'] && thick < 10
        made.each_with_index do |p, i|
          out[:pieces] << p.merge(name: "#{f['id']}#{".#{i + 1}" if i.positive?}", layer: 'walls', storey: level, tag: tag, material: f['material'])
        end
        out[:sheets] = (out[:sheets] || []) + made.map { |p| p.merge(storey: level) } if f['whole'] && along == 1
        out[:rooms] << { 'id' => f['id'], 'storey' => level, 'walls_m2' => m2(made.sum { |p| p[:area] }) }
      end

      # The walls, columns, beams and slab edges of a storey that lie in one plane with a face, up to the next storey.
      def flush_with(at, axis, way, base, solids, floors, from)
        along = 1 - axis
        over = floors.values.select { |z| z > base + 500 }.min || Float::INFINITY
        parts = solids.select { |s| s[:box][5] > from + TOL && s[:box][2] < over - TOL }.flat_map do |s|
          next (s[:box][way.positive? ? axis + 3 : axis] - at).abs <= TOL ? [s] : [] unless s[:type] == 'slab'

          ring = (s[:rings] || [corners(s[:box])])[0]
          ring.each_index.filter_map do |i|
            a, b = ring[i - 1], ring[i]
            next unless [a, b].all? { |p| (p[axis] - at).abs <= TOL } && (a[along] - b[along]).abs > TOL

            inside = [(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0]
            inside[axis] -= way * 5
            next unless on?(s, *inside)

            box = s[:box].dup
            box[along], box[along + 3] = [a[along], b[along]].minmax
            s.merge(box: box)
          end
        end
        parts.map { |s| s[:box][5] > over ? s.merge(box: s[:box][0, 5] + [over]) : s }
      end

      # A whole side of the house has the open air before it. A wall of a closed court has not: then all of it counts.
      # Returns { stops: where walls and columns begin and end along the face, free: whether a spot along it is outside }.
      def air_before(wall, standing, along, across)
        ground = outside(standing) or return
        free = ->(u) { free?(ground, *(along.zero? ? [u, across] : [across, u])) }
        stops = standing.flat_map { |s| s[:box].values_at(along, along + 3) }
        middles = ticks(stops, wall[:box].values_at(along, along + 3)).each_cons(2).map { |a, b| (a + b) / 2.0 }
        middles.any?(&free) ? { stops: stops, free: free } : nil
      end

      # Where the sheets of front and back meet those of left and right: they run past an outer corner over the edge of the
      # other sheet, and stop at it in an inner one. sheets: the left and right pieces drawn already.
      # Returns [what carries the sheet past the corner, what stands in its way].
      def corners_with(sheets, at, way, thick)
        carry = []
        stop = []
        near, far = [at, at + way * thick].minmax
        sheets.each do |p|
          x, y, z = p[:at]
          up = ->(v) { runs_at([p[:outer], *p[:holes]], v - y).map { |a, b| [z + a, z + b] } }
          up.((near + far) / 2.0).each { |a, b| stop << { box: [x, near, a, x + p[:depth], far, b] } }
          up.(at - way * 0.5).each { |a, b| carry << { type: 'sheet', box: [x, at - 1, a, x + p[:depth], at + 1, b], openings: [] } }
        end
        [carry, stop]
      end

      # Where an upright line at u runs through a piece: [[from, to], ...].
      def runs_at(rings, u)
        rings.flat_map do |ring|
          ring.each_index.filter_map { |i| ring[i][1] if (ring[i - 1][0] > u) != (ring[i][0] > u) }
        end.sort.each_slice(2).select { |pair| pair.size == 2 }
      end

      # The ground around the house on a storey, as far as walls and columns leave it open.
      def outside(standing)
        boxes = standing.map { |s| s[:box].values_at(0, 1, 3, 4) }
        around = boxes.transpose.each_with_index.map { |v, i| i < 2 ? v.min - 1000 : v.max + 1000 }
        xs, ys, blocked = plan_grid(boxes, around)
        regions(xs, ys, [0, 0]) { |x, y| !blocked.(x, y) }[0]
      end

      # Grid lines at every side of the boxes, and whether a cell lies in one of them.
      def plan_grid(boxes, edge)
        xs, ys = [0, 1].map { |k| ticks(boxes.flat_map { |b| b.values_at(k, k + 2) }, edge.values_at(k, k + 2)) }
        full = Array.new(xs.size - 1) { Array.new(ys.size - 1, false) }
        boxes.each { |b| span(xs, b[0], b[2]).each { |i| span(ys, b[1], b[3]).each { |j| full[i][j] = true } } }
        column, row = [xs, ys].map { |list| list.each_cons(2).each_with_index.to_h { |(a, b), i| [(a + b) / 2.0, i] } }
        [xs, ys, ->(x, y) { full[column[x]][row[y]] }]
      end

      # What of a face is free: axis it runs along, at: where it lies across, way: the side the panel goes to. behind: what
      # carries it, less its openings; others: what stands in its way. A panel past the end of its wall goes round a corner.
      def panel(axis, at, way, from, to, low, high, thick, behind, others, air = nil)
        return [] if to - from < MIN_SIDE || high - low < MIN_SIDE

        across = 1 - axis
        near, far = [at, at + way * thick].minmax
        rect = ->(b) { [b[axis], b[2], b[axis + 3], b[5]] }
        cut = others.map { |s| s[:box] }.select { |b| b[across] < far - 0.01 && b[across + 3] > near + 0.01 }.map(&rect)
        solid = behind.map { |s| rect.(s[:box]) }
        ends = [solid.map { |b| b[0] }.min, solid.map { |b| b[2] }.max]
        holes = behind.flat_map do |s|
          next [] unless s[:type] == 'wall' && long(s[:box])[0] == axis

          s[:openings].map { |a, b, sill, head| [s[:box][axis] + a, s[:box][2] + sill, s[:box][axis] + b, s[:box][2] + head] }
        end
        all = solid + cut + holes
        xs = ticks(all.flat_map { |b| b.values_at(0, 2) } + (air ? air[:stops] : []), [from, to])
        zs = ticks(all.flat_map { |b| b.values_at(1, 3) }, [low, high])
        found = regions(xs, zs) do |u, z|
          next if air && !air[:free].(u)

          back = u.clamp(ends[0] + 0.01, ends[1] - 0.01)
          solid.any? { |b| within?(b, back, z) } && (holes + cut).none? { |b| within?(b, u, z) }
        end
        found.map do |part|
          u, z = part[:outer].transpose.map(&:min)
          spot = [0.0, 0.0, z]
          spot[axis] = u
          spot[across] = near
          shift = ->(ring) { ring.map { |p| [p[0] - u, p[1] - z] } }
          { at: spot, plane: axis.zero? ? 'XZ' : 'YZ', outer: shift.(part[:outer]), holes: part[:holes].map(&shift), depth: thick, area: part[:area], from_end: way.positive? == axis.zero? }
        end
      end

      # The sides of a space: { axis: it runs along, at: where it lies across, way: towards the room, from:, to: } and at both
      # ends whether it turns into the room (inner) and meets another side there.
      def edges(areas)
        areas.flat_map do |a|
          [a[:outer], *a[:holes]].flat_map do |ring|
            ring.each_index.map do |i|
              p, q = ring[i], ring[(i + 1) % ring.size]
              axis = (p[0] - q[0]).abs > (p[1] - q[1]).abs ? 0 : 1
              up = q[axis] > p[axis]
              # The room lies to the left of every side.
              way = axis.zero? ? (up ? 1 : -1) : (up ? -1 : 1)
              before = { inner: left?(ring[i - 1], p, q), met: true }
              after = { inner: left?(p, q, ring[(i + 2) % ring.size]), met: true }
              { axis: axis, at: p[1 - axis], way: way, from: [p[axis], q[axis]].min, to: [p[axis], q[axis]].max, turn_from: up ? before : after, turn_to: up ? after : before }
            end
          end
        end
      end

      def left?(a, b, c)
        (b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]) > 0
      end

      # A box with a face on this side of the room, over more than a sliver of its length.
      def touches?(box, e)
        across = 1 - e[:axis]
        (box[e[:way].positive? ? across + 3 : across] - e[:at]).abs <= TOL && [box[e[:axis] + 3], e[:to]].min - [box[e[:axis]], e[:from]].max > TOL
      end

      def long(box)
        box[3] - box[0] >= box[4] - box[1] ? [0, 1] : [1, 0]
      end

      def corners(box)
        [[box[0], box[1]], [box[3], box[1]], [box[3], box[4]], [box[0], box[4]]]
      end

      def bounds(ring)
        xs, ys = ring.transpose
        [xs.min, ys.min, xs.max, ys.max]
      end

      def overlap?(a, b)
        [a[2], b[2]].min - [a[0], b[0]].max > TOL && [a[3], b[3]].min - [a[1], b[1]].max > TOL
      end

      def within?(box, x, y)
        x > box[0] && x < box[2] && y > box[1] && y < box[3]
      end

      def free?(area, x, y)
        inside?(area[:outer], x, y) && area[:holes].none? { |h| inside?(h, x, y) }
      end

      def on?(slab, x, y)
        outer, *holes = slab[:rings] || [corners(slab[:box])]
        inside?(outer, x, y) && holes.none? { |h| inside?(h, x, y) }
      end

      def inside?(ring, x, y)
        ring.each_index.count do |i|
          a, b = ring[i - 1], ring[i]
          (a[1] > y) != (b[1] > y) && x < a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]).to_f
        end.odd?
      end

      # The border of some cells as rings with the cells to their left: the outline runs counter-clockwise, holes clockwise.
      def trace(cells, xs, ys)
        have = cells.to_h { |c| [c, true] }
        after = Hash.new { |h, k| h[k] = [] }
        cells.each do |i, j|
          after[[i, j]] << [i + 1, j] unless have[[i, j - 1]]
          after[[i + 1, j]] << [i + 1, j + 1] unless have[[i + 1, j]]
          after[[i + 1, j + 1]] << [i, j + 1] unless have[[i, j + 1]]
          after[[i, j + 1]] << [i, j] unless have[[i - 1, j]]
        end
        rings = []
        until after.empty?
          first = after.keys.first
          ring = [first]
          here = after[first].shift
          after.delete(first) if after[first].empty?
          until here == first
            last = ring.last
            ring << here
            # Where two cells touch at a corner only, turn left and stay with the same cell.
            turn = after[here].max_by { |c| (here[0] - last[0]) * (c[1] - here[1]) - (here[1] - last[1]) * (c[0] - here[0]) }
            after[here].delete_at(after[here].index(turn))
            after.delete(here) if after[here].empty?
            here = turn
          end
          points = ring.map { |i, j| [xs[i], ys[j]] }
          rings << points.each_index.reject { |i| (0..1).any? { |k| points[i - 1][k] == points[i][k] && points[i][k] == points[(i + 1) % points.size][k] } }.map { |i| points[i] }
        end
        size = ->(ring) { ring.each_index.sum { |i| ring[i - 1][0] * ring[i][1] - ring[i][0] * ring[i - 1][1] } / 2.0 }
        outer, holes = rings.partition { |ring| size.(ring).positive? }
        { outer: outer.max_by(&size), holes: holes, area: rings.sum(&size) }
      end
    end
  end

  def self.create_finishes(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    ensure_root_editing_context(model)
    house, rows = finish_house(model, request['house'])
    solids, floors, paths = finish_frame(model, rows)
    shift = rows.first['origin'] || [0, 0]
    plan = FinishPlan.read(request['rooms'], request['faces'], solids, floors, finish_laid(model, paths, shift), finish_stairs(model, paths, shift))
    tags = { 'floor' => 'A-FINISH-FLOOR', 'walls' => 'A-FINISH-WALL', 'ceiling' => 'A-FINISH-CEILING' }
    names = model.layers.map(&:name)
    specs = FinishPlan.from_left(plan[:pieces]).map do |p|
      # A company template may number its tags otherwise.
      tag = names.include?(p[:tag]) ? p[:tag] : names.select { |n| n.start_with?(p[:tag]) }.min || p[:tag]
      spec = extrusion_spec({ 'name' => p[:name], 'plane' => p[:plane], 'origin_mm' => [0, 0, 0], 'points_mm' => p[:outer], 'holes_mm' => p[:holes], 'depth_mm' => p[:depth], 'tag' => tag }.merge(p[:material] ? { 'material' => p[:material] } : {}))
      [p, spec, validate_parent_path(nil, paths[p[:storey]] + [tags[p[:layer]]])]
    rescue ArgumentError, RuntimeError => e
      raise ArgumentError, "Nothing was drawn. #{p[:name]}: #{e.message}"
    end
    again = specs.select { |p, _, path| finish_group(model, path)&.definition&.entities&.any? { |e| e.is_a?(Sketchup::Group) && e.name == p[:name] } }.map { |p, _, _| p[:name] }
    raise ArgumentError, "Already in the model: #{again.first(20).join(', ')}. Ask the user and delete the old ones first, or give other ids." if again.any?

    count = plan[:pieces].group_by { |p| p[:layer] }.map { |k, l| "#{k}: #{l.size}" }.join(', ')
    raise 'User declined in SketchUp.' unless confirm_edit("Draw finishes in #{house || 'this model'}?\n\n#{count}\n#{plan[:rooms].map { |r| r['id'] }.first(30).join(', ')}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    made = []
    model.start_operation('Create Finishes', true)
    begin
      structure_tags(model, specs)
      specs.group_by { |_, _, path| path }.each do |path, list|
        target = resolve_parent_path_entities(model, path)
        list.each do |p, spec, _|
          group = extrude_group(model, target, spec, [])
          # Its own corner is where the pattern of its tiles starts.
          group.transform!(Geom::Transformation.translation([p[:at][0] + shift[0], p[:at][1] + shift[1], p[:at][2]].map(&:mm)))
          made << group
        end
      end
      tag_storeys(model, specs)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    sills = (plan[:sills] || []).uniq
    notes = plan[:notes] + (sills.any? ? ["The floor runs through the doors of #{sills.first(20).join(', ')}: call place_doors with the ids of the doors that stand there already, so that they stand on top of it."] : [])
    { 'created' => made.map { |g| g.persistent_id.to_s }, 'names' => plan[:pieces].map { |p| p[:name] }, 'rooms' => plan[:rooms], 'not_solid' => made.reject(&:manifold?).map(&:name), 'to_look_at' => notes,
      'next_step' => 'rooms gives the measured areas in square metres. Show the user a picture, then run check_clashes and check_model. Before a perspective, hide_seams takes away the lines between parts of one plane.' }
  end

  # The parts create_walls or the 2D plan built, of one house: its name and its rows.
  def self.finish_house(model, wanted)
    houses = PlanCheck.stored(model).group_by { |e| e['house'] }
    # A house that was deleted leaves its plan behind.
    houses = houses.select { |_, own| own.any? { |e| model.find_entity_by_persistent_id(e['entity'].to_i)&.valid? } }
    raise ArgumentError, 'There are no walls built with create_walls or the 2D plan in this model. Build them first, or draw the finishes with create_extrusions.' if houses.empty?
    raise ArgumentError, "There is no house #{wanted}. Houses: #{houses.keys.compact.join(', ')}." if wanted && !houses.key?(wanted)
    raise ArgumentError, "Give house: #{houses.keys.map { |h| h || 'null' }.join(', ')}." if houses.size > 1 && !wanted

    [wanted || houses.keys.first, houses[wanted || houses.keys.first]]
  end

  # The frame as FinishPlan reads it, in the mm of the plan, the level each storey starts on, and the groups each storey lies in.
  def self.finish_frame(model, rows)
    raise ArgumentError, 'The parts of this house were built with different origin_mm.' if rows.map { |e| e['origin'] || [0, 0] }.uniq.size > 1

    dx, dy = rows.first['origin'] || [0, 0]
    kinds = { 'A-WALL' => 'wall', 'S-COLUMN' => 'column', 'S-BEAM' => 'beam', 'S-SLAB' => 'slab' }
    floors = {}
    paths = {}
    held = collect_paths(model)
    solids = rows.filter_map do |row|
      entity = model.find_entity_by_persistent_id(row['entity'].to_i)
      chain = entity&.valid? && held[row['entity']]
      next unless chain

      holder = chain[-2]
      type = kinds[tag_key(holder&.layer)] || kinds[holder&.name] || kinds[tag_key(entity.layer)] or next
      box = row['box']
      box = [box[0] - dx, box[1] - dy, box[2], box[3] - dx, box[4] - dy, box[5]]
      storey = chain[-3]
      if type == 'wall' && storey
        paths[storey.name] ||= chain[0..-3].map(&:name)
        floors[storey.name] = [floors[storey.name], box[2]].compact.min
      end
      { id: row['id'], type: type, box: box, openings: row['openings'] }.merge(type == 'slab' ? { rings: slab_rings(entity, box) } : {})
    end
    raise ArgumentError, 'The walls of this house are no longer where they were built.' if floors.empty?

    [solids, floors, paths]
  end

  # Floor finishes of calls before, in the mm of the plan: they were placed in it, whatever moved the storey since.
  def self.finish_laid(model, paths, shift)
    paths.values.flat_map do |path|
      group = finish_group(model, path + ['A-FINISH-FLOOR']) or next []

      group.definition.entities.grep(Sketchup::Group).map do |g|
        low, high = [g.bounds.min, g.bounds.max].map { |p| [p.x.to_mm - shift[0], p.y.to_mm - shift[1], p.z.to_mm] }
        { box: low + high, rings: slab_rings(g, low + high) || [[[low[0], low[1]], [high[0], low[1]], [high[0], high[1]], [low[0], high[1]]]] }
      end
    end
  end

  # The edges of every solid in the stairs of these storeys, in the mm of the plan.
  def self.finish_stairs(model, paths, shift)
    out = []
    walk = lambda do |group, tr|
      tr *= group.transformation
      inner = group.definition.entities.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
      inner.each { |e| walk.call(e, tr) }
      lines = group.definition.entities.grep(Sketchup::Edge)
      next if lines.empty? || group.definition.entities.grep(Sketchup::Face).empty?

      out << lines.map { |l| [l.start, l.end].map { |v| v.position.transform(tr).then { |p| [p.x.to_mm - shift[0], p.y.to_mm - shift[1], p.z.to_mm] } } }
    end
    paths.each_value do |path|
      chain = (0...path.size).map { |i| finish_group(model, path[0..i]) }
      next unless chain.all?

      at = chain.reduce(IDENTITY) { |tr, g| tr * g.transformation }
      chain.last.definition.entities.grep(Sketchup::Group).each { |g| walk.call(g, at) if [tag_key(g.layer), g.name].any? { |n| %w[A-STAIR S-STAIR].include?(n) } }
    end
    out
  end

  # persistent id => the groups down to it, itself last.
  def self.collect_paths(model)
    out = {}
    walk = lambda do |entities, chain|
      entities.each do |e|
        next unless e.is_a?(Sketchup::Group)

        out[e.persistent_id.to_s] ||= chain + [e]
        walk.call(e.definition.entities, chain + [e]) if chain.size < 6
      end
    end
    walk.call(model.entities, [])
    out
  end

  # Outline and holes of a slab from its upper face; its own axes do not matter, its box says where it lies.
  def self.slab_rings(entity, box)
    up = entity.definition.entities.grep(Sketchup::Face).select { |f| f.normal.z > 0.999 }.max_by { |f| f.vertices.map { |v| v.position.z }.max }
    return unless up

    rings = [up.outer_loop, *up.loops.reject(&:outer?)].map { |l| l.vertices.map { |v| [v.position.x.to_mm, v.position.y.to_mm] } }
    x, y = rings[0].transpose.map(&:min)
    rings.map { |ring| ring.map { |p| [(p[0] - x + box[0]).round(2), (p[1] - y + box[1]).round(2)] } }
  end

  def self.finish_group(model, path)
    path.reduce(nil) { |held, seg| (held ? held.definition.entities : model.entities).grep(Sketchup::Group).find { |g| g.name == seg } || break }
  end
end
