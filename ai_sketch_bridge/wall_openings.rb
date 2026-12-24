module AISketchBridge
  # Doors and windows of a straight wall as numbers, in wall coordinates: u along the wall from its
  # start, v up from its bottom edge, mm. The wall is read from its own outline, so it works on any
  # wall whatever tool drew it. Plain Ruby, no SketchUp calls: tests/test_wall_openings.rb.
  module WallOpenings
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TOL MIN_SIZE MIN_WALL_HEIGHT MAX_CHANGES CHANGE_KEYS].each { |c| remove_const(c) if const_defined?(c, false) }
    TOL = 0.5
    MIN_SIZE = 50.0
    MIN_WALL_HEIGHT = 300.0
    MAX_CHANGES = 24
    CHANGE_KEYS = %w[id remove from_mm to_mm sill_mm head_mm].freeze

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
        doors = list.select { |o| o[:kind] == 'door' }.sort_by { |o| o[:from] }
        doors.each_cons(2) { |a, b| raise ArgumentError, "#{label(a)} and #{label(b)} overlap." if b[:from] <= a[:to] + 1 }
        number(list)
      end

      # The outline with its doors cut in, and the window rings, ready to draw.
      def rings(state, openings)
        doors, windows = openings.partition { |o| o[:kind] == 'door' }
        left = doors.sort_by { |o| o[:from] }
        outer = []
        contour = state[:contour]
        contour.each_with_index do |a, i|
          outer << a
          b = contour[(i + 1) % contour.size]
          next unless [a, b].all? { |p| (p[1] - state[:base]).abs <= TOL }

          here = left.select { |o| o[:from] > a[0] + 1 && o[:to] < b[0] - 1 }
          here.each { |o| outer.concat(o[:ring]) }
          left -= here
        end
        raise ArgumentError, "#{label(left.first)} must leave at least 1 mm of wall at both ends." unless left.empty?

        [outer, windows.map { |o| o[:ring] }]
      end

      def rows(openings)
        openings.map do |o|
          { 'id' => o[:id], 'kind' => o[:kind], 'from_mm' => round(o[:from]), 'to_mm' => round(o[:to]),
            'sill_mm' => round(o[:sill]), 'head_mm' => round(o[:head]) }.merge(o[:rect] ? {} : { 'shape' => 'not_rectangular' })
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

      def label(opening)
        "#{opening[:id] || 'New opening'} (#{round(opening[:from])}-#{round(opening[:to])} mm)"
      end

      private

      def round(value)
        r = value.round(1)
        r == r.to_i ? r.to_i : r
      end

      def number(list)
        list.sort_by { |o| [o[:from].round, o[:sill].round] }.each_with_index.map { |o, i| o.merge(id: "o#{i + 1}") }
      end

      def opening(ring, kind, base)
        points = kind == 'window' ? drop_straight(ring) : ring
        us = points.map(&:first)
        vs = points.map(&:last)
        square = points.size == 4 && points.all? { |u, v| [us.min, us.max].any? { |x| (x - u).abs <= TOL } && [vs.min, vs.max].any? { |y| (y - v).abs <= TOL } }
        { kind: kind, from: us.min, to: us.max, sill: vs.min - base, head: vs.max - base, rect: square, ring: points }
      end

      def resized(old, change, base)
        raise ArgumentError, "#{label(old)} is not rectangular: remove it and add a new opening instead." unless old[:rect]
        raise ArgumentError, "Give #{label(old)} at least one new size, or remove: true." if (change.keys - %w[id remove]).empty?

        rectangle(change, old, old[:id], base).merge(id: old[:id])
      end

      def rectangle(change, from, name, base)
        from_u, to_u, sill, head = %i[from to sill head].map do |key|
          value = change.fetch("#{key}_mm", from[key])
          raise ArgumentError, "#{name} needs #{key}_mm in mm." unless value.is_a?(Numeric) && value.finite? && value.abs <= 1_000_000

          value.to_f
        end
        raise ArgumentError, "#{name}: to_mm must be at least #{MIN_SIZE.to_i} mm past from_mm." if to_u - from_u < MIN_SIZE
        raise ArgumentError, "#{name}: head_mm must be at least #{MIN_SIZE.to_i} mm above sill_mm." if head - sill < MIN_SIZE
        raise ArgumentError, "#{name}: sill_mm must be 0 or more (0 = down to the bottom of the wall)." if sill < -TOL

        door = sill <= TOL
        low = door ? base : base + sill
        ring = [[from_u, low], [from_u, base + head], [to_u, base + head], [to_u, low]]
        { kind: door ? 'door' : 'window', from: from_u, to: to_u, sill: door ? 0.0 : sill, head: head, rect: true, ring: ring }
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
    outer, holes = WallOpenings.rings(wall[:state], fresh)
    begin
      @curve_points = true
      validate_outline(outer)
      validate_holes(outer, holes)
    rescue StandardError
      raise ArgumentError, 'These openings do not fit: they overlap each other or reach outside the wall. ' \
                           "The wall is #{wall[:length].round} mm long and #{wall[:height].round} mm high; its openings are #{WallOpenings.rows(old).inspect}."
    ensure
      @curve_points = false
    end

    show = ->(list) { list.empty? ? 'none' : list.map { |o| "#{WallOpenings.label(o)} z #{o[:sill].round}-#{o[:head].round}" }.join(', ') }
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Change the openings of '#{entity.name}' in #{model_name}?\n\nNow: #{show.call(old)}\nAfter: #{show.call(fresh)}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    own = run_made_all?([entity])
    model.start_operation('Edit Wall Openings', true)
    begin
      # Copies of this wall elsewhere keep their openings.
      entity.make_unique if entity.definition.count_instances > 1
      redraw_wall(entity, wall, outer, holes)
      raise "Could not rebuild '#{entity.name}' as a closed solid." unless entity.manifold?

      PlanCheck.change_openings(model, id, PlanCheck.rows_in_house(model, entity, parent_tr) || WallOpenings.rows(fresh))

      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    @run_parts.record([entity]) if own
    { 'wall_id' => id, 'name' => entity.name, 'wall' => wall_summary(read_wall(entity, parent_tr)), 'quality' => quality_report(entity),
      'note' => 'Opening ids are numbered again from the start of the wall. Doors and windows standing in a changed opening are not moved: move or rebuild them.' }
  end

  def self.redraw_wall(entity, wall, outer, holes)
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
    finish_surface(ents, wall[:curved] ? 11.degrees : nil)
    ents.grep(Sketchup::Face).each do |f|
      side = f.normal.dot(inward.normalize)
      material = side < -0.999 ? wall[:front_material] : side > 0.999 ? wall[:back_material] : wall[:edge_material]
      f.material = material if material
    end
  end
end
