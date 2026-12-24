require 'fileutils'

module AISketchBridge
  ROOT = File.join(Dir.home, '.ai_sketch_bridge') unless defined?(ROOT)
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[CAPTURES_DIR ALLOWED_CAPTURE_EXT SHARE_COPIES_FROM].each { |c| remove_const(c) if const_defined?(c, false) }
  CAPTURES_DIR = File.join(ROOT, 'captures')
  ALLOWED_CAPTURE_EXT = %w[.png .jpg .jpeg].freeze
  SHARE_COPIES_FROM = 4

  def self.round_pt_mm(pt)
    [pt.x.to_mm.round(1), pt.y.to_mm.round(1), pt.z.to_mm.round(1)]
  end

  def self.world_bounds_mm(entity, parent_tr = IDENTITY)
    bb = Geom::BoundingBox.new
    eb = entity.bounds
    (0..7).each { |i| bb.add(eb.corner(i).transform(parent_tr)) }
    min_mm = round_pt_mm(bb.min)
    max_mm = round_pt_mm(bb.max)
    size_mm = [
      (bb.max.x - bb.min.x).to_mm.round(1),
      (bb.max.y - bb.min.y).to_mm.round(1),
      (bb.max.z - bb.min.z).to_mm.round(1)
    ]
    { 'min' => min_mm, 'max' => max_mm, 'size' => size_mm }
  end

  def self.world_bounds_raw(entity, parent_tr = IDENTITY)
    bb = Geom::BoundingBox.new
    eb = entity.bounds
    (0..7).each { |i| bb.add(eb.corner(i).transform(parent_tr)) }
    bb
  end

  def self.entity_rotation_z_deg(tr)
    xaxis = tr.xaxis
    return 0.0 if Math.hypot(xaxis.x, xaxis.y) < 1e-6

    (Math.atan2(xaxis.y, xaxis.x) * 180.0 / Math::PI).round(2)
  end

  # Breadth-first, so every top-level instance (the ones list_entities returns) is found before any
  # nested one; depth-first used to spend the whole budget inside the first large group.
  def self.collect_instances_with_tr(entities, parent_tr = IDENTITY, max_nodes = 20_000, max_depth = 8)
    out = []
    level = [[entities, parent_tr]]
    deadline = Time.now.to_f + 2.5
    (0..max_depth).each do
      next_level = []
      level.each do |ents, tr|
        ents.each do |e|
          next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
          return out if out.size >= max_nodes || Time.now.to_f > deadline

          out << [e, tr]
          next_level << [e.definition.entities, tr * e.transformation]
        end
      end
      break if next_level.empty?

      level = next_level
    end
    out
  end

  def self.list_entities(model, request)
    limit = request['limit'] || 100
    unless limit.is_a?(Integer) && limit.between?(1, 200)
      raise ArgumentError, 'limit must be an integer between 1 and 200.'
    end
    name_filter = request['name_contains']
    if name_filter && !(name_filter.is_a?(String) && name_filter.size <= 64)
      raise ArgumentError, 'name_contains must be a string up to 64 characters.'
    end
    only_selected = request['only_selected'] == true

    pool = only_selected ? model.selection.to_a : model.entities.to_a
    instances = pool.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }

    if name_filter && !name_filter.empty?
      needle = name_filter.downcase
      instances = instances.select do |e|
        e.name.downcase.include?(needle) || e.definition.name.downcase.include?(needle)
      end
    end

    summary_groups = instances.group_by do |e|
      b = world_bounds_mm(e)
      approx = b['size'].map { |v| (v / 10.0).round * 10 }
      [e.class.name.split('::').last, e.definition.name, e.material ? e.material.name : nil, approx]
    end
    summary = summary_groups.map do |(klass, def_name, mat_name, approx), list|
      {
        'count' => list.size,
        'type' => klass,
        'definition' => def_name,
        'material' => mat_name,
        'approx_size_mm' => approx,
        'sample_ids' => list.first(8).map { |e| e.persistent_id.to_s }
      }
    end.sort_by { |s| -s['count'] }.first(40)

    items = instances.first(limit).map do |e|
      {
        'id' => e.persistent_id.to_s,
        'type' => e.class.name.split('::').last,
        'name' => e.name,
        'definition' => e.definition.name,
        'tag' => e.layer ? e.layer.name : nil,
        'material' => e.material ? e.material.name : nil,
        'bounds_mm' => world_bounds_mm(e)
      }
    end

    {
      'total_count' => instances.size,
      'returned_count' => items.size,
      'summary' => summary,
      'entities' => items
    }
  end

  def self.scan_entity_geometry(ent, cur_tr, depth, mats, h_levels, v_faces, children, budget = nil)
    budget ||= { faces: 0, nodes: 0, max_faces: 4000, max_nodes: 400, deadline: Time.now.to_f + 3.0, truncated: false }
    budget[:nodes] += 1
    if budget[:nodes] > budget[:max_nodes] || Time.now.to_f >= budget[:deadline]
      budget[:truncated] = true
      return
    end

    mats[ent.material.name] = ent.material if ent.material
    sub_instances = []
    ent.definition.entities.each do |sub|
      if sub.is_a?(Sketchup::Group) || sub.is_a?(Sketchup::ComponentInstance)
        if depth == 0 && children.size < 32
          children << {
            'id' => sub.persistent_id.to_s,
            'type' => sub.class.name.split('::').last,
            'name' => sub.name,
            'definition' => sub.definition.name,
            'tag' => sub.layer ? sub.layer.name : nil,
            'material' => sub.material ? sub.material.name : nil,
            'bounds_mm' => world_bounds_mm(sub, cur_tr)
          }
        end
        sub_instances << sub
      elsif sub.is_a?(Sketchup::Face)
        if budget[:faces] >= budget[:max_faces] || Time.now.to_f >= budget[:deadline]
          budget[:truncated] = true
          next
        end
        budget[:faces] += 1
        mats[sub.material.name] = sub.material if sub.material
        mats[sub.back_material.name] = sub.back_material if sub.back_material
        n = sub.normal.transform(cur_tr)
        next if n.length < 1e-6

        unit_n = n.normalize
        pts = sub.outer_loop.vertices.map { |v| v.position.transform(cur_tr) }
        next if pts.empty?

        if unit_n.z.abs > 0.98
          h_levels << pts[0].z.to_mm.round(1)
        elsif unit_n.z.abs < 0.08
          zs = pts.map { |p| p.z.to_mm }
          z_min = zs.min.round(1)
          z_max = zs.max.round(1)
          height_mm = (z_max - z_min).round(1)
          next if height_mm < 50.0

          # Project vertices onto horizontal tangent direction perpendicular to normal
          tx = -unit_n.y
          ty = unit_n.x
          tlen = Math.hypot(tx, ty)
          next if tlen < 1e-6
          tx /= tlen
          ty /= tlen
          proj = pts.map { |p| [p.x.to_mm * tx + p.y.to_mm * ty, p] }
          p_start = proj.min_by { |v, _| v }[1]
          p_end = proj.max_by { |v, _| v }[1]
          width_mm = Math.hypot(p_end.x.to_mm - p_start.x.to_mm, p_end.y.to_mm - p_start.y.to_mm).round(1)
          next if width_mm < 50.0

          area_m2 = ((width_mm * height_mm) / 1_000_000.0).round(2)
          angle_deg = (Math.atan2(p_end.y.to_mm - p_start.y.to_mm, p_end.x.to_mm - p_start.x.to_mm) * 180.0 / Math::PI).round(2)
          v_faces << {
            'normal' => [unit_n.x.round(3), unit_n.y.round(3)],
            'edge_angle_deg' => angle_deg,
            'edge_start_mm' => [p_start.x.to_mm.round(1), p_start.y.to_mm.round(1)],
            'edge_end_mm' => [p_end.x.to_mm.round(1), p_end.y.to_mm.round(1)],
            'width_mm' => width_mm,
            'z_min_mm' => z_min,
            'z_max_mm' => z_max,
            'area_m2' => area_m2
          }
        end
      end
    end

    return unless depth < 4

    sub_instances.each do |sub|
      break if budget[:truncated]

      scan_entity_geometry(sub, cur_tr * sub.transformation, depth + 1, mats, h_levels, v_faces, children, budget)
    end
  end

  # A straight wall also reports its length, height and openings, the numbers edit_openings takes.
  def self.wall_note(ent, parent_tr)
    wall = read_wall(ent, parent_tr)
    wall ? { 'wall' => wall_summary(wall) } : {}
  rescue StandardError
    {}
  end

  def self.inspect_entities(model, request)
    target_ids = request['target_ids']
    targets = []
    if target_ids
      unless target_ids.is_a?(Array) && (1..12).cover?(target_ids.size)
        raise ArgumentError, 'Provide 1–12 target_ids.'
      end
      all_pairs = collect_instances_with_tr(model.entities)
      by_id = {}
      all_pairs.each { |ent, ptr| by_id[ent.persistent_id.to_s] = [ent, ptr] }
      target_ids.each do |tid|
        pair = by_id[tid.to_s]
        raise ArgumentError, "Entity ID not found: #{tid}" unless pair
        targets << pair
      end
    else
      sel = model.selection.select { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
      raise ArgumentError, 'Select at least one Group or ComponentInstance, or provide target_ids.' if sel.empty?
      sel.first(8).each { |e| targets << [e, IDENTITY] }
    end

    inspected = targets.map do |ent, parent_tr|
      world_tr = parent_tr * ent.transformation
      mats = {}
      h_levels = []
      v_faces = []
      children = []
      budget = { faces: 0, nodes: 0, max_faces: 4000, max_nodes: 400, deadline: Time.now.to_f + 3.0, truncated: false }
      scan_entity_geometry(ent, world_tr, 0, mats, h_levels, v_faces, children, budget)

      mat_list = mats.values.first(32).map do |m|
        c = m.color
        info = {
          'name' => m.name,
          'has_texture' => !m.texture.nil?,
          'rgb' => c ? [c.red, c.green, c.blue] : nil
        }
        if m.texture
          info['texture_file'] = File.basename(m.texture.filename)
          info['texture_size_mm'] = [m.texture.width.to_mm.round(1), m.texture.height.to_mm.round(1)]
        end
        info
      end

      # Deduplicate similar vertical faces and keep the largest 24
      dedup_v = v_faces.sort_by { |f| -f['area_m2'] }.uniq do |f|
        [f['normal'], f['edge_start_mm'], f['edge_end_mm'], f['z_min_mm'], f['z_max_mm']]
      end.first(24)

      {
        'id' => ent.persistent_id.to_s,
        'type' => ent.class.name.split('::').last,
        'name' => ent.name,
        'definition' => ent.definition.name,
        'tag' => ent.layer ? ent.layer.name : nil,
        'material' => ent.material ? ent.material.name : nil,
        'bounds_mm' => world_bounds_mm(ent, parent_tr),
        'origin_mm' => round_pt_mm(world_tr.origin),
        'rotation_z_deg' => entity_rotation_z_deg(world_tr),
        'materials' => mat_list,
        'children_count' => ent.definition.entities.count { |s| s.is_a?(Sketchup::Group) || s.is_a?(Sketchup::ComponentInstance) },
        'children' => children,
        'horizontal_levels_mm' => h_levels.uniq.sort.first(32),
        'vertical_faces' => dedup_v,
        'scanned_faces' => budget[:faces],
        'truncated' => budget[:truncated]
      }.merge(wall_note(ent, parent_tr))
    end

    { 'inspected' => inspected }
  end

  def self.capture_view(model, request)
    return capture_views(model, request) if request.key?('views')

    width = request['width'] || 1280
    height = request['height'] || 720
    unless width.is_a?(Integer) && width.between?(320, 1920) && height.is_a?(Integer) && height.between?(240, 1080)
      raise ArgumentError, 'width must be 320–1920 and height must be 240–1080.'
    end

    filename = request['filename'] || "view_#{Time.now.strftime('%Y%m%d_%H%M%S')}.png"
    unless filename.is_a?(String) && (1..128).cover?(filename.size) && !filename.match?(/[[:cntrl:]]/)
      raise ArgumentError, 'Invalid capture filename.'
    end
    if filename.include?('/') || filename.include?('\\') || filename.include?('..') || File.basename(filename) != filename
      raise ArgumentError, 'filename must be a plain filename inside ~/.ai_sketch_bridge/captures/.'
    end
    ext = File.extname(filename).downcase
    unless ALLOWED_CAPTURE_EXT.include?(ext)
      raise ArgumentError, 'Capture filename must end with .png or .jpg.'
    end

    FileUtils.mkdir_p(CAPTURES_DIR, :mode => 0700)
    out_path = File.join(CAPTURES_DIR, filename)
    raise ArgumentError, 'Capture symlinks are not allowed.' if File.exist?(out_path) && File.symlink?(out_path)

    view = model.active_view
    zoom_ids = request['zoom_to_ids']
    saved_camera = nil
    if zoom_ids
      unless zoom_ids.is_a?(Array) && (1..64).cover?(zoom_ids.size)
        raise ArgumentError, 'zoom_to_ids must contain 1–64 entity IDs.'
      end
      id_set = zoom_ids.map(&:to_s)
      matched = model.entities.select { |e| id_set.include?(e.persistent_id.to_s) }
      if !matched.empty?
        saved_camera = view.camera.clone
        view.zoom(matched)
      end
    end

    begin
      ok = view.write_image(
        filename: out_path,
        width: width,
        height: height,
        antialias: true,
        compression: 0.9
      )
      raise 'SketchUp failed to export viewport image.' unless ok
    ensure
      view.camera = saved_camera if saved_camera
    end

    { 'path' => out_path, 'width' => width, 'height' => height }
  end

  def self.validate_rotation_z(value)
    return nil if value.nil?
    unless value.is_a?(Numeric) && value.finite? && value.between?(-360.0, 360.0)
      raise ArgumentError, 'rotation_z_deg must be a finite number between -360 and 360.'
    end
    value.to_f
  end

  def self.validate_scale_triple(value)
    return nil if value.nil?
    unless value.is_a?(Array) && value.size == 3 && value.all? { |n| n.is_a?(Numeric) && n.finite? && n.between?(0.01, 100.0) }
      raise ArgumentError, 'scale must be three positive numbers [sx, sy, sz] between 0.01 and 100.'
    end
    value.map(&:to_f)
  end

  def self.transform_entities(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    ops = request.fetch('operations')
    raise ArgumentError, 'Provide 1–32 transform operations.' unless ops.is_a?(Array) && (1..32).cover?(ops.size)

    all_instances = collect_instances_with_tr(model.entities).map { |ent, _| ent }
    by_id = {}
    by_name = Hash.new { |h, k| h[k] = [] }
    all_instances.each do |e|
      by_id[e.persistent_id.to_s] = e
      by_name[e.name] << e unless e.name.empty?
    end

    resolved = ops.map do |op|
      raise ArgumentError, 'Each operation must be an object.' unless op.is_a?(Hash)

      targets = []
      if op['target_id']
        e = by_id[op['target_id'].to_s]
        raise ArgumentError, "Entity ID not found: #{op['target_id']}" unless e
        targets << e
      elsif op['target_name']
        tname = validate_visible_name(op['target_name'], label: 'target_name')
        matches = by_name[tname]
        raise ArgumentError, "Entity name not found: #{tname}" if matches.empty?
        targets.concat(matches)
      else
        raise ArgumentError, 'Each operation requires target_id or target_name.'
      end

      translate = op['translate_mm'] ? triple(op['translate_mm'], positive: false) : nil
      rot3 = validate_rotate_3d(op['rotate_deg'], fallback_z: op['rotate_z_deg'])
      scale = validate_scale_triple(op['scale'])
      mirror = validate_mirror(op['mirror'])
      pivot = op['pivot_mm'] ? triple(op['pivot_mm'], positive: false) : nil
      if translate.nil? && rot3.nil? && scale.nil? && mirror.nil?
        raise ArgumentError, 'Provide at least one of translate_mm, rotate_deg/rotate_z_deg, mirror, or scale.'
      end
      { targets: targets, translate: translate, rot3: rot3, scale: scale, mirror: mirror, pivot: pivot,
        label: op['target_name'] || op['target_id'].to_s }
    end

    preview = resolved.take(15).map do |r|
      parts = []
      parts << "move(#{r[:translate].join(',')})" if r[:translate]
      parts << "rot(#{r[:rot3].join(',')}°)" if r[:rot3]
      parts << "mirror(#{r[:mirror]})" if r[:mirror]
      parts << "scale(#{r[:scale].join(',')})" if r[:scale]
      "#{r[:label]}: #{parts.join(', ')}"
    end
    preview << "... (+#{resolved.size - 15} more)" if resolved.size > 15
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Transform entities in #{model_name}?\n\n#{preview.join("\n")}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    updated = []
    model.start_operation('Transform Entities', true)
    begin
      resolved.each do |r|
        r[:targets].each do |e|
          bb = e.bounds
          pivot_pt = r[:pivot] ? Geom::Point3d.new(*r[:pivot].map(&:mm)) : bb.center
          if r[:scale]
            sx, sy, sz = r[:scale]
            e.transform!(Geom::Transformation.scaling(pivot_pt, sx, sy, sz))
          end
          apply_mirror_axis(e, pivot_pt, r[:mirror]) if r[:mirror]
          apply_3d_rotations(e, pivot_pt, r[:rot3]) if r[:rot3]
          if r[:translate]
            vec = Geom::Vector3d.new(*r[:translate].map(&:mm))
            e.transform!(Geom::Transformation.translation(vec))
          end
          updated << e.persistent_id.to_s
        end
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'updated_count' => updated.size, 'updated_ids' => updated }
  end

  def self.single_part?(entity)
    entity.definition.entities.none? { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
  end

  # A component with the same mesh as the group. The group itself is left alone.
  def self.shared_definition(model, entities, group)
    copy = entities.add_instance(group.definition, IDENTITY)
    copy.make_unique
    instance = copy.to_component
    definition = instance.definition
    label = group.name.empty? ? 'Part' : group.name
    definition.name = model.definitions.unique_name(label)
    instance.erase!
    definition
  end

  def self.clone_entities(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    clones = request.fetch('clones')
    raise ArgumentError, 'Provide 1–32 clone items.' unless clones.is_a?(Array) && (1..32).cover?(clones.size)

    all_pairs = collect_instances_with_tr(model.entities)
    by_id = {}
    by_name = {}
    all_pairs.each do |ent, ptr|
      by_id[ent.persistent_id.to_s] = [ent, ptr]
      by_name[ent.name] ||= [ent, ptr] unless ent.name.empty?
      by_name[ent.definition.name] ||= [ent, ptr] unless ent.definition.name.empty?
    end

    total_instances = 0
    resolved = clones.map do |item|
      raise ArgumentError, 'Each clone item must be an object.' unless item.is_a?(Hash)

      pair = nil
      if item['source_id']
        pair = by_id[item['source_id'].to_s]
        raise ArgumentError, "Source entity ID not found: #{item['source_id']}" unless pair
      elsif item['source_name']
        sname = validate_visible_name(item['source_name'], label: 'source_name')
        pair = by_name[sname]
        raise ArgumentError, "Source entity name not found: #{sname}" unless pair
      else
        raise ArgumentError, 'Each clone requires source_id or source_name.'
      end

      new_name = item['name'] ? validate_visible_name(item['name'], label: 'name') : nil
      translate = item['translate_mm'] ? triple(item['translate_mm'], positive: false) : nil
      place_min = item['place_min_mm'] ? triple(item['place_min_mm'], positive: false) : nil
      rot3 = validate_rotate_3d(item['rotate_deg'], fallback_z: item['rotate_z_deg'])
      scale = validate_scale_triple(item['scale'])
      mirror = validate_mirror(item['mirror'])
      mat_spec = validate_material_spec(item['material'], fallback_rgb: item['rgb'])
      tag_name = item['tag'] ? validate_visible_name(item['tag'], label: 'tag') : nil

      arr_spec = nil
      if item['linear_array']
        la = item['linear_array']
        raise ArgumentError, 'linear_array must be an object.' unless la.is_a?(Hash)
        cnt = la.fetch('count')
        raise ArgumentError, 'linear_array.count must be an integer 2–64.' unless cnt.is_a?(Integer) && cnt.between?(2, 64)
        step = triple(la.fetch('step_mm'), positive: false)
        step_rot_z = validate_rotation_z(la['step_rotate_z_deg']) || 0.0
        arr_spec = { count: cnt, step: step, step_rot_z: step_rot_z }
        total_instances += cnt
      else
        total_instances += 1
      end
      raise ArgumentError, 'Total cloned instances per call cannot exceed 500.' if total_instances > 500

      {
        source: pair[0], parent_tr: pair[1], name: new_name,
        translate: translate, place_min: place_min, rot3: rot3, scale: scale, mirror: mirror,
        mat_spec: mat_spec, tag: tag_name, array: arr_spec
      }
    end

    preview = resolved.take(15).map do |r|
      src_label = r[:source].name.empty? ? r[:source].definition.name : r[:source].name
      dst_label = r[:name] || "#{src_label}_copy"
      loc = r[:place_min] ? "@min(#{r[:place_min].join(',')})" : (r[:translate] ? "+(#{r[:translate].join(',')})" : 'in-place')
      arr_note = r[:array] ? " x#{r[:array][:count]} step(#{r[:array][:step].join(',')})" : ''
      "#{dst_label} <- #{src_label} #{loc}#{arr_note}"
    end
    preview << "... (+#{resolved.size - 15} more)" if resolved.size > 15
    model_name = model.title.empty? ? 'Untitled' : model.title
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    raise 'User declined in SketchUp.' unless confirm_edit("Clone #{total_instances} instances#{parent_note} in #{model_name}?\n\n#{preview.join("\n")}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    created_ids = []
    model.start_operation('Clone Entities', true)
    begin
      target_entities = resolve_parent_path_entities(model, path_segments)
      copies = Hash.new(0)
      resolved.each { |r| copies[r[:source].persistent_id] += r[:array] ? r[:array][:count] : 1 }
      shared = {}
      resolved.each do |r|
        count = r[:array] ? r[:array][:count] : 1
        source = r[:source]
        # SketchUp gives a group its own full mesh as soon as it is named. Many copies of one part
        # (balusters, fins) become instances of one component instead. Modules with parts inside
        # stay groups, so one storey can still be changed without changing the others.
        repeated = source.is_a?(Sketchup::Group) && copies[source.persistent_id] >= SHARE_COPIES_FROM && single_part?(source)
        count.times do |idx|
          world_tr = r[:parent_tr] * source.transformation
          inst = if repeated
                   shared[source.persistent_id] ||= shared_definition(model, target_entities, source)
                   target_entities.add_instance(shared[source.persistent_id], world_tr)
                 else
                   target_entities.add_instance(source.definition, world_tr)
                 end
          inst.material = r[:source].material if r[:source].material
          inst.layer = r[:source].layer if r[:source].layer
          if r[:name]
            inst.name = count > 1 ? "#{r[:name]}_#{idx + 1}" : r[:name]
          end

          bb = inst.bounds
          pivot_pt = bb.center
          if r[:scale]
            sx, sy, sz = r[:scale]
            inst.transform!(Geom::Transformation.scaling(pivot_pt, sx, sy, sz))
          end
          apply_mirror_axis(inst, pivot_pt, r[:mirror]) if r[:mirror]
          apply_3d_rotations(inst, pivot_pt, r[:rot3]) if r[:rot3]
          if r[:array] && idx > 0 && r[:array][:step_rot_z].abs > 1e-6
            inst.transform!(Geom::Transformation.rotation(pivot_pt, Z_AXIS, (r[:array][:step_rot_z] * idx).degrees))
          end
          if r[:place_min]
            cur_min = inst.bounds.min
            target_min = Geom::Point3d.new(*r[:place_min].map(&:mm))
            inst.transform!(Geom::Transformation.translation(target_min - cur_min))
          elsif r[:translate]
            vec = Geom::Vector3d.new(*r[:translate].map(&:mm))
            inst.transform!(Geom::Transformation.translation(vec))
          end
          if r[:array] && idx > 0
            sx_m, sy_m, sz_m = r[:array][:step]
            step_vec = Geom::Vector3d.new((sx_m * idx).mm, (sy_m * idx).mm, (sz_m * idx).mm)
            inst.transform!(Geom::Transformation.translation(step_vec))
          end
          apply_material_spec(model, inst, r[:mat_spec]) if r[:mat_spec]
          apply_tag(model, inst, r[:tag]) if r[:tag]
          created_ids << inst.persistent_id.to_s
        end
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    { 'created' => created_ids, 'parent_path' => path_segments }
  end

  def self.list_extensions
    exts = []
    Sketchup.extensions.each do |ext|
      desc = ext.respond_to?(:description) ? ext.description.to_s.strip : ''
      desc = desc[0, 157] + '...' if desc.length > 160
      exts << {
        'name' => ext.name.to_s,
        'version' => ext.respond_to?(:version) ? ext.version.to_s : '',
        'creator' => ext.respond_to?(:creator) ? ext.creator.to_s : '',
        'loaded' => ext.respond_to?(:loaded?) ? !!ext.loaded? : false,
        'load_on_start' => ext.respond_to?(:load_on_start?) ? !!ext.load_on_start? : false,
        'description' => desc
      }
    end
    exts.sort_by! { |e| e['name'].downcase }
    { 'count' => exts.size, 'extensions' => exts }
  end

  def self.select_entities(model, request)
    clear_first = request.key?('clear') ? !!request['clear'] : true
    target_ids = request['target_ids']
    target_names = request['target_names']
    if target_ids && (!target_ids.is_a?(Array) || target_ids.size > 128)
      raise ArgumentError, 'target_ids must be an array of at most 128 IDs.'
    end
    if target_names && (!target_names.is_a?(Array) || target_names.size > 128)
      raise ArgumentError, 'target_names must be an array of at most 128 names.'
    end

    id_set = target_ids ? target_ids.map(&:to_s) : []
    name_set = target_names ? target_names.map(&:to_s) : []

    matched = []
    if !id_set.empty? || !name_set.empty?
      all_pairs = collect_instances_with_tr(model.entities)
      all_pairs.each do |ent, _ptr|
        if id_set.include?(ent.persistent_id.to_s) || (!ent.name.to_s.empty? && name_set.include?(ent.name.to_s))
          matched << ent
        end
      end
    end

    model.selection.clear if clear_first
    matched.each { |ent| model.selection.add(ent) if ent.valid? }

    selected_ids = model.selection.map { |e| e.respond_to?(:persistent_id) ? e.persistent_id.to_s : e.entityID.to_s }.first(128)
    {
      'selected_count' => model.selection.length,
      'matched_count' => matched.size,
      'selected_ids' => selected_ids
    }
  end
end
