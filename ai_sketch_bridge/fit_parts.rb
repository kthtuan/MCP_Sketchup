module AISketchBridge
  %i[FIT_NEAR_MM].each { |c| remove_const(c) if const_defined?(c, false) }
  # Cuts or lengthens the end of a part so that it lies on the surface of the part it meets: a transom under an
  # arch, a truss member on a sloped chord or a round tube, a wall under a stair or a sloped roof. The new end is
  # worked out from the real faces of the neighbour, so it follows curves, creases and steps. Plain Ruby on
  # numbers in mm, no SketchUp calls: tests/test_fit_parts.rb.
  module FitParts
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[SNAP_MM MIN_AREA_MM2 MIN_LEFT_MM MAX_PIECES COVER_TOL SHIFTS_MM FINE_WIDTH_MM FINE_EDGE_MM].each { |c| remove_const(c) if const_defined?(c, false) }
    SNAP_MM = 0.03          # SketchUp merges points closer than about 0.025 mm
    MIN_AREA_MM2 = 1e-6     # only rounding noise: a dropped sliver would leave the new end open
    MIN_LEFT_MM = 1.0       # what must be left of the part, along the direction of the cut
    MAX_PIECES = 6000
    COVER_TOL = 0.005
    # When corners of both parts fall within a hair of each other the new end may not close, or gets faces too
    # fine for SketchUp. The neighbour is then read a fraction of a millimetre to the side, which is far below
    # what can be seen or built.
    SHIFTS_MM = [[0.0, 0.0], [0.11, 0.07], [-0.07, 0.11], [-0.11, -0.07], [0.07, -0.11],
                 [0.25, 0.13], [-0.13, 0.25], [-0.25, -0.13], [0.13, -0.25]].freeze
    FINE_WIDTH_MM = 0.06    # SketchUp refuses a sliver narrower than this ("Points are not planar")
    FINE_EDGE_MM = 0.05

    class << self
      # faces:   [{ n: unit outward normal, loops: [outer, hole, ...], tris: [[a, b, c], ...] }, ...] of one closed part.
      # dir:     unit vector out of the end that is fitted. targets: [{ n:, tris: }, ...] of the parts it meets.
      # gap:     distance to leave open. start: how far from the other end the search begins.
      # partial: true keeps the old end where no target lies ahead (a wall longer than the stair above it).
      # Returns { faces: [{ loops:, n: a vector on its outer side, from: index of the old face, end: true for the new end }], cut_mm:, added_mm:, covered: }.
      def fit(faces, dir, targets, gap: 0.0, start: MIN_LEFT_MM, partial: false)
        best = nil
        SHIFTS_MM.each_with_index do |shift, i|
          got = attempt(faces, dir, targets, gap, start, partial, shift)
          next unless got

          best = got if best.nil? || got[:finest] > best[:finest]
          break if got[:finest] >= 1
        rescue ArgumentError
          raise if i.zero?
        end
        return best if best

        raise ArgumentError, 'The new end could not be closed. Move the part by a millimetre, or fit to a simpler part.'
      end

      def attempt(faces, dir, targets, gap, start, partial, shift)
        u, v = axes(dir)
        flat = ->(p) { [dot(p, u), dot(p, v), dot(p, dir)] }
        seen = ->(p) { [dot(p, u) + shift[0], dot(p, v) + shift[1], dot(p, dir)] }
        faces = faces.map { |f| { n: f[:n], loops: f[:loops].map { |l| l.map(&flat) }, tris: f[:tris].map { |t| t.map(&flat) } } }
        levels = faces.flat_map { |f| f[:loops].flatten(1).map(&:last) }
        foot = levels.min
        ends = end_faces(faces, dir)
        raise ArgumentError, 'This part has no end facing that way.' if ends.empty?

        section = ends.flat_map { |i| faces[i][:tris].map { |t| ccw(t) } }.select { |t| area(t) > MIN_AREA_MM2 }
        whole = section.sum { |t| area(t) }
        facing = ->(&test) { targets.select { |f| test.call(dot(f[:n], dir)) }.flat_map { |f| f[:tris].filter_map { |t| plane(t.map(&seen)) } } }
        ahead = facing.call { |slope| slope < -1e-3 }
        pieces = section.flat_map { |t| first_hits(t, ahead, foot + start, gap) }
        if inside_at_start?(section, facing.call { |slope| slope > 1e-3 }, pieces, foot + start, gap)
          raise ArgumentError, 'The other part reaches down past the far end of this one, so nothing would be left there. Shorten the part first.'
        end
        covered = whole.zero? ? 0.0 : pieces.sum { |p| area(p[:ring]) } / whole
        raise ArgumentError, 'Nothing of the other part lies ahead of this end.' if covered < COVER_TOL

        if covered < 1 - COVER_TOL
          unless partial
            raise ArgumentError, format('Only %.0f%% of this end meets the other part, the rest runs past it. Name every part it meets in to_ids, or make it narrower.', covered * 100)
          end

          old = ends.flat_map { |i| faces[i][:tris].filter_map { |t| plane(t) } }
          pieces += rest_of(section, pieces) { |mid| old.find { |q| within?(mid, q[:ring]) } }
        else
          # A hair left bare along the side: the surface beside it is carried on.
          pieces += rest_of(section, pieces) { |mid| pieces.min_by { |q| away(mid, q[:ring]) } }
        end
        raise ArgumentError, 'The other part has too many faces here. Fit to a simpler part.' if pieces.size > MAX_PIECES

        surface = merge_flat(conform(pieces, ends.flat_map { |i| faces[i][:loops] }))
        low = surface.flat_map { |p| p.map(&:last) }.min
        if low < foot + MIN_LEFT_MM
          raise ArgumentError, 'The other part reaches down past the far end of this one, so nothing would be left there. Shorten the part first.'
        end

        built = stitch(rebuild(faces, ends, surface))
        return nil unless built

        finest = built.map { |f| f[:near] ? fineness(f[:loops]) : Float::INFINITY }.min
        back = ->(p) { add(add(mul(u, p[0]), mul(v, p[1])), mul(dir, p[2])) }
        built.each do |f|
          f[:loops] = f[:loops].map { |l| l.map(&back) }
          # Which way is out: an old side looks where it did, the new end along the direction.
          f[:n] = f[:end] ? (f[:n] ? back[f[:n]] : dir) : faces[f[:from]][:n]
        end
        moves = moved(surface, ends.flat_map { |i| faces[i][:tris].filter_map { |t| plane(t) } })
        { faces: built, finest: finest, cut_mm: [-moves.min, 0.0].max, added_mm: [moves.max, 0.0].max, covered: [covered, 1.0].min }
      end

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      def add(a, b)
        [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
      end

      def mul(a, s)
        [a[0] * s, a[1] * s, a[2] * s]
      end

      def cross(a, b)
        [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
      end

      # Two unit vectors across dir; u x v = dir.
      def axes(dir)
        side = dir[2].abs < 0.9 ? [0.0, 0.0, 1.0] : [1.0, 0.0, 0.0]
        u = cross(side, dir)
        u = mul(u, 1.0 / Math.sqrt(dot(u, u)))
        [u, cross(dir, u)]
      end

      private

      # Below here a point is [a, b, t]: two coordinates across the direction and t along it.

      def turn(a, b, p)
        (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
      end

      def signed(ring)
        ring.each_with_index.sum { |a, i| b = ring[(i + 1) % ring.size]; a[0] * b[1] - b[0] * a[1] } / 2
      end

      def area(ring)
        signed(ring).abs
      end

      def ccw(ring)
        signed(ring).negative? ? ring.reverse : ring
      end

      # A triangle with t as a function of the two other coordinates, nil when it stands on edge.
      def plane(tri)
        ring = ccw(tri)
        a, b, c = ring
        d = turn(a, b, c)
        return nil if d.abs < 1e-6

        ka = ((b[2] - a[2]) * (c[1] - a[1]) - (c[2] - a[2]) * (b[1] - a[1])) / d
        kb = ((c[2] - a[2]) * (b[0] - a[0]) - (b[2] - a[2]) * (c[0] - a[0])) / d
        box = [ring.map(&:first).minmax, ring.map { |p| p[1] }.minmax]
        { ring: ring, eq: [ka, kb, a[2] - ka * a[0] - kb * a[1]], box: box }
      end

      def level(eq, p)
        eq[0] * p[0] + eq[1] * p[1] + eq[2]
      end

      # The faces nothing of the part itself lies beyond: the sill of a window opening is no end of its wall.
      def end_faces(faces, dir)
        up = faces.each_index.select { |i| dot(faces[i][:n], dir) > 0.1 }
        planes = faces.flat_map { |f| f[:tris].filter_map { |t| plane(t) } }
        up.select do |i|
          tri = faces[i][:tris].max_by { |t| area(t) }
          mid = (0..2).map { |k| tri.sum { |p| p[k] } / 3.0 }
          planes.none? { |q| within?(mid, q[:ring]) && level(q[:eq], mid) > mid[2] + 0.1 }
        end
      end

      def within?(p, ring)
        ring.each_with_index.all? { |a, i| turn(a, ring[(i + 1) % ring.size], p) >= -1e-9 }
      end

      # The part of a convex ring where f(point) >= 0, f linear.
      def keep(ring)
        side = ring.map { |p| yield p }
        out = []
        ring.each_with_index do |p, i|
          j = (i + 1) % ring.size
          q = ring[j]
          out << p if side[i] >= 0
          next unless (side[i] > 0 && side[j] < 0) || (side[i] < 0 && side[j] > 0)

          k = side[i] / (side[i] - side[j])
          out << [p[0] + (q[0] - p[0]) * k, p[1] + (q[1] - p[1]) * k]
        end
        out
      end

      def inside_of(ring, other)
        other.each_with_index do |a, i|
          b = other[(i + 1) % other.size]
          ring = keep(ring) { |p| turn(a, b, p) }
          return [] if ring.size < 3
        end
        ring
      end

      # ring minus the convex ring other, as convex rings.
      def outside_of(ring, other)
        out = []
        other.each_with_index do |a, i|
          b = other[(i + 1) % other.size]
          off = keep(ring) { |p| -turn(a, b, p) }
          out << off if off.size > 2 && area(off) > MIN_AREA_MM2
          ring = keep(ring) { |p| turn(a, b, p) }
          break if ring.size < 3 || area(ring) <= MIN_AREA_MM2
        end
        out
      end

      def apart?(a, b)
        (0..1).any? { |k| a[k][1] <= b[k][0] || b[k][1] <= a[k][0] }
      end

      def box_of(ring)
        [ring.map(&:first).minmax, ring.map { |p| p[1] }.minmax]
      end

      # What the end sees when it looks along the direction, as convex pieces with the plane each lies on.
      def first_hits(tri, ahead, from, gap)
        box = box_of(tri)
        seen = ahead.filter_map do |q|
          next if apart?(q[:box], box)

          ring = inside_of(tri.map { |p| p[0, 2] }, q[:ring])
          ring = keep(ring) { |p| level(q[:eq], p) - from } if ring.size > 2
          { ring: ring, eq: q[:eq], box: box_of(ring) } if ring.size > 2 && area(ring) > MIN_AREA_MM2
        end
        raise ArgumentError, 'The other part has too many faces here. Fit to a simpler part.' if seen.size > 1500

        seen.each_with_index.flat_map do |piece, i|
          rings = [piece[:ring]]
          seen.each_with_index do |other, j|
            next if i == j || apart?(piece[:box], other[:box])

            diff = piece[:eq].zip(other[:eq]).map { |a, b| a - b }
            same = other[:ring].all? { |p| level(diff, p).abs < 0.01 }
            next if same && j > i

            # Where the other piece comes first.
            front = same ? other[:ring] : keep(other[:ring]) { |p| level(diff, p) }
            next if front.size < 3 || area(front) <= MIN_AREA_MM2

            rings = rings.flat_map { |r| (o = inside_of(r, front)).size < 3 || area(o) <= MIN_AREA_MM2 ? [r] : outside_of(r, front) }
            break if rings.empty?
          end
          eq = [piece[:eq][0], piece[:eq][1], piece[:eq][2] - gap]
          rings.map { |r| { ring: r, eq: eq } }
        end
      end

      # Leaving the target before entering it means that the search began inside it.
      def inside_at_start?(section, behind, pieces, from, gap)
        section.any? do |tri|
          box = box_of(tri)
          behind.any? do |q|
            next false if apart?(q[:box], box)

            ring = inside_of(tri.map { |p| p[0, 2] }, q[:ring])
            ring = keep(ring) { |p| level(q[:eq], p) - from - 0.1 } if ring.size > 2
            rings = ring.size > 2 && area(ring) > 1 ? [ring] : []
            pieces.each do |p|
              break if rings.empty?

              diff = q[:eq].zip(p[:eq]).map { |a, b| a - b }
              front = keep(p[:ring]) { |x| level(diff, x) + 0.1 + gap }
              next if front.size < 3 || area(front) <= MIN_AREA_MM2

              rings = rings.flat_map { |r| (o = inside_of(r, front)).size < 3 || area(o) <= MIN_AREA_MM2 ? [r] : outside_of(r, front) }
            end
            rings.sum { |r| area(r) } > 1
          end
        end
      end

      # What the pieces leave bare of the old end; the block picks the piece whose plane it lies on.
      def rest_of(section, pieces)
        section.flat_map do |tri|
          rings = [tri.map { |p| p[0, 2] }]
          pieces.each { |p| rings = rings.flat_map { |r| (o = inside_of(r, p[:ring])).size < 3 || area(o) <= MIN_AREA_MM2 ? [r] : outside_of(r, p[:ring]) } }
          rings.map { |r| { ring: r, eq: yield((0..1).map { |k| r.sum { |p| p[k] } / r.size })[:eq] } }
        end
      end

      def away(p, ring)
        return 0.0 if within?(p, ring)

        ring.each_with_index.map { |a, i| off_segment(p, a, ring[(i + 1) % ring.size]) }.min
      end

      # SketchUp joins two faces only along edges with the same corners. Every corner of the new end that lies on an
      # edge of a neighbour becomes a corner there too, and corners in one place become one point.
      # Returns nil when an edge of the new end is still not shared by two faces.
      def stitch(built)
        points = []
        id = ->(p) { points.index { |q| gap3(p, q) < SNAP_MM / 2 } }
        built.each { |f| f[:loops].each { |l| l.each { |p| points << p unless id.call(p) } } if f[:end] }
        count = Hash.new(0)
        out = built.map do |f|
          next f if !f[:end] && f[:loops].none? { |l| l.any? { |p| id.call(p) } }

          loops = f[:loops].map do |l|
            ring = l.each_with_index.flat_map do |a, i|
              b = l[(i + 1) % l.size]
              [id.call(a) || a, *on_edge(a, b, points)]
            end
            ring = ring.each_with_index.reject { |p, i| p == ring[i - 1] }.map(&:first)
            ring.each_with_index do |x, i|
              y = ring[(i + 1) % ring.size]
              count[[x, y].sort] += 1 if x.is_a?(Integer) && y.is_a?(Integer)
            end
            ring.map { |x| x.is_a?(Integer) ? points[x] : x }
          end
          f.merge(loops: loops, near: true)
        end
        count.values.all?(&:even?) ? out : nil
      end

      # Numbers of the points that lie on the edge a-b between its ends, in order.
      def on_edge(a, b, points)
        long = gap3(a, b)
        return [] if long < SNAP_MM / 2

        points.each_index.filter_map do |k|
          p = points[k]
          s = (0..2).sum { |x| (p[x] - a[x]) * (b[x] - a[x]) } / long
          next if s < SNAP_MM / 2 || s > long - SNAP_MM / 2 || gap3(p, a) < SNAP_MM / 2 || gap3(p, b) < SNAP_MM / 2

          foot = (0..2).map { |x| a[x] + (b[x] - a[x]) * s / long }
          [s, k] if gap3(p, foot) < 0.02
        end.sort.map(&:last)
      end

      # Rings that share every point on their common edges, lifted onto their planes.
      # Points on the outline of the old end stay exactly on it, so that the side faces stay flat.
      def conform(pieces, outline)
        spots = {}
        outline.each { |l| l.each { |p| spots[[(p[0] / SNAP_MM).round, (p[1] / SNAP_MM).round]] ||= p[0, 2] } }
        sides = outline.flat_map { |l| l.each_with_index.map { |a, i| [a, l[(i + 1) % l.size]] } }
                       .select { |a, b| Math.hypot(b[0] - a[0], b[1] - a[1]) > SNAP_MM }
        onto = lambda do |p|
          a, b = sides.min_by { |x, y| off_segment(p, x, y) }
          next p[0, 2] if a.nil? || off_segment(p, a, b) > SNAP_MM

          k = ((p[0] - a[0]) * (b[0] - a[0]) + (p[1] - a[1]) * (b[1] - a[1])) / ((b[0] - a[0])**2 + (b[1] - a[1])**2)
          [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k]
        end
        snap = lambda do |p|
          key = [(p[0] / SNAP_MM).round, (p[1] / SNAP_MM).round]
          near = [0, -1, 1].product([0, -1, 1]).map { |i, j| spots[[key[0] + i, key[1] + j]] }.compact
          near.find { |q| Math.hypot(q[0] - p[0], q[1] - p[1]) < SNAP_MM } || (spots[key] = onto.call(p))
        end
        rings = pieces.filter_map do |p|
          ring = p[:ring].map(&snap)
          ring = ring.each_with_index.reject { |q, i| q.equal?(ring[i - 1]) }.map(&:first)
          { ring: ring, eq: p[:eq] } if ring.uniq.size > 2 && !thin?(ring)
        end
        points = rings.flat_map { |r| r[:ring] }.uniq
        rings.map do |r|
          full = r[:ring].each_with_index.flat_map { |a, i| [a] + between(a, r[:ring][(i + 1) % r[:ring].size], points) }
          { ring: full, eq: r[:eq] }
        end
      end

      # Neighbouring rings on one plane become one ring: the triangles a face was read in are no real edges, and
      # their diagonals would leave slivers. Returns the rings lifted onto their planes.
      def merge_flat(rings)
        lift = ->(ring, eq) { ring.map { |p| [p[0], p[1], level(eq, p)] } }
        owner = {}
        rings.each_with_index { |r, i| r[:ring].each_with_index { |a, k| owner[[a, r[:ring][(k + 1) % r[:ring].size]]] = i } }
        left = rings.each_index.to_a
        out = []
        until left.empty?
          group = [left.shift]
          eq = rings[group[0]][:eq]
          group.each do |i|
            ring = rings[i][:ring]
            ring.each_with_index do |a, k|
              j = owner[[ring[(k + 1) % ring.size], a]]
              next unless j && left.include?(j)
              next unless rings[j][:ring].all? { |p| (level(eq, p) - level(rings[j][:eq], p)).abs < 0.005 }

              left.delete(j)
              group << j
            end
          end
          one = group.size > 1 ? outline_of(group.map { |i| rings[i][:ring] }) : nil
          if one then out << lift.call(one, eq)
          else group.each { |i| out << lift.call(rings[i][:ring], rings[i][:eq]) }
          end
        end
        out
      end

      # The single outline around rings that share edges, nil when they leave a hole or meet in a point only.
      def outline_of(rings)
        edges = {}
        rings.each do |ring|
          ring.each_with_index do |a, k|
            b = ring[(k + 1) % ring.size]
            edges.key?([b, a]) ? edges.delete([b, a]) : edges[[a, b]] = true
          end
        end
        follow = {}
        edges.each_key do |a, b|
          return nil if follow.key?(a)

          follow[a] = b
        end
        first, = follow.first
        ring = [first]
        ring << follow[ring.last] while follow[ring.last] && follow[ring.last] != first && ring.size <= follow.size
        ring.size == follow.size ? ring : nil
      end

      # At least 1 when no face is too narrow and no edge too short for SketchUp.
      def fineness(loops)
        ring = loops[0]
        sides = ring.each_with_index.map { |a, i| gap3(a, ring[(i + 1) % ring.size]) }
        sum = [0.0, 0.0, 0.0]
        ring.each_with_index { |a, i| sum = add(sum, cross(a.zip(ring[0]).map { |x, y| x - y }, ring[(i + 1) % ring.size].zip(ring[0]).map { |x, y| x - y })) }
        [Math.sqrt(dot(sum, sum)) / sides.sum / FINE_WIDTH_MM, sides.min / FINE_EDGE_MM].min
      end

      # Distance from p to the segment a-b, seen along the direction.
      def off_segment(p, a, b)
        dx = b[0] - a[0]
        dy = b[1] - a[1]
        k = (((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / [dx * dx + dy * dy, 1e-12].max).clamp(0.0, 1.0)
        Math.hypot(a[0] + dx * k - p[0], a[1] + dy * k - p[1])
      end

      # A sliver whose other corners all lie on one of its edges: the neighbour along that edge takes them over
      # (see between), so it can go without leaving a hole. Any other sliver has to stay.
      def thin?(ring)
        ring.each_with_index.any? do |a, i|
          b = ring[(i + 1) % ring.size]
          between(a, b, ring).size == ring.size - 2
        end
      end

      # The points that lie on the segment a-b, in order.
      def between(a, b, points)
        dx = b[0] - a[0]
        dy = b[1] - a[1]
        long = Math.hypot(dx, dy)
        return [] if long < SNAP_MM

        lo = [a[0], b[0]].min - SNAP_MM
        hi = [a[0], b[0]].max + SNAP_MM
        points.filter_map do |p|
          next if p[0] < lo || p[0] > hi || p.equal?(a) || p.equal?(b)

          along = ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / long
          next if along < SNAP_MM || along > long - SNAP_MM
          next if ((p[0] - a[0]) * dy - (p[1] - a[1]) * dx).abs / long > SNAP_MM

          [along, p]
        end.sort_by(&:first).map(&:last)
      end

      # The old part with its end replaced: the new surface, the upright faces where that surface steps, and
      # every side face carried up or down to it.
      def rebuild(faces, ends, surface)
        out = surface.map { |ring| { loops: [ring], from: ends.max_by { |i| faces[i][:tris].sum { |t| area(t) } }, end: true } }
        edges = Hash.new { |h, k| h[k] = [] }
        surface.each { |ring| ring.each_with_index { |a, i| b = ring[(i + 1) % ring.size]; edges[[a[0, 2], b[0, 2]]] << [a[2], b[2]] } }
        edges.each do |(a, b), here|
          there = edges.key?([b, a]) ? edges[[b, a]] : nil
          next if there.nil? || (a <=> b).positive?

          at_a, at_b = here[0]
          other_b, other_a = there[0]
          riser(a, b, at_a, at_b, other_a, other_b).each { |ring, way| out << { loops: [ring], from: nil, end: true, n: way } }
        end

        rim = edges.reject { |(a, b), _| edges.key?([b, a]) }
        points = rim.keys.flatten(1).uniq
        old_edges = {}
        ends.each { |i| faces[i][:loops].each { |l| l.each_with_index { |p, k| old_edges[edge_key(p, l[(k + 1) % l.size])] = true } } }
        tops = {}
        old_edges.each_key { |k| k.each { |p| tops[p] = true } }
        faces.each_with_index do |f, i|
          next if ends.include?(i)

          touched = f[:loops].any? { |l| l.any? { |p| tops[point_key(p)] } }
          unless touched
            out << { loops: f[:loops], from: i, end: false }
            next
          end
          loops = f[:loops].map { |l| carry(l, old_edges, tops, rim, points) }
          loops = loops.map { |l| clean(l) }
          next if loops[0].size < 3

          check_side(loops)
          out << { loops: loops, from: i, end: false }
        end
        out
      end

      def point_key(p)
        p.map { |x| (x / 0.02).round }
      end

      def edge_key(p, q)
        [point_key(p), point_key(q)].sort
      end

      def riser(a, b, a1, b1, a2, b2)
        da = a1 - a2
        db = b1 - b2
        return [] if da.abs < SNAP_MM && db.abs < SNAP_MM

        # The first piece has its inside on the left of a-b. The face looks to the side where the part is lower.
        long = Math.hypot(b[0] - a[0], b[1] - a[1])
        way = ->(d) { k = (d.positive? ? 1 : -1) / long; [(b[1] - a[1]) * k, (a[0] - b[0]) * k, 0.0] }
        if da * db < 0 && da.abs > SNAP_MM && db.abs > SNAP_MM
          k = da / (da - db)
          m = [a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k, a1 + (b1 - a1) * k]
          return [[[[*a, a1], m, [*a, a2]], way[da]], [[[*b, b1], m, [*b, b2]], way[db]]]
        end
        [[clean([[*a, a1], [*b, b1], [*b, b2], [*a, a2]]), way[da + db]]].select { |ring, _| ring.size > 2 }
      end

      # One loop of a side face, with its edges along the old end replaced by the rim of the new one.
      def carry(loop, old_edges, tops, rim, points)
        n = loop.size
        loop.each_with_index.flat_map do |p, i|
          q = loop[(i + 1) % n]
          back = loop[i - 1]
          on = old_edges[edge_key(p, q)]
          if on
            path = rim_path(p, q, rim, points)
            # The last point comes again with the next edge when that one is on the end too.
            path
          elsif tops[point_key(p)] && !old_edges[edge_key(back, p)]
            raise ArgumentError, 'This end has chamfered or loose corners. Fit a part with one plain end.'
          elsif tops[point_key(p)]
            []
          else
            [p]
          end
        end
      end

      def rim_path(p, q, rim, points)
        a = points.min_by { |r| Math.hypot(r[0] - p[0], r[1] - p[1]) }
        b = points.min_by { |r| Math.hypot(r[0] - q[0], r[1] - q[1]) }
        # The step between two levels of the old end stands upright: both of its ends are the same spot.
        return [] if a.equal?(b)

        stops = [a] + between(a, b, points) + [b]
        stops.each_cons(2).flat_map do |s, e|
          if rim.key?([s, e])
            t0, t1 = rim[[s, e]][0]
          elsif rim.key?([e, s])
            t1, t0 = rim[[e, s]][0]
          else
            # Inside the end: the face between two old levels has no place in the new surface.
            next []
          end
          [[*s, t0], [*e, t1]]
        end
      end

      # Drops repeated points and spikes.
      def clean(ring)
        loop do
          before = ring.size
          ring = ring.each_with_index.reject { |p, i| ring.size > 1 && gap3(p, ring[i - 1]) < SNAP_MM }.map(&:first)
          n = ring.size
          return ring if n < 3

          spike = ring.each_index.find do |i|
            a = ring[i - 1]
            p = ring[i]
            b = ring[(i + 1) % n]
            x = (0..2).map { |k| a[k] - p[k] }
            y = (0..2).map { |k| b[k] - p[k] }
            c = cross(x, y)
            dot(x, y).positive? && Math.sqrt(dot(c, c)) / Math.sqrt([dot(x, x), dot(y, y)].max) < SNAP_MM
          end
          ring = ring.each_with_index.reject { |_, i| i == spike }.map(&:first) if spike
          return ring if ring.size == before
        end
      end

      def gap3(a, b)
        Math.sqrt((0..2).sum { |k| (a[k] - b[k])**2 })
      end

      # A side face must stay one plain outline around its openings.
      def check_side(loops)
        outer = loops[0]
        wide = (0..1).max_by { |k| outer.map { |p| p[k] }.minmax.reduce { |a, b| b - a } }
        flat = loops.map { |l| l.map { |p| [p[wide], p[2]] } }
        bad = crossing?(flat[0]) || flat.drop(1).any? { |hole| hole.any? { |p| !in_ring?(p, flat[0]) } }
        raise ArgumentError, 'The cut would run into an opening or the far end of this part. Move the opening or shorten the part first.' if bad
      end

      def crossing?(ring)
        n = ring.size
        sides = ring.each_with_index.map { |a, i| [a, ring[(i + 1) % n]] }
        sides.each_with_index.any? do |(a, b), i|
          (i + 2...n).any? do |j|
            next false if i.zero? && j == n - 1

            c, d = sides[j]
            turn(a, b, c) * turn(a, b, d) < -1e-6 && turn(c, d, a) * turn(c, d, b) < -1e-6
          end
        end
      end

      def in_ring?(p, ring)
        odd = false
        ring.each_with_index do |a, i|
          b = ring[(i + 1) % ring.size]
          next unless (a[1] > p[1]) != (b[1] > p[1])

          odd = !odd if p[0] < a[0] + (p[1] - a[1]) * (b[0] - a[0]) / (b[1] - a[1])
        end
        odd
      end

      # How far the end moved, at the corners of the new surface.
      def moved(surface, old)
        list = surface.flat_map do |ring|
          mid = (0..1).map { |k| ring.sum { |p| p[k] } / ring.size }
          was = old.find { |q| within?(mid, q[:ring]) }
          was ? ring.map { |p| p[2] - level(was[:eq], p) } : []
        end
        list.empty? ? [0.0] : list
      end
    end
  end

  # ---------------------------------------------------------------- fit_to_part
  FIT_NEAR_MM = 150.0 # both ends of a bar are fitted by default when each needs less than this

  def self.fit_to_part(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    fits = request.fetch('fits')
    raise ArgumentError, 'Provide 1–64 fits.' unless fits.is_a?(Array) && (1..64).cover?(fits.size)

    parts = document_parts(model)
    jobs = fits.map { |f| fit_job(parts, f) }
    # Every fit is tried on the numbers first, so nothing is asked or drawn when one cannot work.
    preview = jobs.map do |job|
      ends = fit_ends(job)
      "#{job[:label]}: #{ends.map { |e| fit_words(e[:result]) }.join(' and ')}, to #{job[:to_names].join(', ')}"
    end
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Fit #{jobs.size == 1 ? 'a part' : "#{jobs.size} parts"} to the parts they meet in #{model_name}?\n\n#{preview.first(20).join("\n")}#{"\n…" if preview.size > 20}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    entities = jobs.map { |j| j[:part][:entity] }.uniq
    own = entities.select { |e| run_made_all?([e]) }
    rows = []
    model.start_operation('Fit Parts', true)
    begin
      jobs.each do |job|
        entity = job[:part][:entity]
        # Copies of this part elsewhere keep their ends.
        entity.make_unique if entity.definition.count_instances > 1
        # Measured again: an earlier fit may have changed this part or the one it meets.
        ends = fit_ends(job)
        ends.each do |e|
          result = e[:first] ? e[:result] : fit_one(job, fit_faces(job[:part]), e[:dir])
          redraw_part(job[:part], result[:faces], e[:dir])
          raise "Could not rebuild '#{job[:label]}' as a closed solid. Nothing was changed." unless entity.manifold?
        end
        PlanCheck.change_box(model, entity, job[:part][:tr] * entity.transformation.inverse)
        rows << { 'part_id' => entity.persistent_id.to_s, 'name' => job[:label], 'to' => job[:to_names],
                  'ends' => ends.map { |e| { 'direction' => e[:dir].map { |v| v.round(4) + 0.0 }, 'cut_mm' => e[:result][:cut_mm].round(1), 'added_mm' => e[:result][:added_mm].round(1) } },
                  'quality' => quality_report(entity) }
        copies = job[:part][:chain][0..-2].map { |c| c.definition.count_instances }.max.to_i
        rows.last['also_changed_in_copies'] = copies - 1 if copies > 1
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    @run_parts.record(own) if own.any?
    { 'fitted' => rows, 'note' => 'Ids, names, tags and materials are kept. One Undo takes everything back. Run check_model again: bar_end_open and wall_top_open should be empty for these parts.' }
  end

  def self.fit_job(parts, spec)
    raise ArgumentError, 'Each fit needs part_id and to_ids.' unless spec.is_a?(Hash) && spec['to_ids'].is_a?(Array) && (1..16).cover?(spec['to_ids'].size)

    id = spec['part_id'].to_s
    part = parts.find { |p| p[:entity].persistent_id.to_s == id }
    unless part
      inside = parts.select { |p| p[:chain].any? { |e| e.persistent_id.to_s == id } }.first(8).map { |p| "#{p[:entity].persistent_id} #{part_path(p)}" }
      raise ArgumentError, "Part ID not found: #{id}." if inside.empty?

      raise ArgumentError, "#{id} is a group. Pick the part inside it: #{inside.join('; ')}."
    end
    label = part_path(part)
    raise ArgumentError, "'#{label}' has loose faces beside groups. Pick a part with nothing nested in it." if part[:nested]
    raise ArgumentError, "'#{label}' is not a closed solid." unless part[:entity].manifold?
    raise ArgumentError, "'#{label}' is locked." if part[:chain].any?(&:locked?)

    names = []
    targets = spec['to_ids'].flat_map do |to|
      hits = parts.select { |p| p[:chain].any? { |e| e.persistent_id.to_s == to.to_s } && p[:entity] != part[:entity] }
      raise ArgumentError, "Part ID not found: #{to}." if hits.empty?

      # A part of a component stands in every copy of it: take the one that shares most groups with the part.
      shared = hits.group_by { |p| p[:chain].zip(part[:chain]).take_while { |a, b| a.equal?(b) || a == b }.size }
      at = shared.max_by(&:first)[1]
      depth = at[0][:chain].index { |e| e.persistent_id.to_s == to.to_s }
      top = at[0][:chain][0..depth]
      names << top.map { |e| e.name.empty? ? e.definition.name : e.name }.last
      at.select { |p| p[:chain][0..depth] == top }
    end.uniq { |p| p[:chain].map(&:persistent_id) }
    gap = spec['gap_mm'] || 0
    raise ArgumentError, 'gap_mm must be between 0 and 100.' unless gap.is_a?(Numeric) && gap.between?(0, 100)

    direction = spec['direction']
    if direction
      ok = direction.is_a?(Array) && direction.size == 3 && direction.all? { |v| v.is_a?(Numeric) && v.finite? } && direction.any? { |v| v.abs > 1e-6 }
      raise ArgumentError, 'direction must be a vector [x, y, z] pointing out of the end to fit.' unless ok

      long = Math.sqrt(direction.sum { |v| v * v })
      direction = direction.map { |v| v / long }
    end
    { part: part, targets: targets, label: label, to_names: names, gap: gap.to_f, direction: direction }
  end

  # The ends to fit: [{ dir:, result:, first: }, ...].
  def self.fit_ends(job)
    faces = fit_faces(job[:part])
    axis = Joints.bar_axis({ faces: faces })
    given = job[:direction]
    if axis
      job[:bar] = true
      if given
        along = FitParts.dot(axis, given)
        raise ArgumentError, "'#{job[:label]}' is a bar and can only be fitted along its length, #{axis.map { |v| v.round(3) + 0.0 }}." if along.abs < 0.7

        dirs = [FitParts.mul(axis, along.positive? ? 1.0 : -1.0)]
      else
        dirs = [axis, FitParts.mul(axis, -1.0)]
      end
    else
      dirs = [given || [0.0, 0.0, 1.0]]
    end
    problem = nil
    tried = dirs.filter_map do |dir|
      { dir: dir, result: fit_one(job, faces, dir) }
    rescue ArgumentError => e
      problem ||= e.message
      nil
    end
    raise ArgumentError, "'#{job[:label]}': #{problem}" if tried.empty?

    move = ->(t) { [t[:result][:cut_mm], t[:result][:added_mm]].max }
    tried = [tried.min_by(&move)] if tried.size > 1 && tried.any? { |t| move.call(t) > FIT_NEAR_MM }
    tried[0][:first] = true
    tried
  end

  def self.fit_one(job, faces, dir)
    levels = faces.flat_map { |f| f[:loops].flatten(1).map { |p| FitParts.dot(p, dir) } }.minmax
    # The far end of a bar may stand inside the same part (a transom in its frame): look from further on.
    start = job[:bar] ? [(levels[1] - levels[0]) * 0.25, 200.0].min : FitParts::MIN_LEFT_MM
    FitParts.fit(faces, dir, job[:targets].flat_map { |t| fit_faces(t) }, gap: job[:gap], start: start, partial: !job[:bar])
  end

  def self.fit_words(result)
    words = []
    words << "cut #{result[:cut_mm].round(1)} mm" if result[:cut_mm] >= 0.05
    words << "lengthen #{result[:added_mm].round(1)} mm" if result[:added_mm] >= 0.05
    words.empty? ? 'already fits' : words.join(', ')
  end

  # The faces of a part in model axes, in mm, with outward normals.
  def self.fit_faces(part)
    inverse = part[:tr].inverse
    rows = [X_AXIS, Y_AXIS, Z_AXIS].map { |v| v.transform(inverse) }
    flip = part[:entity].manifold? && signed_volume(part[:entity].definition.entities).negative? ? -1.0 : 1.0
    place = ->(p) { p.transform(part[:tr]).to_a.map(&:to_mm) }
    part[:entity].definition.entities.grep(Sketchup::Face).map do |f|
      n = rows.map { |r| r.dot(f.normal) * flip }
      long = Math.sqrt(n.sum { |v| v * v })
      mesh = f.mesh(0)
      { n: n.map { |v| v / long },
        loops: [f.outer_loop, *(f.loops - [f.outer_loop])].map { |l| l.vertices.map { |v| place.call(v.position) } },
        tris: (1..mesh.count_polygons).map { |i| mesh.polygon_points_at(i).map(&place) } }
    end
  end

  def self.redraw_part(part, faces, dir)
    ents = part[:entity].definition.entities
    old = ents.grep(Sketchup::Face)
    look = old.map { |f| [f.material, f.back_material] }
    inside_out = signed_volume(ents).negative?
    # Rounded sides stay smooth, sharp corners stay sharp.
    soft = ents.grep(Sketchup::Edge).select { |e| e.soft? && e.faces.size == 2 }.map { |e| e.faces[0].normal.angle_between(e.faces[1].normal) }.max
    inverse = part[:tr].inverse
    place = ->(p) { Geom::Point3d.new(*p.map(&:mm)).transform(inverse) }
    ents.clear!
    drawn = faces.filter_map do |f|
      outer, *holes = f[:loops].map { |l| l.map(&place) }
      face = ents.add_face(outer)
      raise "Could not redraw '#{part[:entity].name}'." unless face

      holes.each do |ring|
        hole = ents.add_face(ring)
        raise "Could not redraw an opening in '#{part[:entity].name}'." unless hole && hole != face

        hole.erase!
      end
      [face, f]
    end
    rows = [X_AXIS, Y_AXIS, Z_AXIS].map { |v| v.transform(inverse) }
    drawn.each do |f, r|
      next unless f.valid?

      f.reverse! if rows.each_with_index.sum { |v, k| v.dot(f.normal) * r[:n][k] }.negative?
      next unless r[:from]

      front, back = look[r[:from]]
      front, back = back, front if inside_out
      f.material = front
      f.back_material = back
    end
    out = Geom::Vector3d.new(*dir).transform(inverse)
    finish_surface(ents, 25.degrees) { |edge| edge.faces.all? { |f| f.normal.dot(out) > 0.05 * out.length } }
    finish_surface(ents, soft) { |edge| edge.faces.none? { |f| f.normal.dot(out) > 0.05 * out.length } } if soft
    orient_outwards(part[:entity])
  end
end
