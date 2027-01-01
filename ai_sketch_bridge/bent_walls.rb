module AISketchBridge
  # A wall that turns corners, or that other walls run into, drawn as one body. Each straight stretch of it is a wall
  # of its own for doors and windows: two parallel upright faces as far apart as the wall is thick, between its inner
  # corners. An opening changes those two faces, the sides of the opening and, for a door, the underside of the wall;
  # every other face stays as it is. Plain Ruby, no SketchUp calls, mm: tests/test_bent_walls.rb.
  # A face is { ring:, holes:, normal: } with corners [x, y, z]; normal points out of the wall.
  module BentWalls
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[ON THICK MIN_LENGTH MIN_HEIGHT FACES].each { |c| remove_const(c) if const_defined?(c, false) }
    ON = 0.1
    THICK = (40.0..600.0).freeze
    MIN_LENGTH = 400.0
    MIN_HEIGHT = 1000.0
    # A straight box has six. More than this is furniture or a whole building, not a wall.
    FACES = (7..400).freeze

    class << self
      # The straight stretches, in the order of where they start, so that a change does not number them anew:
      # { origin:, along:, thickness:, length:, height:, state:, blocked:, pair:, sides:, rest: }
      # origin, along and state are those of read_wall, in world mm. blocked: openings that do not go through.
      def stretches(faces)
        upright = faces.each_index.select { |i| faces[i][:normal][2].abs < 1e-3 && faces[i][:ring].map(&:last).minmax.then { |a, b| b - a } >= MIN_HEIGHT }
        found = upright.flat_map do |i|
          n = faces[i][:normal]
          along = [-n[1], n[0]]
          # The front of a wall is the face that read_wall takes: its wall runs to +x, or to +y.
          next [] if along[0] < -0.001 || (along[0].abs <= 0.001 && along[1].negative?)

          behind = upright.filter_map do |k|
            m = faces[k][:normal]
            next unless n[0] * m[0] + n[1] * m[1] < -0.9999

            apart = (0..1).sum { |c| (faces[i][:ring][0][c] - faces[k][:ring][0][c]) * n[c] }
            [apart, k] if THICK.cover?(apart)
          end
          taken = []
          behind.sort.filter_map do |apart, k|
            from, to = [i, k].map { |f| faces[f][:ring].map { |p| p[0] * along[0] + p[1] * along[1] }.minmax }.transpose.then { |a, b| [a.max, b.min] }
            next if to - from < MIN_LENGTH || to - from < apart || taken.any? { |a, b| a < to - 1 && from < b - 1 }

            taken << [from, to]
            stretch(faces, i, k, along, from, to, apart)
          end
        end
        found.sort_by { |s| [*s[:origin].map(&:round), s[:along][1].round(3)] }
      end

      # What to take away and what to draw so that the stretch has these openings:
      # { remove: [index], add: [{ ring:, holes:, normal:, like: index, reveal: }] }
      def cut(faces, part, openings)
        old = part[:state][:openings]
        same = ->(a, b) { a[:ring].size == b[:ring].size && a[:ring].zip(b[:ring]).all? { |p, q| (p[0] - q[0]).abs < 0.05 && (p[1] - q[1]).abs < 0.05 } }
        gone = old.reject { |o| openings.any? { |x| same.call(o, x) } }
        made = openings.reject { |o| old.any? { |x| same.call(o, x) } }
        clear_of(part[:blocked], made)
        remove = part[:pair].dup
        add = []
        front = faces[part[:pair][0]][:normal]
        [[0.0, 1], [part[:thickness], -1]].each_with_index do |(depth, sign), k|
          face = faces[part[:pair][k]]
          own = [face[:ring], *face[:holes]].flat_map { |r| flat(part, r) }.reject { |p| gone.any? { |o| on_line?(o, p) } }
          outer, holes = WallOpenings.rings(part[:sides][k], part[:rest][k] + openings)
          outer, *holes = [outer, *holes].map { |r| with_corners(r, own).map { |p| world(part, p, depth) } }
          add << { ring: outer, holes: holes, normal: front.map { |c| c * sign }, like: part[:pair][k] }
        end

        sides = gone.flat_map { |o| faces.each_index.select { |i| !remove.include?(i) && side_of?(part, o, faces[i], front) } }.uniq
        remove.concat(sides)
        made.each { |o| add.concat(reveals(part, o, sides.first || part[:pair][0])) }
        doors = [gone, made].map { |l| l.select { |o| o[:kind] == 'door' } }
        below = doors.all?(&:empty?) ? [] : undersides(faces, part)
        unless below.empty?
          remove.concat(below)
          add.concat(underside(faces.values_at(*below), part, *doors).map { |f| f.merge(like: below.first) })
        end
        { remove: remove, add: add }
      end

      # An opening may not touch a niche or a step that only one face of the wall has.
      def clear_of(blocked, openings)
        hit = openings.any? { |o| blocked.any? { |b| o[:from] < b[:to] + 1 && b[:from] < o[:to] + 1 && o[:sill] < b[:head] + 1 && b[:sill] < o[:head] + 1 } }
        raise ArgumentError, 'These openings do not fit: they meet a niche or another wall at this place.' if hit
      end

      private

      def stretch(faces, front, back, along, from, to, apart)
        corner = faces[front][:ring][0]
        here = corner[0] * along[0] + corner[1] * along[1]
        part = { origin: [corner[0] + along[0] * (from - here), corner[1] + along[1] * (from - here), faces[front][:ring].map(&:last).min],
                 along: along, thickness: apart, length: to - from, pair: [front, back] }
        sides = part[:pair].map { |i| WallOpenings.read(flat(part, faces[i][:ring]), faces[i][:holes].map { |h| flat(part, h) }) }
        return nil if sides.any? { |s| s[:base].abs > WallOpenings::TOL }

        through, rest = sides[0][:openings].partition do |o|
          o[:from] > 1 && o[:to] < part[:length] - 1 && sides[1][:openings].any? { |x| twin?(o, x) }
        end
        rest = [rest, sides[1][:openings].reject { |x| through.any? { |o| twin?(o, x) } }]
        contour = sides.map { |s| clip(s[:contour], part[:length]) }.reject { |c| c.size < 3 }.min_by { |c| c.map(&:last).max }
        return nil unless contour

        state = { contour: contour, openings: WallOpenings.number(through), base: sides[0][:base] }
        height = contour.map(&:last).max
        return nil if height < MIN_HEIGHT || !WallOpenings.wall_size?(state, apart)

        part.merge(height: height, state: state, sides: sides, rest: rest, blocked: rest.flatten.select { |o| o[:from] < part[:length] && o[:to] > 0 })
      end

      def twin?(a, b) = a[:kind] == b[:kind] && %i[from to sill head].all? { |k| (a[k] - b[k]).abs <= 1 } && a[:ring].size == b[:ring].size

      def flat(part, ring)
        o, a = part.values_at(:origin, :along)
        ring.map { |x, y, z| [(x - o[0]) * a[0] + (y - o[1]) * a[1], z - o[2]] }
      end

      # depth 0 is the front face; the front looks along (ay, -ax).
      def world(part, point, depth)
        o, a = part.values_at(:origin, :along)
        [o[0] + a[0] * point[0] - a[1] * depth, o[1] + a[1] * point[0] + a[0] * depth, o[2] + point[1]]
      end

      def depth_of(part, point)
        o, a = part.values_at(:origin, :along)
        (point[1] - o[1]) * a[0] - (point[0] - o[0]) * a[1]
      end

      # The part of an outline between 0 and length.
      def clip(ring, length)
        [[0.0, 1], [length, -1]].each do |edge, side|
          inside = ->(p) { (p[0] - edge) * side >= -1e-6 }
          ring = ring.each_with_index.flat_map do |p, i|
            q = ring[(i + 1) % ring.size]
            out = inside.call(p) ? [p] : []
            next out if inside.call(p) == inside.call(q)

            t = (edge - p[0]) / (q[0] - p[0])
            out << [edge.to_f, p[1] + (q[1] - p[1]) * t]
          end
        end
        ring.each_with_object([]) { |p, out| out << p unless out.any? && Math.hypot(p[0] - out.last[0], p[1] - out.last[1]) < ON }
            .then { |r| r.size > 1 && Math.hypot(r[0][0] - r[-1][0], r[0][1] - r[-1][1]) < ON ? r[0..-2] : r }
      end

      # The sides of an opening as a line: a door is open at the bottom.
      def segments(opening)
        ring = opening[:ring]
        opening[:kind] == 'door' ? ring.each_cons(2).to_a : ring.zip(ring.rotate)
      end

      def on_line?(opening, point)
        segments(opening).any? { |a, b| near?(a, b, point) }
      end

      def near?(a, b, p)
        du, dv = b[0] - a[0], b[1] - a[1]
        long = du * du + dv * dv
        t = long.zero? ? 0 : (((p[0] - a[0]) * du + (p[1] - a[1]) * dv) / long).clamp(0, 1)
        Math.hypot(p[0] - a[0] - du * t, p[1] - a[1] - dv * t) < ON
      end

      # Corners in the middle of a straight line were dropped when the face was read. A face beside it has them still.
      def with_corners(ring, own)
        ring.zip(ring.rotate).flat_map do |a, b|
          between = own.select { |p| near?(a, b, p) && [a, b].all? { |q| Math.hypot(p[0] - q[0], p[1] - q[1]) > ON } }
          [a] + between.uniq { |p| p.map { |c| c.round(1) } }.sort_by { |p| Math.hypot(p[0] - a[0], p[1] - a[1]) }
        end
      end

      def side_of?(part, opening, face, front)
        return false unless (0..1).sum { |c| face[:normal][c] * front[c] }.abs < 0.01

        face[:ring].all? { |p| depth_of(part, p).between?(-ON, part[:thickness] + ON) } && flat(part, face[:ring]).all? { |p| on_line?(opening, p) }
      end

      # The sides of an opening look into it.
      def reveals(part, opening, like)
        ring = opening[:ring]
        turn = ring.zip(ring.rotate).sum { |a, b| a[0] * b[1] - b[0] * a[1] }.positive? ? 1 : -1
        a = part[:along]
        segments(opening).map do |p, q|
          long = Math.hypot(q[0] - p[0], q[1] - p[1])
          u, v = -(q[1] - p[1]) / long * turn, (q[0] - p[0]) / long * turn
          { ring: [world(part, p, 0.0), world(part, q, 0.0), world(part, q, part[:thickness]), world(part, p, part[:thickness])], holes: [],
            normal: [a[0] * u, a[1] * u, v], like: like, reveal: true }
        end
      end

      def undersides(faces, part)
        faces.each_index.select { |i| faces[i][:normal][2] < -0.999 && faces[i][:ring].all? { |p| (p[2] - part[:origin][2]).abs < ON } }
      end

      # The underside with the floors of old doors filled and those of new ones taken out. Its edges are followed round
      # again afterwards, so a door may split it, join two halves, or open a ring of walls.
      def underside(list, part, gone, made)
        points = []
        spot = lambda do |x, y|
          points.index { |p| Math.hypot(p[0] - x, p[1] - y) < ON } || (points << [x, y]).size - 1
        end
        edges = list.flat_map do |f|
          [f[:ring], *f[:holes]].each_with_index.flat_map do |r, i|
            # Seen from above, the outline runs clockwise and its holes the other way.
            r = r.reverse if area(r).positive? == i.zero?
            r.map { |p| spot.call(p[0], p[1]) }.then { |ids| ids.zip(ids.rotate) }
          end
        end
        edges.reject! { |a, b| a == b }
        edges.dup.each { |a, b| (i = edges.index([b, a])) && (k = edges.index([a, b])) && [i, k].max(2).each { |x| edges.delete_at(x) } }
        odd = -> { raise ArgumentError, 'These openings do not fit: the underside of this wall is not flat there. Draw the wall again as a closed solid.' }
        jambs = ->(o) { [o[:from], o[:to]].map { |u| [0.0, part[:thickness]].map { |d| world(part, [u, 0], d)[0, 2].then { |p| spot.call(*p) } } } }
        join = lambda do |v|
          before = edges.select { |_, b| b == v }
          after = edges.select { |a, _| a == v }
          next unless before.size == 1 && after.size == 1 && near?(points[before[0][0]], points[after[0][1]], points[v])

          edges.delete(before[0])
          edges[edges.index(after[0])] = [before[0][0], after[0][1]]
        end

        gone.each do |o|
          (a0, a1), (b0, b1) = jambs.call(o)
          [[a0, a1], [b0, b1]].each { |x, y| edges.delete([x, y]) || edges.delete([y, x]) || odd.call }
          [[a0, b0], [a1, b1]].each { |x, y| edges << (edges.any? { |_, e| e == x } ? [x, y] : [y, x]) }
          [a0, a1, b0, b1].each(&join)
        end
        made.each do |o|
          (a0, a1), (b0, b1) = jambs.call(o)
          # The edges under both faces, each cut where the door begins and ends.
          forward = [[a0, b0], [a1, b1]].map do |x, y|
            inner = points.each_index.select { |v| ![x, y].include?(v) && near?(points[x], points[y], points[v]) }
            inner.each(&join)
            edge = edges.find { |p, q| [x, y].all? { |v| near?(points[p], points[q], points[v]) } } || odd.call
            on = ->(v) { (0..1).sum { |c| (points[v][c] - points[edge[0]][c])**2 } }
            first, last = [x, y].sort_by(&on)
            edges.delete(edge)
            edges << [edge[0], first] << [last, edge[1]]
            edges.reject! { |p, q| p == q }
            first == x
          end
          odd.call if forward[0] == forward[1]
          edges.concat(forward[0] ? [[a0, a1], [b1, b0]] : [[a1, a0], [b0, b1]])
        end
        outlines(edges, points, odd).map do |ring, holes|
          { ring: ring, holes: holes, normal: [0.0, 0.0, -1.0] }.then { |f| lift(f, part[:origin][2]) }
        end
      end

      def lift(face, z)
        face.merge(ring: face[:ring].map { |x, y| [x, y, z] }, holes: face[:holes].map { |h| h.map { |x, y| [x, y, z] } })
      end

      # Edges followed round to closed lines: [[outline, its holes]].
      def outlines(edges, points, odd)
        after = edges.group_by(&:first)
        odd.call if after.any? { |_, l| l.size > 1 }
        rings = []
        until after.empty?
          start = at = after.keys.first
          ring = []
          loop do
            ring << points[at]
            at = (after.delete(at) || odd.call)[0][1]
            break if at == start
          end
          rings << ring
        end
        outer, holes = rings.partition { |r| area(r).negative? }
        outer.map { |r| [r, holes.select { |h| inside?(r, h[0]) }] }
      end

      def area(ring) = ring.zip(ring.rotate).sum { |a, b| a[0] * b[1] - b[0] * a[1] } / 2.0

      def inside?(ring, point)
        ring.zip(ring.rotate).count { |a, b| (a[1] > point[1]) != (b[1] > point[1]) && point[0] < a[0] + (b[0] - a[0]) * (point[1] - a[1]) / (b[1] - a[1]) }.odd?
      end
    end
  end

  # The straight walls in a part: one for a straight wall, one for each stretch of a wall that turns, none for other parts.
  def self.read_walls(entity, parent_tr)
    one = read_wall(entity, parent_tr)
    one ? [one] : read_bent_wall(entity, parent_tr)
  end

  # Each stretch like read_wall gives it, with part: its number. The ids of its openings start at o101 in the first
  # stretch and at o201 in the second, so an id says which one is meant.
  def self.read_bent_wall(entity, parent_tr)
    ents = entity.definition.entities
    faces = ents.grep(Sketchup::Face)
    return [] if !BentWalls::FACES.cover?(faces.size) || ents.any? { |e| e.respond_to?(:definition) }

    world = parent_tr * entity.transformation
    return [] unless entity.definition.bounds.then { |b| (0..7).map { |i| b.corner(i).transform(world).z.to_mm }.minmax }.then { |a, b| b - a >= BentWalls::MIN_HEIGHT }

    BentWalls.stretches(face_rings(faces, world)).each_with_index.map do |s, k|
      along = Geom::Vector3d.new(*s[:along], 0)
      { world: world, origin: Geom::Point3d.new(*s[:origin].map(&:mm)), along: along, normal: along.cross(Z_AXIS), thickness: s[:thickness].mm,
        state: s[:state].merge(openings: part_numbers(s[:state][:openings], k + 1)), length: s[:length], height: s[:height],
        front_material: faces[s[:pair][0]].material, back_material: faces[s[:pair][1]].material, edge_material: nil, curved: false,
        part: k + 1, blocked: s[:blocked] }
    end
  end

  def self.part_numbers(openings, part)
    openings.each { |o| o[:id] = "o#{part * 100 + o[:id][1..].to_i}" }
  end

  # Faces as BentWalls takes them, in world mm.
  def self.face_rings(faces, world)
    place = ->(loop) { loop.vertices.map { |v| v.position.transform(world).to_a.map(&:to_mm) } }
    faces.map do |f|
      outer = f.outer_loop
      ring = place.call(outer)
      # The normal of the corners themselves: a stretched group bends the one of the face.
      n = ring.zip(ring.rotate).each_with_object([0.0, 0.0, 0.0]) do |(a, b), sum|
        sum[0] += (a[1] - b[1]) * (a[2] + b[2])
        sum[1] += (a[2] - b[2]) * (a[0] + b[0])
        sum[2] += (a[0] - b[0]) * (a[1] + b[1])
      end
      long = Math.sqrt(n.sum { |c| c * c })
      seen = f.normal.transform(world)
      long = -long if n[0] * seen.x + n[1] * seen.y + n[2] * seen.z < 0
      { ring: ring, holes: (f.loops - [outer]).map(&place), normal: n.map { |c| long.zero? ? 0.0 : c / long } }
    end
  end

  # Inside an open operation: one stretch of a bent wall with other openings. Read again first, as another stretch of
  # the same part may have been changed in this operation.
  def self.redraw_stretch(entity, parent_tr, wall, openings)
    world = parent_tr * entity.transformation
    back = world.inverse
    ents = entity.definition.entities
    faces = ents.grep(Sketchup::Face)
    flat = face_rings(faces, world)
    o = wall[:origin].to_a.map(&:to_mm)
    part = BentWalls.stretches(flat).find { |s| s[:origin].zip(o).all? { |a, b| (a - b).abs < 1 } && (s[:length] - wall[:length]).abs < 1 && (s[:thickness] - wall[:thickness].to_mm).abs < 1 && s[:along][0] * wall[:along].x + s[:along][1] * wall[:along].y > 0.999 }
    raise "'#{entity.name}' changed meanwhile. Try again." unless part

    # Two doors may cut a ring of walls in two bodies, so the edges are asked and not the group.
    closed = -> { ents.grep(Sketchup::Edge).all? { |e| e.faces.size == 2 } }
    solid = closed.call
    plan = BentWalls.cut(flat, part, openings)
    looks = plan[:add].map { |f| faces[f[:like]].then { |x| [x.material, x.back_material, x.layer] } }
    edges = plan[:remove].flat_map { |i| faces[i].edges }.uniq
    ents.erase_entities(faces.values_at(*plan[:remove]))
    ents.erase_entities(edges.select { |e| e.valid? && e.faces.empty? })

    point = ->(p) { Geom::Point3d.new(*p.map(&:mm)).transform(back) }
    reveals = []
    plan[:add].zip(looks).each do |f, (material, back_material, layer)|
      face = ents.add_face(f[:ring].map(&point))
      raise "Could not redraw '#{entity.name}'." unless face

      f[:holes].each do |ring|
        hole = ents.add_face(ring.map(&point))
        raise "Could not cut an opening in '#{entity.name}'." unless hole && hole != face

        hole.erase!
      end
      face.reverse! if face.normal.dot(Geom::Vector3d.new(*f[:normal]).transform(back)).negative?
      face.material = material
      face.back_material = back_material
      face.layer = layer
      reveals << face if f[:reveal]
    end
    # An arc reads as one surface.
    reveals.flat_map(&:edges).uniq.each do |e|
      next unless e.faces.size == 2 && (e.faces - reveals).empty? && e.faces[0].normal.angle_between(e.faces[1].normal) <= 15.degrees + 0.002

      e.soft = e.smooth = true
    end
    raise "Could not rebuild '#{entity.name}' as a closed solid." if solid && !closed.call
  end
end
