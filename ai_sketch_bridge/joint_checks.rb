# Joint checks for check_model: how parts meet each other, measured on their real faces.
# Pure Ruby on plain data (no SketchUp calls), so tests/test_joint_checks.rb runs without SketchUp.
#
# A solid is a Hash:
#   i:        index of the part in the caller's list
#   name:     names of the part and the groups above it (for matching)
#   tag:      nearest tag on the part or a group above it
#   material: material name or ''
#   lo, hi:   world box in mm, [x, y, z]
#   faces:    [{ n: [nx, ny, nz] (unit, outward), tris: [[a, b, c], ...] }] with points in world mm
#   approx:   true when the part had too many faces and its box stands in for it
#
# Joints.run returns { 'key' => [{ i:, distance_mm:, detail:, other: }], ... } and a :meta Hash.
module AISketchBridge
  module Joints
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TOL_MM GAP_MAX_MM HANG_MM RAIL_FLOOR_MAX_MM MIN_FACING_AREA_MM2 MAX_ROWS POST_MIN_HEIGHT_MM POST_MAX_WIDTH_MM CELL_MM END_TOUCH_MM END_OPEN_MM END_REACH_MM END_SHORT_MM BAR_MIN_MM BAR_MAX_WIDTH_MM BAR_SLENDER WALL_TAG_RE WALL_NAME_RE GLASS_RE PANEL_FIELD_RE MOLDING_RE MOVING_RE KEYS RAILING_TAG_RE RAILING_NAME_RE POST_NAME_RE HANDRAIL_NAME_RE FILL_RE SKIP_TAG_RE GREEN_TAG_RE SKIP_NAME_RE RISER_NAME_RE].each { |c| remove_const(c) if const_defined?(c, false) }
    TOL_MM = 5.0
    GAP_MAX_MM = 50.0
    HANG_MM = 300.0
    RAIL_FLOOR_MAX_MM = 1200.0
    MIN_FACING_AREA_MM2 = 2500.0
    MAX_ROWS = 500
    POST_MIN_HEIGHT_MM = 250.0
    POST_MAX_WIDTH_MM = 150.0
    CELL_MM = 1000.0
    END_TOUCH_MM = 1.5      # an end this close meets its neighbour
    END_OPEN_MM = 2.0       # part of an end further off than this stands open
    END_REACH_MM = 150.0    # further off it is another part, not a bad cut
    END_SHORT_MM = 30.0     # a whole end this close was meant to touch
    BAR_MIN_MM = 100.0
    BAR_MAX_WIDTH_MM = 500.0
    BAR_SLENDER = 3.0
    WALL_TAG_RE = /\AA-WALL/i
    WALL_NAME_RE = /wall|tường/i
    GLASS_RE = /glass|kính|kinh/i
    # The raised field of a panelled leaf stands clear of the rails all round.
    PANEL_FIELD_RE = /leaf.*field/i
    # Parts that run free on purpose: leaves, sashes, louvres, roller shutters.
    MOLDING_RE = /molding|moulding|casing|trim|cornice|phào|phao|nẹp|nep/i
    MOVING_RE = /leaf|sash|cánh|canh|louv|chớp|chop|slat|shutter|cuốn|curtain/i
    KEYS = %w[baluster_top_off_rail baluster_foot_off_floor parts_gap hanging_part fill_not_touching_container
              railing_without_floor bar_end_open wall_top_open].freeze

    RAILING_TAG_RE = /RAILING|BALUST|LAN.?CAN/i
    RAILING_NAME_RE = /railing|balustrade|baluster|handrail|lan can|tay vịn|tay vin|con tiện|con tien|spindle|newel/i
    POST_NAME_RE = /baluster|spindle|newel|con tiện|con tien|\bpost\b|trụ lan can|tru lan can/i
    HANDRAIL_NAME_RE = /handrail|hand rail|top rail|tay vịn|tay vin/i
    FILL_RE = /soil|đất|(?<![a-z])dat(?![a-z])|water|nước|(?<![a-z])nuoc(?![a-z])|m_earth|m_fill|m_sand|m_water/i
    RISER_NAME_RE = /_Riser_\d/i
    SKIP_TAG_RE = /\A(A-DOOR|A-WINDOW|A-GLAZ|A-CURTWALL)|DECOR|ENTOURAGE|PLANT(?!ER)|VEG|TREE|PEOPLE|\bCARS?\b|ANNO/i
    GREEN_TAG_RE = /DECOR|ENTOURAGE|PLANT(?!ER)|VEG|TREE|PEOPLE|\bCARS?\b|ANNO/i
    SKIP_NAME_RE = /tree|plant(?!er)|palm|monstera|shrub|bush|grass|(?<![a-zà-ỹ])cây|person|people|\bcar\b|entourage/i

    # ---------------------------------------------------------------- vector maths
    def self.sub(a, b)
      [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
    end
    def self.add(a, b)
      [a[0] + b[0], a[1] + b[1], a[2] + b[2]]
    end
    def self.mul(a, s)
      [a[0] * s, a[1] * s, a[2] * s]
    end
    def self.dot(a, b)
      a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
    end
    def self.cross(a, b)
      [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
    end
    def self.len(a)
      Math.sqrt(dot(a, a))
    end

    # Closest point on triangle abc to p (Ericson, Real-Time Collision Detection 5.1.5).
    def self.closest_on_tri(p, a, b, c)
      ab = sub(b, a); ac = sub(c, a); ap = sub(p, a)
      d1 = dot(ab, ap); d2 = dot(ac, ap)
      return a if d1 <= 0 && d2 <= 0

      bp = sub(p, b); d3 = dot(ab, bp); d4 = dot(ac, bp)
      return b if d3 >= 0 && d4 <= d3

      vc = d1 * d4 - d3 * d2
      return add(a, mul(ab, d1.to_f / (d1 - d3))) if vc <= 0 && d1 >= 0 && d3 <= 0

      cp = sub(p, c); d5 = dot(ab, cp); d6 = dot(ac, cp)
      return c if d6 >= 0 && d5 <= d6

      vb = d5 * d2 - d1 * d6
      return add(a, mul(ac, d2.to_f / (d2 - d6))) if vb <= 0 && d2 >= 0 && d6 <= 0

      va = d3 * d6 - d5 * d4
      return add(b, mul(sub(c, b), (d4 - d3).to_f / ((d4 - d3) + (d5 - d6)))) if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0

      denom = 1.0 / (va + vb + vc)
      add(a, add(mul(ab, vb * denom), mul(ac, vc * denom)))
    end

    def self.tri_box(t)
      [[t[0][0], t[1][0], t[2][0]].min, [t[0][1], t[1][1], t[2][1]].min, [t[0][2], t[1][2], t[2][2]].min,
       [t[0][0], t[1][0], t[2][0]].max, [t[0][1], t[1][1], t[2][1]].max, [t[0][2], t[1][2], t[2][2]].max]
    end

    def self.all_tris(solid)
      solid[:all_tris] ||= solid[:faces].flat_map { |f| f[:tris] }
    end

    def self.vertices(solid)
      solid[:vertices] ||= all_tris(solid).flatten(1).uniq
    end

    # Smallest distance from p to the surface of a solid; stops early once below `enough`.
    def self.point_distance(p, solid, enough = 0.0)
      best = Float::INFINITY
      boxes = (solid[:tri_boxes] ||= all_tris(solid).map { |x| tri_box(x) })
      all_tris(solid).each_with_index do |t, k|
        b = boxes[k]
        dx = [b[0] - p[0], p[0] - b[3], 0.0].max
        dy = [b[1] - p[1], p[1] - b[4], 0.0].max
        dz = [b[2] - p[2], p[2] - b[5], 0.0].max
        next if dx * dx + dy * dy + dz * dz >= best * best

        q = closest_on_tri(p, t[0], t[1], t[2])
        d = len(sub(p, q))
        if d < best
          best = d
          return best if best <= enough
        end
      end
      best
    end

    # z of every face of the solid crossed by the vertical line through (x, y), sorted.
    # The line is nudged off shared edges so that a crossing is not counted twice.
    def self.vertical_hits(solid, x, y)
      x += 0.0137; y += 0.0071
      zs = []
      all_tris(solid).each do |a, b, c|
        next if x < [a[0], b[0], c[0]].min || x > [a[0], b[0], c[0]].max
        next if y < [a[1], b[1], c[1]].min || y > [a[1], b[1], c[1]].max

        det = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        next if det.abs < 1e-9

        l1 = ((b[1] - c[1]) * (x - c[0]) + (c[0] - b[0]) * (y - c[1])) / det
        l2 = ((c[1] - a[1]) * (x - c[0]) + (a[0] - c[0]) * (y - c[1])) / det
        l3 = 1.0 - l1 - l2
        next if l1.negative? || l2.negative? || l3.negative?

        zs << l1 * a[2] + l2 * b[2] + l3 * c[2]
      end
      zs.sort
    end

    # Inside a closed solid: an odd number of faces above the point on the vertical line.
    def self.inside?(p, solid)
      return false unless box_contains?(solid, p, 0.0)

      vertical_hits(solid, p[0], p[1]).count { |z| z > p[2] }.odd?
    end

    def self.box_contains?(solid, p, margin)
      (0..2).all? { |k| p[k] >= solid[:lo][k] - margin && p[k] <= solid[:hi][k] + margin }
    end

    def self.box_distance(a, b)
      d = (0..2).map { |k| [a[:lo][k] - b[:hi][k], b[:lo][k] - a[:hi][k], 0.0].max }
      len(d)
    end

    # Gap between two solids, from the vertices of each to the faces of the other; 0 when one
    # pokes into the other. Stops early once below `enough`.
    def self.solid_distance(a, b, enough = 0.0)
      best = Float::INFINITY
      [[a, b], [b, a]].each do |from, to|
        vertices(from).each do |p|
          next if box_distance_point(to, p) >= best

          return 0.0 if inside?(p, to)

          d = point_distance(p, to, enough)
          best = d if d < best
          return best if best <= enough
        end
      end
      best
    end

    # Is there a point of one solid within reach of the other? Tries the nearest corners first and stops at the first hit.
    def self.within_reach?(a, b, reach)
      [[a, b], [b, a]].any? do |from, to|
        vertices(from).map { |p| [box_distance_point(to, p), p] }.select { |d, _| d <= reach }.sort_by(&:first)
                      .any? { |_, p| inside?(p, to) || point_distance(p, to, reach) <= reach }
      end
    end

    def self.box_distance_point(solid, p)
      len((0..2).map { |k| [solid[:lo][k] - p[k], p[k] - solid[:hi][k], 0.0].max })
    end

    # ---------------------------------------------------------------- roles
    def self.skipped?(s)
      s[:tag].to_s =~ SKIP_TAG_RE || s[:own_name].to_s =~ SKIP_NAME_RE
    end

    def self.railing?(s)
      s[:tag].to_s =~ RAILING_TAG_RE || s[:name].to_s =~ RAILING_NAME_RE
    end

    def self.size(s)
      (0..2).map { |k| s[:hi][k] - s[:lo][k] }
    end

    # Tall and thin, in a railing or named like a baluster.
    def self.post?(s)
      return false unless railing?(s) || s[:own_name].to_s =~ POST_NAME_RE
      return false if s[:own_name].to_s =~ HANDRAIL_NAME_RE

      dx, dy, dz = size(s)
      w = [dx, dy].max
      dz >= POST_MIN_HEIGHT_MM && w <= POST_MAX_WIDTH_MM && dz >= 3.0 * w
    end

    def self.handrail?(s)
      railing?(s) && !post?(s)
    end

    def self.fill?(s)
      "#{s[:own_name]} #{s[:tag]} #{s[:material]}" =~ FILL_RE ? true : false
    end

    # ---------------------------------------------------------------- spatial index
    class Grid
      def initialize(solids, cell)
        @cell = cell
        @cells = Hash.new { |h, k| h[k] = [] }
        @solids = solids
        solids.each_with_index { |s, idx| keys(s[:lo], s[:hi], 0.0).each { |k| @cells[k] << idx } }
      end

      def keys(lo, hi, margin)
        r = (0..2).map { |k| ((lo[k] - margin) / @cell).floor..((hi[k] + margin) / @cell).floor }
        r[0].to_a.product(r[1].to_a, r[2].to_a)
      end

      # Indices of solids whose boxes come within margin of solid s.
      def near(s, margin)
        out = {}
        keys(s[:lo], s[:hi], margin).each { |k| @cells.fetch(k, []).each { |j| out[j] = true } }
        out.keys.select { |j| !@solids[j].equal?(s) && Joints.box_distance(s, @solids[j]) <= margin }
      end
    end

    # ---------------------------------------------------------------- run
    def self.run(solids, seconds: 10.0, max_rows: MAX_ROWS)
      deadline = Time.now.to_f + seconds
      found = Hash.new { |h, k| h[k] = [] }
      meta = { 'stopped_early' => false, 'approx_parts' => solids.count { |s| s[:approx] } }
      every = solids.reject { |s| s[:own_name].to_s =~ SKIP_NAME_RE || s[:tag].to_s =~ GREEN_TAG_RE }
      solids = solids.reject { |s| skipped?(s) }
      grid = Grid.new(solids, CELL_MM)
      over = lambda do |rule|
        next false if Time.now.to_f < deadline

        meta['stopped_early'] = true
        meta['stopped_at'] ||= rule
        true
      end
      add = lambda { |key, row| found[key] << row if found[key].size < max_rows }

      posts, others = solids.partition { |s| post?(s) }
      rails = others.select { |s| handrail?(s) }
      supports = others.reject { |s| railing?(s) || fill?(s) }
      # Balusters also stand on the kerb of their own railing.
      feet = supports + others.select { |s| railing?(s) && kerb?(s) }

      posts.each do |s|
        break if over.call('balusters')

        check_post(s, rails, feet, grid, solids, add)
      end
      others.each do |s|
        break if over.call('railing_without_floor')
        next unless handrail?(s)

        check_railing_floor(s, supports, add)
      end
      solids.each do |s|
        break if over.call('fill')
        next unless fill?(s)

        check_fill(s, solids, grid, add)
      end
      check_hanging_all(solids, grid, add, over)
      # Railings are thin parts set near steps and edges on purpose; their joints have their own rules.
      gap_part = ->(s) { !(railing?(s) || post?(s) || fill?(s) || s[:approx]) }
      solids.each_with_index do |a, ia|
        break if over.call('parts_gap')
        next unless gap_part.call(a)

        grid.near(a, GAP_MAX_MM).each do |j|
          next if j <= ia || !gap_part.call(solids[j])

          check_gap(a, solids[j], add, solids, grid)
        end
      end
      # Bars of doors and windows count here too: a cut end is a cut end everywhere.
      all_grid = Grid.new(every, CELL_MM)
      every.each do |s|
        break if over.call('bar_end_open')
        next if s[:approx] || post?(s) || fill?(s) || s[:own_name].to_s =~ GLASS_RE || s[:own_name].to_s =~ PANEL_FIELD_RE

        near = nil
        ends_of(s).each do |tris, dir, key|
          near ||= all_grid.near(s, END_REACH_MM).map { |j| every[j] }
          check_end(s, tris, dir, key, near, add)
        end
      end
      found[:meta] = meta
      found
    end

    # ---------------------------------------------------------------- rule 5: ends of bars, tops of walls
    # A bar (mullion, rail, beam, truss member) that meets a curved or slanted face with a square cut
    # touches it at one corner and leaves a wedge open; the same happens to a level wall top under a
    # stair or a sloped roof. Rays from the cut end along the bar measure what is left open.
    # Returns [[triangles of the end, outward direction, key], ...].
    def self.ends_of(s)
      # The stone on a riser ends in the corner of a winder, where its square end leaves a wedge by design.
      return [] if s[:own_name].to_s =~ RISER_NAME_RE

      if (axis = bar_axis(s))
        return [axis, mul(axis, -1.0)].filter_map do |dir|
          tris = s[:faces].select { |f| dot(f[:n], dir) > 0.2 && !flank?(s, f, dir) }.flat_map { |f| f[:tris] }
          [tris, dir, 'bar_end_open'] unless tris.empty?
        end
      end
      return [] unless s[:tag].to_s =~ WALL_TAG_RE || s[:own_name].to_s =~ WALL_NAME_RE

      up = [0.0, 0.0, 1.0]
      s[:faces].select { |f| f[:n][2] > 0.3 }.map { |f| [f[:tris], up, 'wall_top_open'] }
    end

    # A bar that narrows to a cone or a point: the slanted sides of the taper are not its cut end.
    # They lie off the axis on the side they look to; a slanted cut lies across the axis.
    def self.flank?(s, face, dir)
      along = dot(face[:n], dir)
      return false if along > 0.5

      side = sub(face[:n], mul(dir, along))
      side = mul(side, 1.0 / len(side))
      low, high = vertices(s).map { |p| dot(p, side) }.minmax
      points = face[:tris].flatten(1)
      points.sum { |p| dot(p, side) } / points.size > (low + high) / 2 + (high - low) * 0.15
    end

    # Direction of a straight bar: the edge direction most of its surface runs along. nil when it is no bar.
    def self.bar_axis(s)
      edges = all_tris(s).flat_map { |a, b, c| [sub(b, a), sub(c, b), sub(a, c)] }
      longest = edges.map { |e| len(e) }.max.to_f
      return nil if longest < BAR_MIN_MM

      total = s[:faces].sum { |f| tri_area(f) }
      seen = []
      edges.sort_by { |e| -len(e) }.each do |e|
        break if len(e) < longest * 0.3 || seen.size >= 8

        d = mul(e, 1.0 / len(e))
        seen << d unless seen.any? { |k| dot(k, d).abs > 0.99999 }
      end
      best = seen.map { |d| [s[:faces].sum { |f| dot(f[:n], d).abs < 0.01 ? tri_area(f) : 0.0 }, d] }.max_by(&:first)
      return nil if best.nil? || best[0] < total * 0.8

      d = best[1]
      u = len(cross(d, [0, 0, 1])) > 0.1 ? cross(d, [0, 0, 1]) : cross(d, [1, 0, 0])
      u = mul(u, 1.0 / len(u))
      size = [d, u, cross(d, u)].map { |k| vertices(s).map { |p| dot(p, k) }.minmax.reduce { |a, b| b - a } }
      wide = size[1, 2].max
      return nil unless size[0] >= BAR_MIN_MM && size[0] >= BAR_SLENDER * wide && wide <= BAR_MAX_WIDTH_MM

      even_section?(s, d, u) ? d : nil
    end

    # A long triangular plate, such as a winder tread, is no bar: a bar is as wide near one end as near the other.
    def self.even_section?(s, dir, side)
      low, high = vertices(s).map { |p| dot(p, dir) }.minmax
      spans = [0.25, 0.75].map do |k|
        level = low + (high - low) * k
        cut = all_tris(s).flat_map do |a, b, c|
          [[a, b], [b, c], [c, a]].filter_map do |p, q|
            x = dot(p, dir) - level
            y = dot(q, dir) - level
            add(p, mul(sub(q, p), x / (x - y))) if x * y < 0
          end
        end
        [side, cross(dir, side)].map { |v| cut.empty? ? 0.0 : cut.map { |p| dot(p, v) }.minmax.reduce { |a, b| b - a } }
      end
      spans[0].zip(spans[1]).all? { |a, b| [a, b].min > [a, b].max * 0.6 }
    end

    # Points on a cut end: half a millimetre inside the corners, the middles of the edges and the middle of each triangle.
    def self.end_samples(tris)
      tris.first(60).flat_map do |a, b, c|
        mid = mul(add(add(a, b), c), 1.0 / 3.0)
        [a, b, c, mul(add(a, b), 0.5), mul(add(b, c), 0.5), mul(add(c, a), 0.5)].map do |p|
          to_mid = sub(mid, p)
          add(p, mul(to_mid, [0.5 / [len(to_mid), 1e-6].max, 1.0].min))
        end << mid
      end.uniq { |p| p.map { |v| v.round } }
    end

    def self.check_end(s, tris, dir, key, near, add)
      samples = end_samples(tris)
      open = samples.each_index.to_a
      hits = {}.compare_by_identity
      # Nearest first: most ends sit fully on the part they meet, and then nothing else matters.
      near.reject { |o| o[:approx] || !ahead?(tris, dir, o) }.sort_by { |o| box_distance_point(o, samples[0]) }.each do |o|
        faces = o[:faces].select { |f| dot(f[:n], dir) < -1e-6 && box_ahead?(tris, dir, *face_box(f)) }
        cast = caster(dir, faces)
        list = hits[o] = samples.map { |p| (d = cast.call(p)) && d <= END_TOUCH_MM ? d : (inside?(p, o) ? 0.0 : d) }
        open.reject! { |k| list[k] && list[k] <= END_TOUCH_MM }
        return if open.empty?
      end
      first = hits.values.flatten.compact.min
      rows = hits.filter_map do |o, list|
        seen = list.compact
        next if seen.empty?

        # Points already covered by another part (a mullion beside a frame) are closed.
        next if beside_molding?(s, o)

        left = list.each_with_index.filter_map { |d, k| d if d && hits.none? { |q, other| !q.equal?(o) && other[k] && other[k] <= [END_TOUCH_MM, d - 1e-6].max } }
        next if left.empty?

        low, high = seen.min, left.max
        if low <= END_TOUCH_MM
          # A single ray may slip through the hairline between two parts that touch: one point is no opening.
          next if left.count { |d| d > END_OPEN_MM } < [2, samples.size * 0.05].max
          next unless high > END_OPEN_MM && high <= (key == 'wall_top_open' ? HANG_MM * 5 : END_REACH_MM)

          [high, o, format('touches the next part in one place but stands open up to %.0f mm: cut it along that face', high)]
        elsif key == 'bar_end_open' && low == first && low > TOL_MM && low <= END_SHORT_MM && left.size * 2 > samples.size &&
              !free_running?(s, o)
          [low, o, format('stops %.0f mm short of the next part', low)]
        end
      end
      worst = rows.max_by(&:first)
      add.call(key, { i: s[:i], other: worst[1][:i], distance_mm: worst[0].round(1), detail: worst[2] }) if worst
    end

    # Leaves clear the floor and the frame, shutters clear their guides: such a gap is meant to be there.
    def self.free_running?(s, o)
      return true if [s, o].any? { |x| x[:name].to_s =~ MOVING_RE }
      return true if beside_molding?(s, o)

      [s, o].count { |x| x[:tag].to_s =~ SKIP_TAG_RE } == 1
    end

    # The end of a sill or bar beside a moulded casing: the profile falls away from it by design.
    def self.beside_molding?(s, o)
      o[:own_name].to_s =~ MOLDING_RE && s[:own_name].to_s !~ MOLDING_RE ? true : false
    end

    def self.face_box(f)
      f[:box] ||= (0..2).map { |k| f[:tris].flat_map { |t| t.map { |p| p[k] } }.minmax }.transpose
    end

    # Is any of the solid's box in front of the end, sideways within the end's own box?
    def self.ahead?(tris, dir, o)
      box_ahead?(tris, dir, o[:lo], o[:hi])
    end

    def self.box_ahead?(tris, dir, low, high)
      pts = tris.flatten(1)
      reach = HANG_MM * 5
      (0..2).all? do |k|
        lo, hi = pts.map { |p| p[k] }.minmax
        lo += [dir[k] * reach, 0].min
        hi += [dir[k] * reach, 0].max
        low[k] <= hi + 1 && high[k] >= lo - 1
      end
    end

    # Answers for a point p how far it is along unit vector dir to the first of these faces that looks back at p,
    # nil when missed. The triangles are laid out flat once, across the direction, so that many points are cheap.
    def self.caster(dir, faces)
      u = dir[2].abs < 0.9 ? cross([0.0, 0.0, 1.0], dir) : cross([1.0, 0.0, 0.0], dir)
      u = mul(u, 1.0 / len(u))
      v = cross(dir, u)
      flat = faces.select { |f| dot(f[:n], dir) < -1e-6 }.flat_map { |f| f[:tris].map { |t| [t, -dot(f[:n], dir)] } }.filter_map do |t, slant|
        a, b, c = t.map { |p| [dot(p, u), dot(p, v), dot(p, dir)] }
        d = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
        next if d.abs < 1e-9

        x0, x1 = [a[0], b[0], c[0]].minmax
        y0, y1 = [a[1], b[1], c[1]].minmax
        [x0 - 1e-6, x1 + 1e-6, y0 - 1e-6, y1 + 1e-6, a, b, c, d, slant]
      end
      lambda do |p|
        x = dot(p, u)
        y = dot(p, v)
        z = dot(p, dir)
        best = nil
        flat.each do |x0, x1, y0, y1, a, b, c, d, slant|
          next if x < x0 || x > x1 || y < y0 || y > y1

          k = ((x - a[0]) * (c[1] - a[1]) - (y - a[1]) * (c[0] - a[0])) / d
          m = ((b[0] - a[0]) * (y - a[1]) - (b[1] - a[1]) * (x - a[0])) / d
          next if k < -1e-6 || m < -1e-6 || k + m > 1 + 1e-6

          t = a[2] + (b[2] - a[2]) * k + (c[2] - a[2]) * m - z
          # Along the bar a slanting face looks further off than it is: a gap is as wide as the way straight across it.
          t = 0.0 if t <= TOL_MM && t * slant <= END_OPEN_MM && t >= -1.0
          best = [t, 0.0].max if t >= -1.0 && (best.nil? || t < best)
        end
        best
      end
    end

    # ---------------------------------------------------------------- rule 1: balusters
    # The top of a baluster must touch a handrail and its foot must stand on a tread or slab,
    # measured from the end points on its own axis to the real faces around it.
    def self.post_ends(s)
      cx = (s[:lo][0] + s[:hi][0]) / 2.0
      cy = (s[:lo][1] + s[:hi][1]) / 2.0
      zs = vertical_hits(s, cx, cy)
      top = zs.empty? ? s[:hi][2] : zs.max
      foot = zs.empty? ? s[:lo][2] : zs.min
      [[cx, cy, top], [cx, cy, foot]]
    end

    def self.kerb?(s)
      x, y, z = (0..2).map { |k| s[:hi][k] - s[:lo][k] }
      [x, y].min >= 60 && [x, y].max >= 300 && z <= 400
    end

    def self.nearest(p, candidates)
      best = nil
      candidates.each do |c|
        next if best && box_distance_point(c, p) >= best[1]
        return [c, 0.0] if inside?(p, c)

        d = point_distance(p, c, TOL_MM)
        best = [c, d] if best.nil? || d < best[1]
      end
      best
    end

    def self.check_post(s, rails, supports, grid, solids, add)
      top, foot = post_ends(s)
      near_ids = grid.near(s, HANG_MM).map { |j| solids[j] }
      near_rails = near_ids & rails
      hit = nearest(top, near_rails)
      if hit.nil?
        add.call('baluster_top_off_rail', { i: s[:i], distance_mm: nil, detail: 'no handrail within 300 mm of its top' })
      elsif hit[1] > TOL_MM
        add.call('baluster_top_off_rail', { i: s[:i], distance_mm: hit[1].round(1), other: hit[0][:i],
                                            detail: format('top stops %.0f mm from the handrail', hit[1]) })
      end
      near_supports = near_ids & supports
      hit = nearest(foot, near_supports)
      if hit.nil?
        add.call('baluster_foot_off_floor', { i: s[:i], distance_mm: nil, detail: 'no tread or slab within 300 mm of its foot' })
      elsif hit[1] > TOL_MM
        add.call('baluster_foot_off_floor', { i: s[:i], distance_mm: hit[1].round(1), other: hit[0][:i],
                                              detail: format('foot stands %.0f mm off the nearest tread or slab', hit[1]) })
      end
    end

    # ---------------------------------------------------------------- rule 4: railing with no floor
    # Under the lowest points of a railing there must be a floor, tread or slab within 1200 mm.
    def self.check_railing_floor(s, supports, add)
      samples = low_points(s, 12)
      return if samples.empty?

      drops = samples.map do |x, y, z|
        best = nil
        supports.each do |o|
          next if x < o[:lo][0] || x > o[:hi][0] || y < o[:lo][1] || y > o[:hi][1] || o[:lo][2] > z + TOL_MM

          vertical_hits(o, x, y).each do |hz|
            next if hz > z + TOL_MM

            d = [z - hz, 0.0].max
            best = d if best.nil? || d < best
          end
        end
        best
      end
      missing = drops.count { |d| d.nil? || d > RAIL_FLOOR_MAX_MM }
      return unless missing * 2 > samples.size

      known = drops.compact
      detail = known.empty? ? 'nothing under it' : format('the floor under it is %.0f mm down', known.max)
      add.call('railing_without_floor', { i: s[:i], distance_mm: known.empty? ? nil : known.max.round(1),
                                          detail: "#{detail} at #{missing} of #{samples.size} points along it" })
    end

    # Lowest vertex in each of up to n slices along the longer horizontal side of the part.
    def self.low_points(s, n)
      dx, dy, = size(s)
      axis = dx >= dy ? 0 : 1
      span = [s[:hi][axis] - s[:lo][axis], 1e-6].max
      buckets = {}
      vertices(s).each do |p|
        k = [((p[axis] - s[:lo][axis]) / span * n).floor, n - 1].min
        buckets[k] = p if buckets[k].nil? || p[2] < buckets[k][2]
      end
      buckets.values
    end

    # ---------------------------------------------------------------- rule 3: soil and filling
    # Each side of a soil, sand or water fill must touch its container (or the next fill).
    def self.check_fill(s, solids, grid, add)
      near = grid.near(s, HANG_MM).map { |j| solids[j] }.reject { |o| skipped?(o) }
      sides = Hash.new { |h, k| h[k] = [] }
      s[:faces].each do |f|
        n = f[:n]
        next if n[2].abs > 0.3

        dir = side_name(n)
        f[:tris].each do |a, b, c|
          area = len(cross(sub(b, a), sub(c, a))) / 2.0
          next if area < 1.0

          centre = mul(add(add(a, b), c), 1.0 / 3.0)
          probe = add(centre, mul(n, 0.5))
          d = near.map { |o| inside?(probe, o) ? 0.0 : point_distance(centre, o, TOL_MM) }.min || Float::INFINITY
          sides[dir] << [d, area]
        end
      end
      open = sides.filter_map do |dir, rows|
        total = rows.sum { |_, a| a }
        loose = rows.select { |d, _| d > TOL_MM }
        next if loose.sum { |_, a| a } <= 0.2 * total

        worst = loose.map(&:first).max
        [dir, worst]
      end
      return if open.empty?

      text = open.map { |dir, d| d.finite? && d <= HANG_MM ? format('%s side %.0f mm', dir, d) : "#{dir} side nothing" }.join(', ')
      worst = open.map(&:last).select(&:finite?).max
      add.call('fill_not_touching_container', { i: s[:i], distance_mm: worst && worst <= HANG_MM ? worst.round(1) : nil,
                                                detail: "does not touch its container: #{text}" })
    end

    def self.side_name(n)
      n[0].abs >= n[1].abs ? (n[0].positive? ? '+x' : '-x') : (n[1].positive? ? '+y' : '-y')
    end

    # ---------------------------------------------------------------- rule 2b: hanging parts
    # Nothing under or beside the part within 300 mm (parts wholly above it do not count).
    # A part hangs when no chain of supports leads from it down to the lowest level: each link is a
    # part under or beside it within 300 mm. Parts touching only each other in mid-air (two boxes
    # stacked over nothing) hang together, so one support between them is not enough.
    def self.check_hanging_all(solids, grid, add, over)
      ground = solids.map { |s| s[:lo][2] }.min
      return if ground.nil?

      supported = {}
      solids.each { |s| supported[s[:i]] = true if post?(s) || s[:lo][2] <= ground + TOL_MM }
      supporters = {}
      solids.each do |s|
        return if over.call('hanging_part')
        next if supported[s[:i]]

        supporters[s[:i]] = grid.near(s, HANG_MM).map { |j| solids[j] }
                                .reject { |o| o[:lo][2] >= s[:hi][2] - TOL_MM }
                                .select { |o| within_reach?(s, o, HANG_MM) }
                                .map { |o| o[:i] }
      end
      loop do
        grown = false
        supporters.each do |i, list|
          next if supported[i] || list.none? { |j| supported[j] }

          supported[i] = true
          grown = true
        end
        break unless grown
      end
      solids.each do |s|
        next if supported[s[:i]]

        detail = supporters[s[:i]].to_a.empty? ? 'nothing under or beside it within 300 mm' : 'only touches other parts that hang too'
        add.call('hanging_part', { i: s[:i], distance_mm: nil, detail: detail })
      end
    end

    # Two faces facing each other 5–50 mm apart, unless a third part fills the space between them
    # (a tread between a stair body and a baluster standing on it).
    def self.check_gap(a, b, add, solids = [], grid = nil)
      fillers = nil
      best = facing_faces(a, b, GAP_MAX_MM) do |fa, fb, na, d|
        fillers ||= grid ? (grid.near(a, GAP_MAX_MM) & grid.near(b, GAP_MAX_MM)).map { |j| solids[j] } : []
        !gap_filled?(fa, fb, na, d, fillers)
      end
      return unless best

      add.call('parts_gap', { i: a[:i], other: b[:i], distance_mm: best[0].round(1),
                              detail: format('%.0f mm gap to the next part over %.2f m² of facing faces', best[0], best[1] / 1e6) })
    end

    # [distance, area] of the largest pair of parallel faces of a and b that look at each other over at most
    # max mm; the block may refuse a pair. Faces that are too small or too far to count are dropped first.
    def self.facing_faces(a, b, max)
      best = nil
      theirs = large_faces_near(b, a, max)
      return nil if theirs.empty?

      large_faces_near(a, b, max).each do |fa|
        na = fa[:n]
        pa = fa[:tris][0][0]
        theirs.each do |fb|
          nb = fb[:n]
          next unless dot(na, nb) < -0.996

          pb = fb[:tris][0][0]
          d = dot(na, sub(pb, pa))
          next unless d > TOL_MM && d <= max

          area = facing_area(fa, fb, na)
          next if area < MIN_FACING_AREA_MM2
          next if block_given? && !yield(fa, fb, na, d)

          best = [d, area] if best.nil? || area > best[1]
        end
      end
      best
    end

    def self.large_faces_near(s, other, max)
      (s[:large_faces] ||= s[:faces].select { |f| tri_area(f) >= MIN_FACING_AREA_MM2 }).select do |f|
        lo, hi = face_box(f)
        (0..2).all? { |k| lo[k] <= other[:hi][k] + max && hi[k] >= other[:lo][k] - max }
      end
    end

    # True when a third part fills most of the space between the two faces (a chord between two gusset plates,
    # a tread between a stair body and a post), so that they do not look at an empty gap.
    def self.gap_filled?(fa, fb, na, d, fillers)
      return false if fillers.empty?

      small, toward = tri_area(fa) <= tri_area(fb) ? [fa, na] : [fb, na.map { |c| -c }]
      total = filled = 0.0
      small[:tris].each do |a, b, c|
        area = len(cross(sub(b, a), sub(c, a))) / 2.0
        # The middle of each quarter of the triangle.
        ab, bc, ca = [[a, b], [b, c], [c, a]].map { |p, q| mul(add(p, q), 0.5) }
        [[a, ab, ca], [ab, b, bc], [ca, bc, c], [ab, bc, ca]].each do |x, y, z|
          mid = add(mul(add(add(x, y), z), 1.0 / 3.0), mul(toward, d / 2.0))
          total += area / 4
          filled += area / 4 if fillers.any? { |o| box_contains?(o, mid, 0.0) && (o[:approx] || inside?(mid, o)) }
        end
      end
      filled * 2 > total
    end

    def self.tri_area(face)
      face[:tris].sum { |a, b, c| len(cross(sub(b, a), sub(c, a))) / 2.0 }
    end

    # Area where two parallel faces overlap when seen along normal n.
    def self.facing_area(fa, fb, n)
      u = len(cross(n, [0, 0, 1])) > 0.1 ? cross(n, [0, 0, 1]) : cross(n, [1, 0, 0])
      u = mul(u, 1.0 / len(u))
      v = cross(n, u)
      flat = ->(t) { t.map { |p| [dot(p, u), dot(p, v)] } }
      ta = fa[:tris].map(&flat)
      tb = fb[:tris].map(&flat)
      total = 0.0
      ta.each do |x|
        xb = poly_box(x)
        tb.each do |y|
          yb = poly_box(y)
          next if xb[0] > yb[2] || yb[0] > xb[2] || xb[1] > yb[3] || yb[1] > xb[3]

          total += poly_area(clip(x, y))
        end
      end
      total
    end

    def self.poly_box(p)
      [p.map(&:first).min, p.map(&:last).min, p.map(&:first).max, p.map(&:last).max]
    end

    def self.poly_area(p)
      return 0.0 if p.size < 3

      s = 0.0
      p.each_with_index { |a, k| b = p[(k + 1) % p.size]; s += a[0] * b[1] - b[0] * a[1] }
      (s / 2.0).abs
    end

    # Sutherland–Hodgman: subject polygon clipped by a triangle (made counter-clockwise first).
    def self.clip(subject, tri)
      c = tri.dup
      s = 0.0
      c.each_with_index { |a, k| b = c[(k + 1) % 3]; s += a[0] * b[1] - b[0] * a[1] }
      c.reverse! if s.negative?
      out = subject
      c.each_with_index do |e1, k|
        e2 = c[(k + 1) % 3]
        input = out
        out = []
        break if input.empty?

        inside = ->(p) { (e2[0] - e1[0]) * (p[1] - e1[1]) - (e2[1] - e1[1]) * (p[0] - e1[0]) >= 0 }
        input.each_with_index do |p, m|
          q = input[(m + 1) % input.size]
          if inside.call(q)
            out << cut(p, q, e1, e2) unless inside.call(p)
            out << q
          elsif inside.call(p)
            out << cut(p, q, e1, e2)
          end
        end
      end
      out
    end

    def self.cut(p, q, e1, e2)
      a1 = e2[1] - e1[1]; b1 = e1[0] - e2[0]; c1 = a1 * e1[0] + b1 * e1[1]
      a2 = q[1] - p[1]; b2 = p[0] - q[0]; c2 = a2 * p[0] + b2 * p[1]
      det = a1 * b2 - a2 * b1
      return p if det.abs < 1e-12

      [(b2 * c1 - b1 * c2) / det, (a1 * c2 - a2 * c1) / det]
    end
  end
end
