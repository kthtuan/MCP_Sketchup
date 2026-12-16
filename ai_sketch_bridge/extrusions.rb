module AISketchBridge
  unless defined?(PLANES)
    PLANES = {
      'XY' => [[0, 1], 2],
      'XZ' => [[0, 2], 1],
      'YZ' => [[1, 2], 0]
    }.freeze
  end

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
    raise 'Use 3–96 distinct profile vertices.' unless points.is_a?(Array) && (3..96).cover?(points.size)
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

  def self.extrusion_spec(profile)
    name = profile.fetch('name')
    unless name.is_a?(String) && (1..64).cover?(name.size) && !name.strip.empty? && !name.match?(/[[:cntrl:]]/)
      raise 'Use a name of 1–64 visible characters.'
    end
    plane = profile.fetch('plane')
    axes, direction = PLANES.fetch(plane) { raise 'Plane must be XY, XZ or YZ.' }
    origin = triple(profile.fetch('origin_mm'), positive: false)
    points = profile.fetch('points_mm')
    validate_outline(points)
    depth = profile.fetch('depth_mm')
    unless depth.is_a?(Numeric) && depth.finite? && depth.between?(1, 1_000_000)
      raise 'Extrusion depth must be in the range 1–1000000 mm.'
    end
    mat_spec = validate_material_spec(profile['material'], fallback_rgb: profile['rgb'])
    tag_name = profile['tag'] ? validate_visible_name(profile['tag'], label: 'tag') : nil
    rot_z = validate_rotation_z(profile['rotation_z_deg'])
    vertices = points.map do |point|
      coords = origin.dup
      axes.each_with_index { |axis, i| coords[axis] += point[i] }
      coords.map(&:mm)
    end
    { name: name, plane: plane, origin: origin, vertices: vertices, depth: depth, direction: direction, material: mat_spec, tag: tag_name, rot_z: rot_z }
  end

  def self.create_extrusions(model, request)
    raise 'The active model changed. Call model_info again.' if request['model_token'] != model_token(model)
    raise 'Exit group/component editing first.' if model.active_path
    parent_group = request['parent_group'] ? validate_visible_name(request['parent_group'], label: 'parent_group') : nil
    profiles = request.fetch('profiles')
    raise 'Provide 1–12 profiles.' unless profiles.is_a?(Array) && (1..12).cover?(profiles.size)
    specs = profiles.map { |profile| extrusion_spec(profile) }
    plan = specs.map do |spec|
      "#{spec[:name]} • #{spec[:plane]}, #{spec[:vertices].length} vertices, #{spec[:depth]} mm @ (#{spec[:origin].join(', ')})"
    end.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    parent_note = parent_group ? " inside group '#{parent_group}'" : ''
    raise 'User declined in SketchUp.' unless UI.messagebox("Draw these profiles#{parent_note} in #{model_name}?\n\n#{plan}", MB_YESNO) == IDYES
    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?
    model.start_operation('AI Sketch Bridge: Extrude profiles', true)
    begin
      target_entities = resolve_parent_entities(model, parent_group)
      created = specs.map do |spec|
        group = target_entities.add_group
        group.name = spec[:name]
        face = group.entities.add_face(spec[:vertices])
        raise "Could not build profile #{spec[:name]}." unless face
        axis = [0, 0, 0]
        axis[spec[:direction]] = 1
        face.reverse! if face.normal.dot(Geom::Vector3d.new(*axis)) < 0
        face.pushpull(spec[:depth].mm)
        raise "Extrusion is not a solid: #{spec[:name]}." unless group.manifold?
        if spec[:rot_z] && spec[:rot_z].abs > 1e-6
          origin_pt = Geom::Point3d.new(*spec[:origin].map(&:mm))
          group.transform!(Geom::Transformation.rotation(origin_pt, Z_AXIS, spec[:rot_z].degrees))
        end
        apply_material_spec(model, group, spec[:material]) if spec[:material]
        apply_tag(model, group, spec[:tag]) if spec[:tag]
        group.persistent_id.to_s
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'created' => created, 'parent_group' => parent_group }
  end
end
