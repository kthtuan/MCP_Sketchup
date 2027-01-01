module AISketchBridge
  # Doors and windows of a straight wall as numbers, in wall coordinates: u along the wall from its
  # start, v up from its bottom edge, mm. The wall is read from its own outline, so it works on any
  # wall whatever tool drew it. Plain Ruby, no SketchUp calls: tests/test_wall_openings.rb.
  module WallOpenings
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TOL MIN_SIZE MIN_WALL_HEIGHT MAX_CHANGES CHANGE_KEYS SHAPES MIN_RISE ARC_FIT SAME_POINT USUAL_SILL MIN_SEATED].each { |c| remove_const(c) if const_defined?(c, false) }
    TOL = 0.5
    MIN_SIZE = 50.0
    MIN_WALL_HEIGHT = 300.0
    MAX_CHANGES = 24
    CHANGE_KEYS = %w[id remove from_mm to_mm sill_mm head_mm arch_rise_mm round].freeze
    SHAPES = %w[arched half_round low_arch rectangular round].freeze
    MIN_RISE = 20.0
    USUAL_SILL = 900.0
    MIN_SEATED = 400.0 # lowest straight part worth keeping when an opening gets a sill
    # A corner of an arc lies on the circle within ARC_FIT; two outlines are the same within SAME_POINT.
    ARC_FIT = 1.5
    SAME_POINT = 0.3

    class << self
      # outer and inner rings as [u, v] points. Returns the outline without its doors, and the openings.
      def read(outer, inners)
        ring = counter_clockwise(drop_straight(outer))
        base = ring.map(&:last).min
        on_base = ->(p) { (p[1] - base).abs <= TOL }
        n = ring.size
        # Start at the bottom edge nearest the start of the wall, so no door wraps past the end of the ring.
        first = (0...n).select { |i| on_base.call(ring[i]) && on_base.call(ring[(i + 1) % n]) }.min_by { |i| ring[i][0] }
        return { contour: ring, openings: number(inners.map { |r| opening(r, 'window', base) }), base: base } unless first

        ring = ring.rotate(first)
        contour = []
        doors = []
        i = 0
        while i < n
          contour << ring[i]
          stop = on_base.call(ring[i]) ? ((i + 1)...n).find { |j| on_base.call(ring[j]) } : nil
          # A chain that leaves the bottom edge and comes back further along is a door.
          if stop && stop > i + 1 && ring[stop][0] > ring[i][0] + TOL
            doors << opening(ring[i..stop], 'door', base)
            i = stop
          else
            i += 1
          end
        end
        { contour: drop_straight(contour), openings: number(doors + inners.map { |r| opening(r, 'window', base) }), base: base }
      end

      # Applies the changes and returns the new openings; the state read before stays as it was.
      def change(state, changes)
        raise ArgumentError, "Provide 1-#{MAX_CHANGES} changes." unless changes.is_a?(Array) && (1..MAX_CHANGES).cover?(changes.size)

        list = state[:openings].map(&:dup)
        seen = {}
        changes.each_with_index do |c, i|
          raise ArgumentError, "Change #{i + 1} must be an object." unless c.is_a?(Hash)

          extra = c.keys - CHANGE_KEYS
          raise ArgumentError, "Unknown key in change #{i + 1}: #{extra.first}" unless extra.empty?

          if c['id']
            raise ArgumentError, "Opening #{c['id']} is changed twice." if seen[c['id']]

            at = list.index { |o| o[:id] == c['id'] }
            raise ArgumentError, "Opening #{c['id']} not found. This wall has: #{state[:openings].map { |o| o[:id] }.join(', ')}." unless at

            seen[c['id']] = true
            c['remove'] == true ? list.delete_at(at) : list[at] = resized(list[at], c, state[:base])
          else
            raise ArgumentError, 'remove needs the id of an opening.' if c.key?('remove')

            list << rectangle(c, { sill: 0.0 }, "New opening #{i + 1}", state[:base])
          end
        end
        number(apart(list))
      end

      # The same list, or a refusal when two doors overlap. Windows are checked with the outline.
      def apart(list)
        doors = list.select { |o| o[:kind] == 'door' }.sort_by { |o| o[:from] }
        doors.each_cons(2) { |a, b| raise ArgumentError, "#{label(a)} and #{label(b)} overlap." if b[:from] <= a[:to] + 1 }
        list
      end

      # A rectangular opening that is not in the wall yet, from its left jamb.
      def fresh(from, width, height, sill, base)
        raise ArgumentError, 'A new opening needs from_mm, width_mm and height_mm in mm.' unless [from, width, height].all? { |v| v.is_a?(Numeric) && v.finite? }

        rectangle({ 'from_mm' => from, 'to_mm' => from + width, 'sill_mm' => sill || 0, 'head_mm' => (sill || 0) + height }, {}, 'New opening', base)
      end

      # An opening with another size (width about its middle, height from its sill) and then another shape.
      def adjusted(opening, width, height, sill, shape, base)
        [width, height, sill].each { |v| raise ArgumentError, 'width_mm, height_mm and sill_mm must be numbers in mm.' unless v.nil? || (v.is_a?(Numeric) && v.finite?) }
        opening = reshape(opening, 'rectangular', base) if opening[:shape].nil? && shape
        opening = sized(opening, width, height, sill, base)
        opening = reshape(opening, shape, base) if shape
        # Made round about its middle, unless its lowest point was given.
        opening[:shape] == 'round' ? sized(opening, nil, nil, sill, base) : opening
      end

      # The opening for a unit that belongs on a sill or on the floor: a door opening gets a wall under
      # it, a window opening goes down to the floor. The head stays where it is, unless height is given.
      def seated(opening, stand, height, base)
        sill = { 'sill' => (USUAL_SILL if opening[:kind] == 'door'), 'floor' => (0.0 if opening[:kind] == 'window') }[stand]
        return opening unless sill

        straight = reshape(opening, 'not_round', base)
        high = height || straight[:head] - sill
        return opening if high < straight[:rise].to_f + MIN_SEATED

        sized(straight, nil, high, sill, base)
      end

      # The same opening with another head: half_round, low_arch, rectangular, or round about its middle.
      # arched keeps an arch that is there and makes any other head a half round; not_round (used by the
      # window for types without a round form) only turns a circle into a rectangle.
      def reshape(opening, shape, base)
        return opening if (shape == 'arched' && opening[:shape] == 'arch') || (shape == 'not_round' && opening[:shape] && opening[:shape] != 'round')

        wide = opening[:to] - opening[:from]
        change = case shape
                 when 'arched' then { 'arch_rise_mm' => wide / 2 }
                 when 'half_round' then { 'arch_rise_mm' => wide / 2 }
                 when 'low_arch' then { 'arch_rise_mm' => [wide / 6, MIN_RISE].max.round }
                 when 'rectangular', 'not_round' then { 'arch_rise_mm' => 0 }
                 when 'round' then { 'round' => true }
                 else raise ArgumentError, "opening_shape must be #{SHAPES.join(', ')}."
                 end
        made = resized(opening, change, base)
        # Nothing to change: the wall is left alone.
        return opening if made[:shape] == opening[:shape] && (made[:rise].to_f - opening[:rise].to_f).abs <= TOL

        made.merge(id: opening[:id])
      end

      # The arc of an opening as finely divided as the units that are put into it. Nil when it is already.
      def refined(opening, base)
        return nil unless %w[arch round].include?(opening[:shape])

        fresh = shaped(opening[:from], opening[:to], opening[:sill], opening[:head], opening[:shape], opening[:rise], base)
        near = ->(p) { fresh[:ring].any? { |q| Math.hypot(p[0] - q[0], p[1] - q[1]) <= SAME_POINT } }
        same = (opening[:ring].size - fresh[:ring].size).abs <= 2 && opening[:ring].all?(&near)
        same ? nil : fresh.merge(id: opening[:id])
      end

      # The outline with its doors cut in, and the window rings, ready to draw. bent: arcs as one
      # segment with a bulge, for a builder that divides and smooths them itself.
      def rings(state, openings, bent: false)
        line = ->(o) { (bent && o[:bent]) || o[:ring] }
        doors, windows = openings.partition { |o| o[:kind] == 'door' }
        left = doors.sort_by { |o| o[:from] }
        outer = []
        contour = state[:contour]
        contour.each_with_index do |a, i|
          outer << a
          b = contour[(i + 1) % contour.size]
          next unless [a, b].all? { |p| (p[1] - state[:base]).abs <= TOL }

          here = left.select { |o| o[:from] > a[0] + 1 && o[:to] < b[0] - 1 }
          here.each { |o| outer.concat(line.call(o)) }
          left -= here
        end
        raise ArgumentError, "#{label(left.first)} must leave at least 1 mm of wall at both ends." unless left.empty?

        [outer, windows.map(&line)]
      end

      def rows(openings)
        openings.map do |o|
          { 'id' => o[:id], 'kind' => o[:kind], 'from_mm' => round(o[:from]), 'to_mm' => round(o[:to]),
            'sill_mm' => round(o[:sill]), 'head_mm' => round(o[:head]) }.merge(shape_row(o))
        end
      end

      # A tread, a kerb or a filler strip is also a slab with two equal upright faces, but no wall.
      def wall_size?(state, thickness)
        height = state[:contour].map(&:last).max - state[:base]
        height >= MIN_WALL_HEIGHT && height >= thickness
      end

      # Corners of a wall that is not a plain rectangle (stepped or sloped top), or nil.
      def outline(state)
        us, vs = state[:contour].transpose
        plain = state[:contour].size == 4 && state[:contour].all? { |u, v| [us.min, us.max].any? { |x| (x - u).abs <= TOL } && [vs.min, vs.max].any? { |y| (y - v).abs <= TOL } }
        plain ? nil : state[:contour].map { |p| p.map { |c| round(c) } }
      end

      # The same opening with the room for a lintel over it: how far it lies on the wall at each side and how high it is.
      def with_lintel(opening, seat, base)
        from, to, low, head = opening[:from], opening[:to], base + opening[:sill], base + opening[:head]
        ring = [[from, low], [from, head], [from - seat[:left], head], [from - seat[:left], head + seat[:high]],
                [to + seat[:right], head + seat[:high]], [to + seat[:right], head], [to, head], [to, low]]
        ring = drop_straight(ring.each_with_object([]) { |p, out| out << p unless out.any? && Math.hypot(p[0] - out.last[0], p[1] - out.last[1]) <= TOL })
        ring = ring.rotate(ring.index { |p| (p[0] - from).abs <= TOL && (p[1] - low).abs <= TOL })
        opening.merge(ring: ring, bent: ring, lintel: seat)
      end

      # Boxes of the lintels in wall coordinates: [from, to, bottom, top].
      def lintels(openings, base)
        openings.select { |o| o[:lintel] }.map { |o| [o[:from] - o[:lintel][:left], o[:to] + o[:lintel][:right], base + o[:head], base + o[:head] + o[:lintel][:high]] }
      end

      def label(opening)
        "#{opening[:id] || 'New opening'} (#{round(opening[:from])}-#{round(opening[:to])} mm)"
      end

      # What a row says about the head: nothing for a rectangle.
      def shape_row(opening)
        case opening[:shape]
        when 'rect' then opening[:lintel] ? { 'lintel_mm' => opening[:lintel].values_at(:left, :right, :high).map { |v| round(v) } } : {}
        when 'arch' then { 'arch_rise_mm' => round(opening[:rise]) }
        when 'round' then { 'round' => true }
        else { 'shape' => 'not_rectangular' }
        end
      end

      def number(list)
        list.sort_by { |o| [o[:from].round, o[:sill].round] }.each_with_index.map { |o, i| o.merge(id: "o#{i + 1}") }
      end

      private

      # The opening itself when nothing changes, so that its wall is left alone.
      def sized(opening, width, height, sill, base)
        now = { 'from_mm' => opening[:from], 'to_mm' => opening[:to], 'sill_mm' => opening[:sill], 'head_mm' => opening[:head] }
        want = {}
        if width
          middle = (opening[:from] + opening[:to]) / 2
          want.merge!('from_mm' => middle - width / 2.0, 'to_mm' => middle + width / 2.0)
        end
        want['sill_mm'] = sill if sill
        want['head_mm'] = (sill || opening[:sill]) + (height || opening[:head] - opening[:sill]) if (height || sill) && opening[:shape] != 'round'
        return opening if want.all? { |k, v| (v - now[k]).abs < 0.05 }

        resized(opening, want, base)
      end

      def round(value)
        r = value.round(1)
        r == r.to_i ? r.to_i : r
      end

      def opening(ring, kind, base)
        points = kind == 'window' ? drop_straight(ring) : ring
        us = points.map(&:first)
        vs = points.map(&:last)
        square = points.size == 4 && points.all? { |u, v| [us.min, us.max].any? { |x| (x - u).abs <= TOL } && [vs.min, vs.max].any? { |y| (y - v).abs <= TOL } }
        found = { kind: kind, from: us.min, to: us.max, sill: vs.min - base, head: vs.max - base, ring: points }
        return found.merge(shape: 'rect') if square

        seated = lintel_shape(points, base)
        return found.merge(seated) if seated

        found.merge(round_shape(points) || arch_shape(points, base) || { shape: nil })
      end

      # A straight opening with the seat of a lintel over it, wider than the opening: the sizes of the opening itself.
      def lintel_shape(points, base)
        return nil unless [6, 8].include?(points.size)

        levels = points.map(&:last).sort.each_with_object([]) { |v, out| out << v if out.empty? || v - out.last > TOL }
        return nil unless levels.size == 3

        low, head, top = levels
        narrow, wide = [low, top].map { |l| points.select { |_, v| (v - l).abs <= TOL }.map(&:first).minmax }
        return nil unless wide[0] <= narrow[0] + TOL && wide[1] >= narrow[1] - TOL

        seat = { left: [narrow[0] - wide[0], 0.0].max, right: [wide[1] - narrow[1], 0.0].max, high: top - head }
        made = with_lintel({ from: narrow[0], to: narrow[1], sill: low - base, head: head - base, ring: [], bent: [] }, seat, base)
        same = ->(p, q) { (p[0] - q[0]).abs <= TOL && (p[1] - q[1]).abs <= TOL }
        return nil unless made[:ring].size == points.size && points.all? { |p| made[:ring].any? { |q| same.(p, q) } }

        made.slice(:from, :to, :sill, :head).merge(shape: 'rect', lintel: seat)
      end

      # A circle, however its corners are turned.
      def round_shape(points)
        return nil if points.size < 8

        cx, cy = points.transpose.map { |v| (v.min + v.max) / 2 }
        far = points.map { |x, y| Math.hypot(x - cx, y - cy) }
        # Corners that miss the top or the sides make the box a little smaller than the circle.
        far.max - far.min <= ARC_FIT ? { shape: 'round' } : nil
      end

      # Upright jambs (or none) below one arc of half a circle at most.
      def arch_shape(points, base)
        left, right = points.map(&:first).minmax
        low = points.map(&:last).min
        foot = [left, right].map { |x| points.find { |u, v| (u - x).abs <= TOL && (v - low).abs <= TOL } }
        return nil unless foot.all? && points.count { |_, v| (v - low).abs <= TOL } == 2

        springs = [left, right].map { |x| points.select { |u, _| (u - x).abs <= TOL }.map(&:last).max }
        return nil if (springs[0] - springs[1]).abs > TOL

        spring = springs[0]
        arc = points.select { |u, v| v > spring + TOL && u.between?(left, right) }
        return nil if arc.size < 2 || points.size != arc.size + (spring - low > TOL ? 4 : 2)

        middle = (left + right) / 2
        half = (right - left) / 2
        x, y = arc.max_by(&:last)
        up = y - spring
        # The circle through both springing points and the highest corner; its crown may lie between two corners.
        centre = (up * up + (x - middle)**2 - half * half) / (2 * up)
        radius = Math.hypot(half, centre)
        rise = centre + radius
        return nil if rise > half + ARC_FIT || rise < MIN_RISE / 2
        return nil unless arc.all? { |u, v| (Math.hypot(u - middle, v - spring - centre) - radius).abs <= ARC_FIT }

        rise = [rise, half].min
        { shape: 'arch', rise: rise, head: spring + rise - base }
      end

      def shaped(from, to, sill, head, shape, rise, base)
        door = sill <= TOL && shape != 'round'
        low = door ? base : base + sill
        bent = case shape
               when 'round' then [[from, base + (sill + head) / 2, -1.0], [to, base + (sill + head) / 2, -1.0]]
               when 'arch'
                 spring = base + head - rise
                 line = [[from, low], [from, spring, -rise * 2 / (to - from)], [to, spring], [to, low]]
                 spring - low > TOL ? line : line[1, 2]
               else [[from, low], [from, base + head], [to, base + head], [to, low]]
               end
        ring = shape == 'rect' ? bent : AISketchBridge.expand_bulges(bent, closed: true, tolerance: 0.5, label: 'Opening').first
        { kind: door ? 'door' : 'window', from: from, to: to, sill: door ? 0.0 : sill, head: head, shape: shape, rise: rise, ring: ring, bent: bent }
      end

      def resized(old, change, base)
        unless old[:shape] || change.key?('arch_rise_mm') || change['round']
          raise ArgumentError, "#{label(old)} has a free shape: remove it and add a new opening instead, or give arch_rise_mm or round."
        end
        raise ArgumentError, "Give #{label(old)} at least one new size, or remove: true." if (change.keys - %w[id remove]).empty?

        made = rectangle(change, old, old[:id], base)
        made = with_lintel(made, old[:lintel], base) if old[:lintel] && made[:shape] == 'rect'
        made.merge(id: old[:id])
      end

      # Rise of the head after a change: as asked, else as before. Half round stays half round at another width.
      def rise_of(change, from, wide, tall, name)
        given = change['arch_rise_mm']
        raise ArgumentError, "#{name}: arch_rise_mm must be a number in mm." unless given.nil? || (given.is_a?(Numeric) && given.finite?)

        old = from[:shape] == 'arch' ? from[:rise] : 0.0
        old = wide / 2 if from[:shape] == 'arch' && (old - (from[:to] - from[:from]) / 2).abs <= TOL
        rise = (given || [old, wide / 2].min).to_f
        return 0.0 if rise.zero?
        raise ArgumentError, "#{name}: arch_rise_mm must be 0 for a straight head, or #{MIN_RISE.to_i} to #{round(wide / 2)} mm (half the width)." unless rise.between?(MIN_RISE, wide / 2 + TOL)
        raise ArgumentError, "#{name}: the arch is higher than the opening." if rise > tall + TOL

        [rise, wide / 2, tall].min
      end

      # A round opening has the width as its diameter. Its middle stays where it was unless sill_mm says otherwise.
      def circle(change, from, name, base)
        raise ArgumentError, "#{name}: a round opening has no arch_rise_mm." if change['arch_rise_mm'].to_f.positive?

        size = %i[from to].map { |k| change.fetch("#{k}_mm", from[k]) }
        raise ArgumentError, "#{name} needs from_mm and to_mm in mm." unless size.all? { |v| v.is_a?(Numeric) && v.finite? && v.abs <= 1_000_000 }

        wide = size[1] - size[0]
        raise ArgumentError, "#{name}: to_mm must be at least #{MIN_SIZE.to_i} mm past from_mm." if wide < MIN_SIZE

        sill = change['sill_mm'] || (change['head_mm'] && change['head_mm'] - wide) || (from[:head] && (from[:sill] + from[:head] - wide) / 2)
        raise ArgumentError, "#{name}: give sill_mm, the lowest point of the round opening." unless sill.is_a?(Numeric) && sill.finite?
        raise ArgumentError, "#{name}: a round opening must stay above the bottom of the wall." if sill < 1

        shaped(size[0].to_f, size[1].to_f, sill.to_f, sill.to_f + wide, 'round', nil, base)
      end

      def rectangle(change, from, name, base)
        raise ArgumentError, "#{name}: round must be true or false." unless [nil, true, false].include?(change['round'])
        return circle(change, from, name, base) if change['round'] || (from[:shape] == 'round' && change['round'].nil? && !change.key?('arch_rise_mm'))

        from_u, to_u, sill, head = %i[from to sill head].map do |key|
          value = change.fetch("#{key}_mm", from[key])
          raise ArgumentError, "#{name} needs #{key}_mm in mm." unless value.is_a?(Numeric) && value.finite? && value.abs <= 1_000_000

          value.to_f
        end
        raise ArgumentError, "#{name}: to_mm must be at least #{MIN_SIZE.to_i} mm past from_mm." if to_u - from_u < MIN_SIZE
        raise ArgumentError, "#{name}: head_mm must be at least #{MIN_SIZE.to_i} mm above sill_mm." if head - sill < MIN_SIZE
        raise ArgumentError, "#{name}: sill_mm must be 0 or more (0 = down to the bottom of the wall)." if sill < -TOL

        rise = rise_of(change, from, to_u - from_u, head - sill, name)
        shaped(from_u, to_u, sill, head, rise.zero? ? 'rect' : 'arch', rise, base)
      end

      def counter_clockwise(ring)
        area = ring.each_with_index.sum { |a, i| b = ring[(i + 1) % ring.size]; a[0] * b[1] - a[1] * b[0] }
        area.negative? ? ring.reverse : ring
      end

      # Points in the middle of a straight run say nothing about the shape.
      def drop_straight(ring)
        n = ring.size
        ring.each_with_index.reject do |p, i|
          a = ring[i - 1]
          b = ring[(i + 1) % n]
          length = Math.hypot(b[0] - a[0], b[1] - a[1])
          length > TOL && ((b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])).abs / length < 0.05
        end.map(&:first)
      end
    end
  end

  # Where a wall stands and what its outline is, or nil when the part is not a straight upright
  # slab: two equal vertical faces, everything else between them, nothing nested inside.
  def self.read_wall(entity, parent_tr)
    ents = entity.definition.entities
    return nil if ents.any? { |e| e.respond_to?(:definition) }

    world = parent_tr * entity.transformation
    faces = ents.grep(Sketchup::Face)
    sides = faces.select { |f| f.normal.transform(world).normalize.z.abs < 0.001 }.sort_by { |f| -f.area }
    front = sides.first
    return nil unless front

    normal = front.normal.transform(world).normalize
    back = sides.find { |f| f != front && f.normal.transform(world).normalize.dot(normal) < -0.9999 && (f.area - front.area).abs <= front.area * 0.005 }
    return nil unless back

    along = Z_AXIS.cross(normal).normalize
    if along.x < -0.001 || (along.x.abs <= 0.001 && along.y.negative?)
      front, back = back, front
      normal = normal.reverse
      along = along.reverse
    end
    place = ->(v) { v.position.transform(world) }
    at = place.call(front.vertices.first)
    thickness = (at - place.call(back.vertices.first)).dot(normal)
    return nil unless thickness.positive?
    return nil unless faces.flat_map(&:vertices).uniq.all? do |v|
      d = (at - place.call(v)).dot(normal)
      [d, d - thickness].any? { |x| x.abs < 0.02 }
    end

    points = front.vertices.map(&place)
    start = points.map { |p| (p - at).dot(along) }.min
    bottom = points.map(&:z).min
    origin = at.offset(along, start)
    origin.z = bottom
    flat = ->(loop) { loop.vertices.map { |v| d = place.call(v) - origin; [d.dot(along).to_mm, d.z.to_mm] } }
    state = WallOpenings.read(flat.call(front.outer_loop), (front.loops - [front.outer_loop]).map(&flat))
    return nil unless WallOpenings.wall_size?(state, thickness.to_mm)

    us, vs = state[:contour].transpose
    { world: world, origin: origin, along: along, normal: normal, thickness: thickness, state: state,
      length: us.max, height: vs.max, front_material: front.material, back_material: back.material,
      edge_material: (faces - [front, back]).map(&:material).compact.first,
      curved: ents.grep(Sketchup::Edge).any?(&:soft?) }
  end

  def self.wall_summary(wall)
    finish = wall[:origin].offset(wall[:along], wall[:length].mm)
    summary = { 'start_mm' => round_pt_mm(wall[:origin]), 'end_mm' => round_pt_mm(finish), 'length_mm' => wall[:length].round(1),
                'height_mm' => wall[:height].round(1), 'thickness_mm' => wall[:thickness].to_mm.round(1),
                'openings' => WallOpenings.rows(wall[:state][:openings]) }
    # height_mm is only the highest point when the top steps or slopes: give the corners [along, up] too.
    outline = WallOpenings.outline(wall[:state])
    outline ? summary.merge('outline_mm' => outline) : summary
  end

  def self.edit_openings(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    id = request['wall_id'].to_s
    entity, parent_tr = collect_instances_with_tr(model.entities).find { |e, _| e.persistent_id.to_s == id }
    raise ArgumentError, "Wall ID not found: #{id}" unless entity

    wall = read_wall(entity, parent_tr)
    unless wall
      raise ArgumentError, "'#{entity.name}' is not one straight wall: it needs two equal upright faces and nothing nested inside. " \
                           'Pick the wall part itself, not the group around it.'
    end
    old = wall[:state][:openings]
    fresh = WallOpenings.change(wall[:state], request['changes'])
    outer, holes = checked_rings(wall, fresh)

    show = ->(list) { list.empty? ? 'none' : list.map { |o| "#{WallOpenings.label(o)} z #{o[:sill].round}-#{o[:head].round}" }.join(', ') }
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Change the openings of '#{entity.name}' in #{model_name}?\n\nNow: #{show.call(old)}\nAfter: #{show.call(fresh)}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    own = run_made_all?([entity])
    model.start_operation('Edit Wall Openings', true)
    begin
      rebuild_wall(model, entity, parent_tr, wall, fresh, outer, holes)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    @run_parts.record([entity]) if own
    { 'wall_id' => id, 'name' => entity.name, 'wall' => wall_summary(read_wall(entity, parent_tr)), 'quality' => quality_report(entity),
      'note' => 'Opening ids are numbered again from the start of the wall. Doors and windows standing in a changed opening are not moved: move or rebuild them.' }
  end

  # The rings of a wall with these openings, or a refusal that says what the wall is like now.
  def self.checked_rings(wall, openings)
    BentWalls.clear_of(wall[:blocked], openings) if wall[:part]
    outer, holes = WallOpenings.rings(wall[:state], openings)
    begin
      @curve_points = true
      validate_outline(outer)
      validate_holes(outer, holes)
    rescue StandardError
      raise ArgumentError, 'These openings do not fit: they overlap each other or reach outside the wall. ' \
                           "The wall is #{wall[:length].round} mm long and #{wall[:height].round} mm high; its openings are #{WallOpenings.rows(wall[:state][:openings]).inspect}."
    ensure
      @curve_points = false
    end
    [outer, holes]
  end

  # Inside an open operation: the same wall part with other openings, as the approved ones from now on.
  def self.rebuild_wall(model, entity, parent_tr, wall, openings, outer, holes)
    # Copies of this wall elsewhere keep their openings.
    entity.make_unique if entity.definition.count_instances > 1
    return redraw_stretch(entity, parent_tr, wall, openings) if wall[:part]

    redraw_wall(entity, wall, outer, holes, openings.any? { |o| %w[arch round].include?(o[:shape]) })
    move_lintels(model, entity, wall, openings)
    raise "Could not rebuild '#{entity.name}' as a closed solid." unless entity.manifold?

    PlanCheck.change_openings(model, entity.persistent_id.to_s, PlanCheck.rows_in_house(model, entity, parent_tr) || WallOpenings.rows(openings))
  end

  # The lintels of a wall whose openings changed: each goes to where its opening is now, those of removed openings go.
  def self.move_lintels(model, entity, wall, openings)
    was, now = [wall[:state][:openings], openings].map { |list| WallOpenings.lintels(list, wall[:state][:base]) }
    gone = was - now
    return if gone.empty?

    corners = lambda do |(from, to, low, high)|
      a = wall[:origin].offset(wall[:along], from.mm).offset(Z_AXIS, low.mm)
      [a, a.offset(wall[:along], (to - from).mm), a.offset(wall[:along], (to - from).mm).offset(wall[:normal], -wall[:thickness]), a.offset(wall[:normal], -wall[:thickness]), (high - low).mm]
    end
    held = collect_instances_with_tr(model.entities).select { |e, _| e.get_attribute('AISketchBridge', 'lintel') }.map do |e, tr|
      box = world_bounds_mm(e, tr)
      [e, tr, box['min'].zip(box['max']).map { |a, b| (a + b) / 2.0 }]
    end
    found = gone.map do |box|
      a, _, c, high = corners.(box).values_at(0, 1, 2, 4)
      middle = [(a.x + c.x) / 2, (a.y + c.y) / 2, a.z + high / 2].map(&:to_mm)
      held.find { |_, _, at| at.zip(middle).all? { |x, y| (x - y).abs < 1 } }
    end
    found.zip(now - was).each do |(e, tr), box|
      next unless e
      next e.erase! unless box

      e.make_unique if e.definition.count_instances > 1
      *ring, high = corners.(box)
      back = (tr * e.transformation).inverse
      e.definition.entities.clear!
      face = e.definition.entities.add_face(ring.map { |p| p.transform(back) })
      face.reverse! if face.normal.z.negative?
      face.pushpull(high)
    end
  end

  def self.redraw_wall(entity, wall, outer, holes, arcs = false)
    ents = entity.definition.entities
    back_to_part = wall[:world].inverse
    place = ->((u, v)) { wall[:origin].offset(wall[:along], u.mm).offset(Z_AXIS, v.mm).transform(back_to_part) }
    first = outer.first
    inner_side = wall[:origin].offset(wall[:along], first[0].mm).offset(Z_AXIS, first[1].mm).offset(wall[:normal], -wall[:thickness]).transform(back_to_part)
    inward = inner_side - place.call(first)

    ents.clear!
    face = ents.add_face(outer.map(&place))
    raise "Could not redraw '#{entity.name}'." unless face

    holes.each do |ring|
      hole = ents.add_face(ring.map(&place))
      raise "Could not cut an opening in '#{entity.name}'." unless hole && hole != face

      hole.erase!
    end
    face.reverse! if face.normal.dot(inward).negative?
    face.pushpull(inward.length)
    finish_surface(ents, wall[:curved] || arcs ? 15.degrees : nil)
    ents.grep(Sketchup::Face).each do |f|
      side = f.normal.dot(inward.normalize)
      material = side < -0.999 ? wall[:front_material] : side > 0.999 ? wall[:back_material] : wall[:edge_material]
      f.material = material if material
    end
  end
end
