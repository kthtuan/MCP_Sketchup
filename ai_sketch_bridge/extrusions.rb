module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[PLANES].each { |c| remove_const(c) if const_defined?(c, false) }
  PLANES = {
    'XY' => [[0, 1], 2],
    'XZ' => [[0, 2], 1],
    'YZ' => [[1, 2], 0]
  }.freeze

  def self.turn(a, b, c)
    (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
  end

  def self.segments_cross?(a, b, c, d)
    return false if (0..1).any? { |axis|
      [a[axis], b[axis]].max < [c[axis], d[axis]].min ||
        [c[axis], d[axis]].max < [a[axis], b[axis]].min
    }

    turn(a, b, c) * turn(a, b, d) <= 0 && turn(c, d, a) * turn(c, d, b) <= 0
  end

  def self.validate_outline(points)
    raise 'Use 3–96 distinct profile vertices.' unless points.is_a?(Array) && (3..(@curve_points ? MAX_CURVE_POINTS : 96)).cover?(points.size)
    unless points.all? { |point| point.is_a?(Array) && point.size == 2 &&
      point.all? { |coordinate| coordinate.is_a?(Numeric) && coordinate.finite? && coordinate.abs <= 1_000_000 } }
      raise 'Each vertex must have two finite coordinates in mm.'
    end
    raise 'Remove repeated profile vertices, including the closing point.' unless points.uniq.size == points.size
    n = points.size
    edges = points.each_with_index.map { |point, i| [point, points[(i + 1) % n]] }
    edges.each_with_index do |(a, b), i|
      raise 'Profile edges must be at least 0.1 mm.' if Math.hypot(b[0] - a[0], b[1] - a[1]) < 0.1
      c = points[(i + 2) % n]
      if turn(a, b, c).abs < 1e-8 &&
         (b[0] - a[0]) * (c[0] - b[0]) + (b[1] - a[1]) * (c[1] - b[1]) <= 0
        raise 'Profile edge doubles back.'
      end
      ((i + 2)...n).each do |j|
        next if i.zero? && j == n - 1
        raise 'Profile edges intersect.' if segments_cross?(a, b, *edges[j])
      end
    end
    twice_area = edges.sum { |a, b| a[0] * b[1] - a[1] * b[0] }
    raise 'Profile area must be at least 1 mm².' if twice_area.abs < 2
  end

  def self.curved_outline(raw, tolerance)
    raise 'Use 2–96 profile vertices (2 when both carry a bulge).' unless raw.is_a?(Array) && (2..96).cover?(raw.size)
    points, turn, arc = expand_bulges(raw, closed: true, tolerance: tolerance)
    @curve_points = true
    validate_outline(points)
    [points, turn, arc]
  ensure
    @curve_points = false
  end

  def self.extrusion_spec(profile)
    name = profile.fetch('name')
    unless name.is_a?(String) && (1..64).cover?(name.size) && !name.strip.empty? && !name.match?(/[[:cntrl:]]/)
      raise 'Use a name of 1–64 visible characters.'
    end
    plane = profile.fetch('plane')
    axes, direction = PLANES.fetch(plane) { raise 'Plane must be XY, XZ or YZ.' }
    origin = triple(profile.fetch('origin_mm'), positive: false)
    tolerance = validate_curve_tolerance(profile['curve_tolerance_mm'])
    points, turn, arc = curved_outline(profile.fetch('points_mm'), tolerance)
    arc_keys = {}
    mark = ->(ring, flags) { ring.each_with_index { |pt, i| arc_keys[pt.map { |c| c.round(2) + 0.0 }] = true if flags[i] } }
    mark.call(points, arc)
    raw_holes = profile['holes_mm'] || []
    raise 'holes_mm accepts up to 24 outlines.' unless raw_holes.is_a?(Array) && raw_holes.size <= 24
    holes = raw_holes.map do |hole|
      ring, hole_turn, hole_arc = curved_outline(hole, tolerance)
      mark.call(ring, hole_arc)
      turn = [turn, hole_turn].max
      ring
    end
    validate_holes(points, holes)
    depth = profile.fetch('depth_mm')
    unless depth.is_a?(Numeric) && depth.finite? && depth.between?(1, 1_000_000)
      raise 'Extrusion depth must be in the range 1–1000000 mm.'
    end
    mat_spec = validate_material_spec(profile['material'], fallback_rgb: profile['rgb'])
    tag_name = profile['tag'] ? validate_visible_name(profile['tag'], label: 'tag') : nil
    rot3 = validate_rotate_3d(profile['rotate_deg'], fallback_z: profile['rotation_z_deg'])
    to_model = lambda do |ring|
      ring.map do |point|
        coords = origin.dup
        axes.each_with_index { |axis, i| coords[axis] += point[i] }
        coords.map(&:mm)
      end
    end
    vertices = to_model.call(points)
    { name: name, plane: plane, origin: origin, vertices: vertices, holes: holes.map(&to_model), smooth: turn, arc_keys: arc_keys, axes: axes, depth: depth, direction: direction, material: mat_spec, tag: tag_name, rot3: rot3 }
  end

  # Draws one profile as a closed solid group. Runs inside the operation of the caller.
  def self.extrude_group(model, target_entities, spec, quality)
    group = target_entities.add_group
    group.name = spec[:name]
    face = group.entities.add_face(spec[:vertices])
    raise "Could not build profile #{spec[:name]}." unless face
    spec[:holes].each do |ring|
      inner = group.entities.add_face(ring)
      raise "Could not cut a hole in #{spec[:name]}." unless inner && inner != face
      inner.erase!
    end
    axis = [0, 0, 0]
    axis[spec[:direction]] = 1
    face.reverse! if face.normal.dot(Geom::Vector3d.new(*axis)) < 0
    face.pushpull(spec[:depth].mm)
    # Side edges of the extrusion run through one outline point; smooth only those on an arc.
    plane_key = lambda do |pt|
      spec[:axes].map { |k| (pt.to_a[k].to_mm - spec[:origin][k]).round(2) + 0.0 }
    end
    finish_surface(group.entities, spec[:smooth]) do |edge|
      a, b = edge.vertices.map { |v| plane_key.call(v.position) }
      a == b && spec[:arc_keys][a]
    end
    raise "Extrusion is not a solid: #{spec[:name]}." unless group.manifold?
    quality << { 'name' => spec[:name] }.merge(quality_report(group))
    if spec[:rot3]
      origin_pt = Geom::Point3d.new(*spec[:origin].map(&:mm))
      apply_3d_rotations(group, origin_pt, spec[:rot3])
    end
    apply_material_spec(model, group, spec[:material]) if spec[:material]
    apply_tag(model, group, spec[:tag]) if spec[:tag]
    group
  end

  def self.create_extrusions(model, request)
    raise 'The active model changed. Call model_info again.' if request['model_token'] != model_token(model)
    ensure_root_editing_context(model)
    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    profiles = request.fetch('profiles')
    raise 'Provide 1–12 profiles.' unless profiles.is_a?(Array) && (1..12).cover?(profiles.size)
    specs = profiles.map { |profile| extrusion_spec(profile) }
    plan = specs.map do |spec|
      "#{spec[:name]} • #{spec[:plane]}, #{spec[:vertices].length} vertices, #{spec[:depth]} mm @ (#{spec[:origin].join(', ')})"
    end.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    raise 'User declined in SketchUp.' unless confirm_edit("Draw these profiles#{parent_note} in #{model_name}?\n\n#{plan}")
    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?
    quality = []
    model.start_operation('Extrude Profiles', true)
    begin
      target_entities = resolve_parent_path_entities(model, path_segments)
      created = specs.map { |spec| extrude_group(model, target_entities, spec, quality).persistent_id.to_s }
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'created' => created, 'parent_path' => path_segments, 'quality' => quality }
  end
end
