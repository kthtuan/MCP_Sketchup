require 'fileutils'

module AISketchBridge
  ROOT = File.join(Dir.home, '.ai_sketch_bridge') unless defined?(ROOT)
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[COMPONENTS_DIR].each { |c| remove_const(c) if const_defined?(c, false) }
  COMPONENTS_DIR = File.join(ROOT, 'components')

  def self.validate_parent_path(parent_group, parent_path)
    if parent_path
      unless parent_path.is_a?(Array) && (1..6).cover?(parent_path.size)
        raise ArgumentError, 'parent_path must be an array of 1–6 group names.'
      end
      return parent_path.map { |seg| validate_visible_name(seg, label: 'parent_path segment') }
    end
    return [validate_visible_name(parent_group, label: 'parent_group')] if parent_group

    nil
  end

  # While a library unit is built (door_units.rb), its commands draw into the unit's own component and
  # belong to the operation around them.
  def self.edit_operation(model, name)
    return yield if @unit_entities

    model.start_operation(name, true)
    begin
      result = yield
      model.commit_operation
      result
    rescue StandardError
      model.abort_operation
      raise
    end
  end

  def self.resolve_parent_path_entities(model, path_segments)
    return @unit_entities if @unit_entities
    return model.entities if path_segments.nil? || path_segments.empty?

    current_entities = model.entities
    path_segments.each do |seg|
      added = false
      group = current_entities.grep(Sketchup::Group).find { |g| g.name == seg }
      unless group
        group = current_entities.add_group
        group.name = seg
        added = true
      end
      tag_path_group(model, group, seg)
      @run_parts&.record_container(group) if added && auto_approve?
      current_entities = group.entities
    end
    current_entities
  end

  # Where the axes of a group path stand in the model: identity unless one of its groups was moved or turned.
  def self.path_transform(model, path_segments)
    entities = model.entities
    (path_segments || []).reduce(IDENTITY) do |tr, seg|
      group = entities.grep(Sketchup::Group).find { |g| g.name == seg }
      break tr unless group

      entities = group.entities
      tr * group.transformation
    end
  end

  # A path segment named like an existing tag (LVL-01, A-RAILING, m_metal...)
  # gets that tag, so storey, element and material groups are filterable.
  # Other segments (project, object name) stay Untagged. Existing tags are
  # never overwritten here. A sort of building part (A-STAIR, S-PIT...) gets its tag even in a file that has none yet,
  # or the group could not be switched on and off.
  def self.tag_path_group(model, group, seg)
    layer = tag_layer(model, seg) || (element_tag?(seg) ? tag_layer!(model, seg) : nil)
    return unless layer
    return unless group.layer.nil? || group.layer == model.layers[0]

    group.layer = layer
  end

  def self.element_tag?(name)
    name.match?(/\A[AISMEPFQ]-/) && IFC_BIM_FOLDERS.any? { |f| f['tags'].any? { |t| t['name'] == name } }
  end

  def self.validate_rotate_3d(rotate_deg, fallback_z: nil)
    if rotate_deg
      unless rotate_deg.is_a?(Array) && rotate_deg.size == 3 &&
             rotate_deg.all? { |a| a.is_a?(Numeric) && a.finite? && a.between?(-360.0, 360.0) }
        raise ArgumentError, 'rotate_deg requires three numbers [rx, ry, rz] between -360 and 360.'
      end
      return rotate_deg.map(&:to_f)
    end
    return [0.0, 0.0, validate_rotation_z(fallback_z)] if fallback_z

    nil
  end

  def self.validate_mirror(mirror)
    return nil if mirror.nil?
    unless %w[X Y Z].include?(mirror)
      raise ArgumentError, "mirror must be 'X', 'Y', or 'Z'."
    end
    mirror
  end

  def self.apply_3d_rotations(entity, pivot_pt, rot3)
    return unless rot3

    rx, ry, rz = rot3
    entity.transform!(Geom::Transformation.rotation(pivot_pt, X_AXIS, rx.degrees)) if rx.abs > 1e-6
    entity.transform!(Geom::Transformation.rotation(pivot_pt, Y_AXIS, ry.degrees)) if ry.abs > 1e-6
    entity.transform!(Geom::Transformation.rotation(pivot_pt, Z_AXIS, rz.degrees)) if rz.abs > 1e-6
  end

  def self.apply_mirror_axis(entity, pivot_pt, axis)
    return unless axis

    sx = axis == 'X' ? -1.0 : 1.0
    sy = axis == 'Y' ? -1.0 : 1.0
    sz = axis == 'Z' ? -1.0 : 1.0
    entity.transform!(Geom::Transformation.scaling(pivot_pt, sx, sy, sz))
  end

  # SketchUp may join the flat triangles of a cap into one face and leave a cut line behind that
  # bounds no face; that one edge makes a closed part count as open. A mesh never asks for such edges.
  def self.drop_loose_edges(entities)
    loose = entities.grep(Sketchup::Edge).select { |e| e.faces.empty? }
    entities.erase_entities(loose) unless loose.empty?
  end

  def self.create_mesh(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    meshes = request.fetch('meshes')
    raise ArgumentError, 'Provide 1–8 meshes per operation.' unless meshes.is_a?(Array) && (1..8).cover?(meshes.size)

    specs = meshes.map do |m|
      raise ArgumentError, 'Each mesh must be an object.' unless m.is_a?(Hash)

      name = validate_visible_name(m.fetch('name'), label: 'Mesh name')
      verts = m.fetch('vertices_mm')
      unless verts.is_a?(Array) && (3..512).cover?(verts.size)
        raise ArgumentError, 'vertices_mm must contain 3–512 3D points.'
      end
      pts = verts.map { |v| triple(v, positive: false) }

      faces = m.fetch('faces')
      unless faces.is_a?(Array) && (1..512).cover?(faces.size)
        raise ArgumentError, 'faces must contain 1–512 index lists.'
      end
      n_verts = pts.size
      clean_faces = faces.map do |f|
        unless f.is_a?(Array) && (3..64).cover?(f.size) &&
               f.all? { |idx| idx.is_a?(Integer) && idx >= 0 && idx < n_verts } &&
               f.uniq.size == f.size
          raise ArgumentError, 'Each face needs 3–64 distinct valid vertex indices.'
        end
        f
      end

      smooth_deg = m['smooth_angle_deg']
      if smooth_deg && !(smooth_deg.is_a?(Numeric) && smooth_deg.finite? && smooth_deg.between?(0.0, 180.0))
        raise ArgumentError, 'smooth_angle_deg must be between 0 and 180.'
      end
      smooth_edges = m['smooth_edges']
      unless smooth_edges.nil? || (smooth_edges.is_a?(Array) && smooth_edges.size <= 1024 &&
             smooth_edges.all? { |e| e.is_a?(Array) && e.size == 2 && e.all? { |i| i.is_a?(Integer) && i >= 0 && i < n_verts } && e[0] != e[1] })
        raise ArgumentError, 'smooth_edges must be up to 1024 pairs of distinct valid vertex indices.'
      end
      require_solid = m['require_solid'] == true
      mat_spec = validate_material_spec(m['material'], fallback_rgb: m['rgb'])
      tag_name = m['tag'] ? validate_visible_name(m['tag'], label: 'tag') : nil

      {
        name: name, pts: pts, faces: clean_faces, smooth_deg: smooth_deg ? smooth_deg.to_f : nil,
        require_solid: require_solid, material: mat_spec, tag: tag_name, smooth_edges: smooth_edges
      }
    end

    preview = specs.map { |s| "#{s[:name]} • #{s[:pts].size} verts, #{s[:faces].size} faces" }.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    raise 'User declined in SketchUp.' unless confirm_edit("Create 3D meshes#{parent_note} in #{model_name}?\n\n#{preview}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    created = []
    edit_operation(model, 'Create 3D Meshes') do
      target_entities = resolve_parent_path_entities(model, path_segments)
      specs.each do |s|
        group = target_entities.add_group
        group.name = s[:name]
        pt3ds = s[:pts].map { |p| Geom::Point3d.new(*p.map(&:mm)) }
        built_faces = 0
        s[:faces].each do |indices|
          face_pts = indices.map { |i| pt3ds[i] }
          f = group.entities.add_face(face_pts)
          built_faces += 1 if f
        end
        raise "Could not build any faces for mesh #{s[:name]}." if built_faces == 0

        drop_loose_edges(group.entities)
        raise "Mesh #{s[:name]} is not a watertight solid." if s[:require_solid] && !group.manifold?

        finish_surface(group.entities, s[:smooth_deg] ? s[:smooth_deg].degrees : nil)
        smooth_listed_edges(group.entities, s[:smooth_edges].map { |a, b| [pt3ds[a], pt3ds[b]] }) if s[:smooth_edges]
        drop_loose_edges(group.entities)
        orient_outwards(group)
        raise "Mesh #{s[:name]} is not a watertight solid." if s[:require_solid] && !group.manifold?

        apply_material_spec(model, group, s[:material]) if s[:material]
        apply_tag(model, group, s[:tag]) if s[:tag]
        created << { 'id' => group.persistent_id.to_s, 'name' => s[:name] }.merge(quality_report(group))
      end
    end
    { 'created' => created, 'parent_path' => path_segments }
  end

  def self.follow_me(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    sweeps = request.fetch('sweeps')
    raise ArgumentError, 'Provide 1–8 follow_me sweeps per operation.' unless sweeps.is_a?(Array) && (1..8).cover?(sweeps.size)

    specs = sweeps.map do |sw|
      raise ArgumentError, 'Each sweep must be an object.' unless sw.is_a?(Hash)

      name = validate_visible_name(sw.fetch('name'), label: 'Sweep name')
      closed = sw['closed'] == true
      tolerance = validate_curve_tolerance(sw['curve_tolerance_mm'])
      profile, turn, profile_arc = curved_outline(sw.fetch('profile_2d_mm'), tolerance)
      raise ArgumentError, 'Give either path_2d_mm or path_3d_mm.' if sw.key?('path_2d_mm') == sw.key?('path_3d_mm')

      flat = nil
      if sw.key?('path_2d_mm')
        raw_path = sw['path_2d_mm']
        unless raw_path.is_a?(Array) && (2..128).cover?(raw_path.size)
          raise ArgumentError, 'path_2d_mm requires 2–128 points.'
        end
        plane = sw['plane'] || 'XY'
        raise ArgumentError, 'plane must be XY, XZ or YZ.' unless SWEEP_PLANES.key?(plane)

        path_pts, path_turn, path_arc = expand_bulges(raw_path, closed: closed, tolerance: tolerance, label: 'Path')
        turn = [turn, path_turn].max
        ring = closed ? path_pts + [path_pts[0]] : path_pts
        if ring.each_cons(2).any? { |a, b| Math.hypot(b[0] - a[0], b[1] - a[1]) < 0.1 }
          raise ArgumentError, 'Path points must be at least 0.1 mm apart, without repeating the first point.'
        end
        flat = { plane: plane, origin: triple(sw['origin_mm'] || [0, 0, 0], positive: false), path: path_pts, closed: closed, profile: profile,
                 profile_arc: profile_arc, path_arc: path_arc }
      else
        raw_path = sw['path_3d_mm']
        unless raw_path.is_a?(Array) && (2..128).cover?(raw_path.size)
          raise ArgumentError, 'path_3d_mm requires 2–128 3D points.'
        end
        path_pts = raw_path.map { |p| triple(p, positive: false) }
      end
      raise ArgumentError, 'Closed path requires at least 3 points.' if closed && path_pts.size < 3
      raise ArgumentError, 'Too many faces for one sweep. Raise curve_tolerance_mm.' if path_pts.size * profile.size > 20_000
      mat_spec = validate_material_spec(sw['material'], fallback_rgb: sw['rgb'])
      tag_name = sw['tag'] ? validate_visible_name(sw['tag'], label: 'tag') : nil

      {
        name: name, path_pts: path_pts, closed: closed, profile: profile, flat: flat, smooth: turn,
        rot_z: validate_rotation_z(sw['rotation_z_deg'] || 0),
        material: mat_spec, tag: tag_name
      }
    end

    preview = specs.map { |s| "#{s[:name]} • #{s[:profile].size}-pt profile along #{s[:path_pts].size}-pt#{s[:closed] ? ' closed' : ''} path" }.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    raise 'User declined in SketchUp.' unless confirm_edit("Run Follow Me sweeps#{parent_note} in #{model_name}?\n\n#{preview}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    created = []
    edit_operation(model, 'Follow Me Sweeps') do
      target_entities = resolve_parent_path_entities(model, path_segments)
      specs.each do |s|
        group = target_entities.add_group
        group.name = s[:name]

        curve_edge = nil
        if s[:flat]
          curve_edge = build_flat_sweep(group.entities, s[:flat])
          turn_about = Geom::Point3d.new(*s[:flat][:origin].map(&:mm))
        else
          turn_about = sweep_along_3d(group, s)
        end
        finish_surface(group.entities, s[:smooth], &curve_edge)
        orient_outwards(group)
        apply_3d_rotations(group, turn_about, [0.0, 0.0, s[:rot_z]]) unless s[:rot_z].zero?

        apply_material_spec(model, group, s[:material]) if s[:material]
        apply_tag(model, group, s[:tag]) if s[:tag]
        created << { 'id' => group.persistent_id.to_s, 'name' => s[:name] }.merge(quality_report(group))
      end
    end
    { 'created' => created, 'parent_path' => path_segments }
  end

  # Free 3D paths (handrails) use SketchUp Follow Me.
  def self.sweep_along_3d(group, s)
    pt3ds = s[:path_pts].map { |p| Geom::Point3d.new(*p.map(&:mm)) }
    pt3ds << pt3ds[0] if s[:closed] && pt3ds[0].distance(pt3ds[-1]) > 0.01.mm

    tangent = pt3ds[1] - pt3ds[0]
    raise "First path segment is too short for #{s[:name]}." if tangent.length < 0.1.mm
    tangent.normalize!

    if tangent.z.abs < 0.99
      up_vec = Geom::Vector3d.new(0, 0, 1)
      # Project Z_AXIS orthogonal to tangent
      dot_tz = tangent.dot(up_vec)
      up_vec = Geom::Vector3d.new(-tangent.x * dot_tz, -tangent.y * dot_tz, 1.0 - tangent.z * dot_tz).normalize
      right_vec = tangent.cross(up_vec).normalize
    else
      right_vec = Geom::Vector3d.new(1, 0, 0)
      up_vec = Geom::Vector3d.new(0, 1, 0)
    end

    origin_pt = pt3ds[0]
    prof_pts = s[:profile].map do |u, v|
      Geom::Point3d.new(
        origin_pt.x + right_vec.x * u.mm + up_vec.x * v.mm,
        origin_pt.y + right_vec.y * u.mm + up_vec.y * v.mm,
        origin_pt.z + right_vec.z * u.mm + up_vec.z * v.mm
      )
    end

    face = group.entities.add_face(prof_pts)
    raise "Could not build Follow Me profile face for #{s[:name]}." unless face

    path_edges = []
    (0...(pt3ds.size - 1)).each do |i|
      next if pt3ds[i].distance(pt3ds[i + 1]) < 0.1.mm
      e = group.entities.add_line(pt3ds[i], pt3ds[i + 1])
      path_edges << e if e
    end
    raise "Could not build Follow Me path for #{s[:name]}." if path_edges.empty?

    ok = face.followme(path_edges)
    raise "Follow Me failed for #{s[:name]}." unless ok

    # Remove stray path edges that are not bound to any face
    path_edges.each { |e| e.erase! if e.valid? && e.faces.empty? }
    origin_pt
  end

  def self.find_solid_instance(model, id_val, name_val)
    all = collect_instances_with_tr(model.entities).map { |ent, _| ent }
    if id_val
      found = all.find { |e| e.persistent_id.to_s == id_val.to_s }
      raise ArgumentError, "Solid entity ID not found: #{id_val}" unless found
      return found
    end
    if name_val
      tname = validate_visible_name(name_val, label: 'entity name')
      found = all.find { |e| e.name == tname }
      raise ArgumentError, "Solid entity name not found: #{tname}" unless found
      return found
    end
    raise ArgumentError, 'Provide target_id/target_name and tool_id/tool_name.'
  end

  def self.boolean_solid(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    ops = request.fetch('operations')
    raise ArgumentError, 'Provide 1–16 solid boolean operations.' unless ops.is_a?(Array) && (1..16).cover?(ops.size)

    validated = ops.map do |op|
      raise ArgumentError, 'Each boolean operation must be an object.' unless op.is_a?(Hash)

      kind = op.fetch('operation')
      unless %w[subtract trim union intersect].include?(kind)
        raise ArgumentError, "operation must be 'subtract', 'trim', 'union', or 'intersect'."
      end
      raise ArgumentError, 'Provide target_id or target_name.' unless op['target_id'] || op['target_name']
      raise ArgumentError, 'Provide tool_id or tool_name.' unless op['tool_id'] || op['tool_name']

      res_name = op['result_name'] ? validate_visible_name(op['result_name'], label: 'result_name') : nil
      {
        kind: kind,
        target_id: op['target_id'], target_name: op['target_name'],
        tool_id: op['tool_id'], tool_name: op['tool_name'],
        result_name: res_name
      }
    end

    preview = validated.map do |v|
      t = v[:target_name] || v[:target_id].to_s
      c = v[:tool_name] || v[:tool_id].to_s
      "#{v[:kind].upcase}: #{t} with #{c}"
    end.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Run Solid Boolean operations in #{model_name}?\n\n#{preview}", always_ask: true)

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    results = []
    model.start_operation('Solid Boolean', true)
    begin
      validated.each do |v|
        target_obj = find_solid_instance(model, v[:target_id], v[:target_name])
        tool_obj = find_solid_instance(model, v[:tool_id], v[:tool_name])
        raise ArgumentError, 'target and tool must be different solids.' if target_obj == tool_obj
        raise ArgumentError, "Target '#{target_obj.name}' is not a manifold solid." unless target_obj.manifold?
        raise ArgumentError, "Tool '#{tool_obj.name}' is not a manifold solid." unless tool_obj.manifold?
        unless target_obj.parent == tool_obj.parent
          raise ArgumentError, 'Target and tool solids must be in the same parent group/context for SketchUp Solid Tools.'
        end

        orig_name = v[:result_name] || target_obj.name
        orig_mat = target_obj.material
        orig_layer = target_obj.layer

        # Per SketchUp Ruby API (Trimble ruby-api-stubs):
        # tool.subtract(target) subtracts tool FROM target (erasing tool & original target).
        # tool.trim(target) trims target using tool (keeping tool, replacing target).
        result = case v[:kind]
                 when 'subtract'  then tool_obj.subtract(target_obj)
                 when 'trim'      then tool_obj.trim(target_obj)
                 when 'union'     then target_obj.union(tool_obj)
                 when 'intersect' then target_obj.intersect(tool_obj)
                 end
        raise "Solid #{v[:kind]} failed (ensure SketchUp Pro and overlapping manifold solids)." unless result && result.valid?

        result.name = orig_name unless orig_name.empty?
        result.material = orig_mat if orig_mat && result.material.nil?
        result.layer = orig_layer if orig_layer
        results << { 'id' => result.persistent_id.to_s, 'name' => result.name, 'is_solid' => result.manifold? }
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'results' => results }
  end

  def self.delete_entities(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    target_ids = request['target_ids']
    target_names = request['target_names']
    raise ArgumentError, 'Provide target_ids or target_names.' if target_ids.nil? && target_names.nil?

    id_set = target_ids ? target_ids.map(&:to_s) : []
    name_set = target_names ? target_names.map { |n| validate_visible_name(n, label: 'target_name') } : []
    raise ArgumentError, 'Provide 1–128 targets to delete.' unless (1..128).cover?(id_set.size + name_set.size)

    all_instances = collect_instances_with_tr(model.entities).map { |ent, _| ent }
    matched = all_instances.select do |e|
      id_set.include?(e.persistent_id.to_s) || (!e.name.empty? && name_set.include?(e.name))
    end
    raise ArgumentError, 'No matching entities found to delete.' if matched.empty?

    preview = matched.first(15).map { |e| "#{e.name.empty? ? e.definition.name : e.name} (id=#{e.persistent_id})" }
    preview << "... (+#{matched.size - 15} more)" if matched.size > 15
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Delete #{matched.size} entities in #{model_name}?\n\n#{preview.join("\n")}", always_ask: !run_made_all?(matched))

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    deleted_ids = []
    # With a group go the parts in it: once Undo brings them back they are the user's to keep.
    inside = @run_parts ? collect_instances_with_tr(matched.map { |e| e.definition.entities }.flat_map(&:to_a)).map { |e, _| e.persistent_id.to_s } : []
    model.start_operation('Delete Entities', true)
    begin
      matched.each do |e|
        next unless e.valid?
        deleted_ids << e.persistent_id.to_s
        e.erase!
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    @run_parts&.forget(deleted_ids + inside)
    { 'deleted_count' => deleted_ids.size, 'deleted_ids' => deleted_ids }
  end

  def self.safe_component_path(filename)
    unless filename.is_a?(String) && (1..128).cover?(filename.size) && !filename.match?(/[[:cntrl:]]/)
      raise ArgumentError, 'Component filename must be 1–128 visible characters.'
    end
    if filename.include?('/') || filename.include?('\\') || filename.include?('..') || File.basename(filename) != filename
      raise ArgumentError, 'file must be a plain .skp filename inside ~/.ai_sketch_bridge/components/.'
    end
    raise ArgumentError, 'Component file must end with .skp.' unless File.extname(filename).downcase == '.skp'

    path = File.join(COMPONENTS_DIR, filename)
    raise ArgumentError, "Component file not found in #{COMPONENTS_DIR}: #{filename}" unless File.file?(path)
    raise ArgumentError, 'Component symlinks are not allowed.' if File.symlink?(path)

    path
  end

  def self.place_component(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    placements = request.fetch('placements')
    raise ArgumentError, 'Provide 1–16 component placements.' unless placements.is_a?(Array) && (1..16).cover?(placements.size)

    specs = placements.map do |p|
      raise ArgumentError, 'Each placement must be an object.' unless p.is_a?(Hash)

      full_path = safe_component_path(p.fetch('file'))
      origin = triple(p.fetch('origin_mm'), positive: false)
      name = p['name'] ? validate_visible_name(p['name'], label: 'name') : nil
      rot3 = validate_rotate_3d(p['rotate_deg'], fallback_z: p['rotate_z_deg'])
      scale = validate_scale_triple(p['scale'])
      mirror = validate_mirror(p['mirror'])
      tag_name = p['tag'] ? validate_visible_name(p['tag'], label: 'tag') : nil
      { file: p['file'], path: full_path, origin: origin, name: name, rot3: rot3, scale: scale, mirror: mirror, tag: tag_name }
    end

    preview = specs.map { |s| "#{s[:name] || s[:file]} @ (#{s[:origin].join(', ')})" }.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    raise 'User declined in SketchUp.' unless confirm_edit("Place #{specs.size} library components#{parent_note} in #{model_name}?\n\n#{preview}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    created_ids = []
    loaded_defs = {}
    model.start_operation('Place Components', true)
    begin
      target_entities = resolve_parent_path_entities(model, path_segments)
      specs.each do |s|
        defn = loaded_defs[s[:path]] ||= model.definitions.load(s[:path])
        raise "Failed to load SketchUp component: #{s[:file]}" unless defn

        origin_pt = Geom::Point3d.new(*s[:origin].map(&:mm))
        inst = target_entities.add_instance(defn, Geom::Transformation.translation(origin_pt))
        inst.name = s[:name] if s[:name]
        if s[:scale]
          sx, sy, sz = s[:scale]
          inst.transform!(Geom::Transformation.scaling(origin_pt, sx, sy, sz))
        end
        apply_mirror_axis(inst, origin_pt, s[:mirror]) if s[:mirror]
        apply_3d_rotations(inst, origin_pt, s[:rot3]) if s[:rot3]
        apply_tag(model, inst, s[:tag]) if s[:tag]
        created_ids << inst.persistent_id.to_s
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'created' => created_ids, 'parent_path' => path_segments }
  end

  def self.create_curves(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    raw_curves = request.fetch('curves')
    raise ArgumentError, 'Provide 1–16 curves.' unless raw_curves.is_a?(Array) && (1..16).cover?(raw_curves.size)

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    specs = raw_curves.map do |c|
      raise ArgumentError, 'Each curve must be an object.' unless c.is_a?(Hash)

      name = validate_visible_name(c.fetch('name'), label: 'curve name')
      pts_raw = c.fetch('points_3d_mm')
      unless pts_raw.is_a?(Array) && (2..256).cover?(pts_raw.size)
        raise ArgumentError, "Curve '#{name}' needs 2–256 points_3d_mm."
      end
      pts = pts_raw.map { |p| triple(p, positive: false) }
      closed = !!c['closed']
      weld = c.key?('weld') ? !!c['weld'] : true
      tag_name = c['tag'] ? validate_visible_name(c['tag'], label: 'tag') : nil
      { name: name, pts: pts, closed: closed, weld: weld, tag: tag_name }
    end

    preview = specs.map { |s| "#{s[:name]} (#{s[:pts].size} pts#{s[:closed] ? ', closed' : ''})" }.join("\n")
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Create 3D guide curves in #{model_name}?\n\n#{preview}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    created_ids = []
    model.start_operation('Create 3D Curves', true)
    begin
      target_entities = resolve_parent_path_entities(model, path_segments)
      specs.each do |s|
        grp = target_entities.add_group
        grp.name = s[:name]
        pts3d = s[:pts].map { |x, y, z| Geom::Point3d.new(x.mm, y.mm, z.mm) }
        pts3d << pts3d.first if s[:closed] && pts3d.first.distance(pts3d.last) > 1e-4
        edges = s[:weld] ? grp.entities.add_curve(pts3d) : grp.entities.add_edges(pts3d)
        raise "Failed to create curve '#{s[:name]}'." unless edges && !edges.empty?

        apply_tag(model, grp, s[:tag]) if s[:tag]
        created_ids << grp.persistent_id.to_s
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    { 'created' => created_ids, 'parent_path' => path_segments }
  end
end
