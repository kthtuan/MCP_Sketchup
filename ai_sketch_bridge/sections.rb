module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[SECTION_DICT SECTION_TAG_PREFIX SECTION_FACE_OFFSET_MM KEY_PREFIXES KEY_SEPARATOR].each { |c| remove_const(c) if const_defined?(c, false) }
  # Drawings for LayOut: model checks, section planes with scenes, cut faces that carry the
  # material of each m_* tag, and a KEY board of the material tags in use.
  SECTION_DICT = 'ai_sketch_bridge'
  SECTION_TAG_PREFIX = 'SF-'
  SECTION_FACE_OFFSET_MM = 0.5
  KEY_PREFIXES = %w[m_ face_ edge_].freeze
  KEY_SEPARATOR = ' · '

  # Leaf parts with faces, their world transformation and the instances above them.
  def self.document_parts(model, budget: 6000)
    out = []
    walk = lambda do |entities, tr, chain, depth|
      entities.each do |e|
        next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        next if e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'key_board')
        raise ArgumentError, 'Model is too large to check at once.' if out.size >= budget

        world = tr * e.transformation
        here = chain + [e]
        ents = e.definition.entities
        nested = ents.any? { |c| c.is_a?(Sketchup::Group) || c.is_a?(Sketchup::ComponentInstance) }
        walk.call(ents, world, here, depth + 1) if nested && depth < 12
        next unless ents.any? { |c| c.is_a?(Sketchup::Face) }

        out << { entity: e, tr: world, chain: here, nested: nested }
      end
    end
    walk.call(model.entities, IDENTITY, [], 0)
    out
  end

  # A plain rectangular block: six faces, each facing along one of its own axes.
  def self.box_part?(ents)
    faces = ents.grep(Sketchup::Face)
    faces.size == 6 && faces.all? { |f| n = f.normal; [n.x.abs, n.y.abs, n.z.abs].max > 0.9999 }
  end

  # Not an error: tells the AI when nearly everything is a box, which in a model built from a photo
  # usually means folded, angled or curved parts were simplified.
  def self.shape_mix(total, boxes)
    share = total.zero? ? 0 : (100.0 * boxes / total).round
    out = { 'parts' => total, 'plain_boxes' => boxes, 'box_share_percent' => share }
    if total >= 20 && share >= 90
      out['note'] = "#{share}% of parts are plain boxes. If the model was built from a photo or render, compare it with the image " \
                    'and rebuild folded, angled, curved or framed parts with create_extrusions or extrude_svg.'
    end
    out
  end

  def self.part_path(part)
    part[:chain].map { |e| e.name.empty? ? e.definition.name : e.name }.join(' / ')
  end

  def self.part_label(part)
    e = part[:entity]
    { 'id' => e.persistent_id.to_s, 'path' => part_path(part), 'tag' => e.layer.name }
  end

  def self.untagged?(model, part)
    part[:chain].all? { |e| e.layer.nil? || e.layer == model.layers[0] }
  end

  def self.mirrored?(tr)
    tr.xaxis.cross(tr.yaxis).dot(tr.zaxis).negative?
  end

  # ---------------------------------------------------------------- check_model
  def self.check_model(model, request)
    limit = request['limit'] || 50
    raise ArgumentError, 'limit must be an integer between 1 and 200.' unless limit.is_a?(Integer) && limit.between?(1, 200)

    started = Time.now.to_f
    parts = document_parts(model)
    found = Hash.new { |h, k| h[k] = [] }
    edges_checked = 0
    boxes = 0
    parts.each do |part|
      e = part[:entity]
      ents = e.definition.entities
      boxes += 1 if !part[:nested] && box_part?(ents)
      if part[:nested]
        found['faces_beside_groups'] << part
      elsif !e.manifold?
        found['not_solid'] << part
      else
        volume = signed_volume(ents)
        volume = -volume if mirrored?(part[:tr])
        found['inside_out'] << part if volume.negative?
      end
      found['untagged'] << part if untagged?(model, part)
      next if edges_checked > 200_000

      edges = ents.grep(Sketchup::Edge)
      edges_checked += edges.size
      split = edges.count { |edge| coplanar_edge?(edge) }
      found['flat_split_edges'] << part.merge(count: split) if split.positive?
    end
    loose = model.entities.count { |c| c.is_a?(Sketchup::Face) || c.is_a?(Sketchup::Edge) }
    check_opening_units(model, parts).each { |k, rows| found[k] = rows }
    check_structure(model, parts).each { |k, rows| found[k] = rows }
    solids = joint_solids(model, parts)
    check_contacts(model, parts, solids).each { |k, rows| found[k] = rows }
    joint_rows, joint_meta = check_joints(parts, solids)
    joint_rows.each { |k, rows| found[k] = rows }

    report = {}
    (%w[not_solid inside_out untagged faces_beside_groups flat_split_edges] + ASSEMBLY_ISSUES).each do |key|
      rows = found[key]
      report[key] = {
        'count' => rows.size,
        'sample' => rows.first(limit).map do |p|
          if key == 'flat_split_edges' then part_label(p).merge('edges' => p[:count])
          elsif ASSEMBLY_ISSUES.include?(key) then assembly_label(p)
          else part_label(p)
          end
        end
      }
    end
    size_checks = Project.size_checks(model)
    size_fails = size_checks.count { |c| c['status'] == 'fail' }
    plan = PlanCheck.check(model)
    off_plan = plan ? plan['fail_count'] + plan['missing_count'] : 0
    {
      'parts_checked' => parts.size,
      'loose_geometry_at_root' => loose,
      'issues' => report,
      'clean' => report.values.all? { |r| r['count'].zero? } && loose.zero? && size_fails.zero? && off_plan.zero?,
      'size_checks' => size_checks,
      'plan_check' => plan,
      'shapes' => shape_mix(parts.count { |p| !p[:nested] }, boxes),
      'joints' => joint_meta,
      'note' => 'not_solid: open or non-manifold parts (cut faces skip them). inside_out: a closed part whose faces point inwards. ' \
                'untagged: neither the part nor any group above it has a tag. faces_beside_groups: faces loose next to nested groups. ' \
                'flat_split_edges: edges that only split a flat face. ' \
                'Doors and windows (found by A-DOOR/A-WINDOW tags and Frame/Mullion/Transom/Glass names): ' \
                'bar_outside_frame_depth and glass_outside_frame_depth: a bar or pane not inside the depth of its frame; ' \
                'bar_past_frame: a bar running beyond its frame; opening_part_without_frame: a bar with no frame around it. ' \
                'Rebuild square-headed doors and windows with plan_door_window and arched ones with plan_arch_opening instead of placing bars by hand; parts inside a leaf are not measured. ' \
                'molding_inside_wall_or_opening: a moulding or casing grouped inside a wall, door or window; keep it a group of its own. ' \
                'unnamed_top_level: a top-level group with no name. ' \
                'size_checks: the approved sizes kept by save_project locked_sizes, measured again (pass, fail, unverified with a reason). ' \
                'plan_check: every wall, column and opening built with create_walls, compared with the plan it was built from (null when there is none); a change the user wants goes through edit_openings or create_walls, which update the plan. moved_as_a_whole and deleted_as_a_whole name a house that was moved or removed as one: no fault, but tell the user. ' \
                'gap_below and gap_above: a column or wall that stops 1–300 mm short of the part below or above it, measured on its faces. ' \
                'Joints, measured on real faces with a 5 mm tolerance (distance_mm is the measured gap; other is the part it was measured to): ' \
                'baluster_top_off_rail and baluster_foot_off_floor: a tall thin railing post whose top does not touch a handrail or whose foot does not stand on a tread or slab; ' \
                'parts_gap: two neighbouring parts whose faces face each other 5–50 mm apart; ' \
                'hanging_part: a part with nothing under or beside it within 300 mm (parts on the lowest level are skipped); ' \
                'fill_not_touching_container: soil, sand or water whose sides do not all touch their container; ' \
                'railing_without_floor: a railing or handrail with no floor, tread or slab within 1200 mm under it; ' \
                'bar_end_open: the end of a bar (mullion, transom, rail, beam, truss member) that touches the next part at one spot and stands open at another, or stops 5–30 mm short of it; ' \
                'wall_top_open: a wall top that touches a stair or roof at one spot and stands open beside it. Fix both with fit_to_part, which cuts or lengthens the end along the surface it meets. ' \
                'Plants are left out of the joint checks, and doors and windows are only checked for bar_end_open. joints.stopped_early: the time limit was reached and later checks were skipped; ' \
                'joints.approx_parts: parts with too many faces, measured by their box. Fix stair and railing joints by rebuilding with plan_stair or plan_stair_lines.',
      'seconds' => (Time.now.to_f - started).round(2)
    }
  end

  # ---------------------------------------------------------------- sections
  def self.find_section(model, request)
    if request['section_id']
      id = request['section_id'].to_s
      sp = model.entities.grep(Sketchup::SectionPlane).find { |s| s.persistent_id.to_s == id }
      raise ArgumentError, "Section plane not found at model root: #{id}" unless sp

      return sp
    end
    name = validate_visible_name(request.fetch('name') { raise ArgumentError, 'Give name or section_id.' }, label: 'Section name')
    sp = model.entities.grep(Sketchup::SectionPlane).find { |s| s.name == name }
    raise ArgumentError, "No section plane named '#{name}' at model root." unless sp

    sp
  end

  def self.section_tag(model, name)
    tag_name = "#{SECTION_TAG_PREFIX}#{name}"[0, 64]
    layer = model.layers[tag_name] || model.layers.add(tag_name)
    folder, = find_or_create_tag_folder(model.layers, 'Section faces')
    folder.add_layer(layer) if folder && layer.folder != folder
    layer
  end

  # Material key of a part: the nearest m_* tag on the part or a group above it. A part without one
  # is keyed by its building tag (A-WALL, S-SLAB…) and its material, joined by KEY_SEPARATOR, so the
  # Section Hatch panel can set a hatch for each; a part with only a material keeps the material name.
  def self.cut_material_key(part)
    tagged = part[:chain].reverse.find { |e| e.layer && e.layer.name.start_with?('m_') }
    return tagged.layer.name if tagged

    holder = part[:chain].reverse.find(&:material)
    key = [part_building_tag(part), holder ? holder.material.name : nil].compact.join(KEY_SEPARATOR)
    key.empty? ? nil : key[0, 64]
  end

  # Nearest tag on the part or a group above it that is not Untagged, an m_* tag or a section-face tag.
  def self.part_building_tag(part)
    holder = part[:chain].reverse.find do |e|
      l = e.layer
      l && l != e.model.layers[0] && !l.name.start_with?('m_') && !l.name.start_with?(SECTION_TAG_PREFIX)
    end
    holder ? holder.layer.name : nil
  end

  # The SketchUp material behind a key: the key itself, or the part after KEY_SEPARATOR.
  def self.key_material_name(model, key)
    return nil unless key

    k = key.to_s
    return k if model.materials[k]

    i = k.index(KEY_SEPARATOR)
    name = i ? k[(i + KEY_SEPARATOR.size)..-1] : nil
    name && model.materials[name] ? name : nil
  end

  # Every key the cut faces of these sections are grouped by, with the tag and material behind it
  # and how many parts it covers, as the Section Hatch panel lists them. Uses the same parts as
  # build_section_faces: visible, closed solids that cross the plane.
  def self.section_cut_keys(model, sections)
    out = {}
    return out if sections.empty?

    parts = document_parts(model).reject { |p| p[:nested] }
    solid = {}
    sections.each do |sp|
      origin, normal = plane_of(sp)
      hidden = Array(sp.get_attribute(SECTION_DICT, 'hide_tags')).map { |n| model.layers[n] }.compact
      parts.each do |p|
        next unless cut_visible?(p, hidden) && straddles?(p, origin, normal)
        next unless solid.fetch(p[:entity]) { solid[p[:entity]] = p[:entity].manifold? }

        key = cut_material_key(p)
        row = out[key] ||= begin
          m_tag = p[:chain].any? { |e| e.layer && e.layer.name == key } && key.start_with?('m_') ? key : nil
          { 'tag' => m_tag || part_building_tag(p), 'material' => key_material_name(model, key),
            'from_m_tag' => !m_tag.nil?, 'parts' => 0, 'sections' => [] }
        end
        row['parts'] += 1
        label = sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name
        row['sections'] << label unless row['sections'].include?(label)
      end
    end
    out
  end

  def self.plane_of(sp)
    a, b, c, d = sp.get_plane
    normal = Geom::Vector3d.new(a, b, c)
    len = normal.length
    normal.normalize!
    [Geom::Point3d.new(-a * d / (len * len), -b * d / (len * len), -c * d / (len * len)), normal]
  end

  def self.cut_segments(part, origin, normal)
    segs = []
    part[:entity].definition.entities.grep(Sketchup::Face).each do |face|
      mesh = face.mesh(0)
      mesh.polygons.each do |poly|
        pts = poly.map { |i| mesh.point_at(i.abs).transform(part[:tr]) }
        dist = pts.map do |p|
          s = (p - origin).dot(normal)
          s.abs < 1e-7 ? 1e-7 : s
        end
        cross = []
        3.times do |k|
          j = (k + 1) % 3
          next unless (dist[k] <=> 0) != (dist[j] <=> 0)

          t = dist[k] / (dist[k] - dist[j])
          a = pts[k]
          b = pts[j]
          cross << Geom::Point3d.new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
        end
        segs << cross if cross.size == 2 && cross[0].distance(cross[1]) > 0.01.mm
      end
    end
    segs
  end

  def self.straddles?(part, origin, normal)
    b = part[:entity].definition.bounds
    sides = (0..7).map { |i| (b.corner(i).transform(part[:tr]) - origin).dot(normal) }
    sides.min.negative? && sides.max.positive?
  end

  def self.cut_fill_material(model, key, part)
    own = key_material_name(model, key)
    return model.materials[own] if own

    name = "SF_#{key || 'none'}"[0, 64]
    mat = model.materials[name]
    return mat if mat

    mat = model.materials.add(name)
    layer = part[:chain].reverse.map(&:layer).find { |l| l && l.name.start_with?('m_') }
    mat.color = layer ? layer.color : Sketchup::Color.new(200, 200, 200)
    mat
  end

  # Cut faces of every solid that crosses the plane, one group per material key.
  # A part is left out of the cut when it, or a group above it, is hidden or sits on a tag the
  # scene hides (hide_tags); otherwise its cut faces would show without it. Tags toggled in the
  # current view are not used, so update_section gives the same result whatever is on screen.
  def self.cut_visible?(part, hidden_layers)
    part[:chain].none? { |e| e.hidden? || (e.layer && hidden_layers.include?(e.layer)) }
  end

  def self.section_fill_of(request, sp = nil)
    fill = request['fill'] || (sp && sp.get_attribute(SECTION_DICT, 'fill')) || hatch_settings(Sketchup.active_model)['default_fill'] || 'hatch'
    raise ArgumentError, "fill must be one of #{SECTION_FILLS.join(', ')}." unless SECTION_FILLS.include?(fill)

    fill
  end

  def self.build_section_faces(model, sp, layer, hidden_layers = [], fill = 'hatch')
    origin, normal = plane_of(sp)
    parts = document_parts(model).reject { |p| p[:nested] }.select { |p| cut_visible?(p, hidden_layers) }
    crossing = parts.select { |p| straddles?(p, origin, normal) }
    solids, open = crossing.partition { |p| p[:entity].manifold? }
    holder = model.entities.add_group
    holder.name = "Section faces – #{sp.name}"
    holder.set_attribute(SECTION_DICT, 'section_faces', sp.persistent_id.to_s)
    holder.layer = layer
    missing = []
    stats = solids.group_by { |p| cut_material_key(p) }.map do |key, group_parts|
      grp = holder.entities.add_group
      grp.name = key || 'no material'
      group_parts.each { |p| cut_segments(p, origin, normal).each { |a, b| grp.entities.add_line(a, b) } }
      grp.entities.grep(Sketchup::Edge).each { |e| e.find_faces if e.valid? }
      grp.entities.grep(Sketchup::Face).each do |f|
        mesh = f.mesh(0)
        tri = mesh.polygons.first
        next unless tri

        pts = tri.map { |i| mesh.point_at(i.abs) }
        mid = Geom::Point3d.new(pts.sum(&:x) / 3.0, pts.sum(&:y) / 3.0, pts.sum(&:z) / 3.0)
        f.erase! unless group_parts.any? { |p| point_inside?(p, mid) }
      end
      grp.entities.grep(Sketchup::Edge).each { |e| e.erase! if e.valid? && e.faces.empty? }
      missing << key if key && !key_material_name(model, key)
      mat = section_fill_material(model, key, group_parts.first, fill)
      grp.entities.grep(Sketchup::Face).each do |f|
        f.reverse! if f.normal.dot(normal).negative?
        f.material = mat
        f.back_material = mat
      end
      finish_surface(grp.entities, nil)
      faces = grp.entities.grep(Sketchup::Face)
      area = faces.sum(&:area) * 645.16
      grp.erase! if faces.empty?
      { 'material' => key || 'no material', 'fill_material' => mat.name, 'hatch' => fill == 'hatch' ? (mat.get_attribute(SECTION_DICT, 'hatch_pattern') || hatch_pattern_for(key, model)) : nil, 'faces' => faces.size, 'area_m2' => (area / 1e6).round(3), 'parts' => group_parts.size }
    end
    # Sit just behind the cut, on the side the section keeps (the side its normal points to), so the faces stay visible.
    holder.transform!(Geom::Transformation.translation(normal.clone.tap { |v| v.length = SECTION_FACE_OFFSET_MM.mm }))
    holder.erase! if holder.entities.length.zero?
    {
      'faces_group_id' => holder.valid? ? holder.persistent_id.to_s : nil,
      'fill' => fill,
      'materials' => stats.reject { |s| s['faces'].zero? },
      'missing_hatch_materials' => missing.uniq,
      'open_parts_skipped' => open.size,
      'open_parts_sample' => open.first(10).map { |p| part_label(p) }
    }
  end

  def self.erase_section_faces(model, sp)
    id = sp.persistent_id.to_s
    model.entities.to_a.each do |e|
      e.erase! if e.is_a?(Sketchup::Group) && e.valid? && e.get_attribute(SECTION_DICT, 'section_faces') == id
    end
  end

  def self.validate_tags(model, names)
    return [] if names.nil?
    raise ArgumentError, 'hide_tags accepts up to 64 tag names.' unless names.is_a?(Array) && names.size <= 64

    names.map do |n|
      layer = model.layers[validate_visible_name(n, label: 'Tag')]
      raise ArgumentError, "Tag not found: #{n}" unless layer

      layer
    end
  end

  def self.validate_xy(value, label)
    unless value.is_a?(Array) && value.size == 2 && value.all? { |n| n.is_a?(Numeric) && n.finite? && n.abs <= 1_000_000 }
      raise ArgumentError, "#{label} must be [x, y] in mm."
    end
    value.map(&:to_f)
  end

  def self.section_camera(model, kind, origin, normal)
    box = Geom::BoundingBox.new
    model.entities.each { |e| box.add(e.bounds) unless e.is_a?(Sketchup::SectionPlane) || e.hidden? }
    size = [box.width, box.height, box.depth].max * 1.15
    size = 10_000.mm if size < 1.mm
    centre = box.center
    if kind == 'plan'
      target = Geom::Point3d.new(centre.x, centre.y, origin.z)
      eye = target.offset(Z_AXIS, size * 2)
      cam = Sketchup::Camera.new(eye, target, Y_AXIS)
    else
      # Stand on the cut-away side and look at the kept part.
      to_plane = (centre - origin).dot(normal)
      target = centre.offset(normal, -to_plane)
      eye = target.offset(normal, -size * 2)
      cam = Sketchup::Camera.new(eye, target, Z_AXIS)
    end
    cam.perspective = false
    cam.height = size
    cam
  end

  def self.create_section(model, request)
    raise 'The active model changed. Call model_info again.' if request['model_token'] != model_token(model)

    ensure_root_editing_context(model)
    name = validate_visible_name(request.fetch('name'), label: 'Section name')
    kind = request.fetch('kind')
    raise ArgumentError, 'kind must be plan or section.' unless %w[plan section].include?(kind)
    raise ArgumentError, "A section plane named '#{name}' already exists. Use update_section." if model.entities.grep(Sketchup::SectionPlane).any? { |s| s.name == name }
    raise ArgumentError, "A scene named '#{name}' already exists." if model.pages[name]

    if kind == 'plan'
      level = request.fetch('elevation_mm') { raise ArgumentError, 'Give elevation_mm for a plan.' }
      raise ArgumentError, 'elevation_mm must be a number.' unless level.is_a?(Numeric) && level.finite? && level.abs <= 1_000_000

      cut = request['cut_height_mm'] || 1200
      raise ArgumentError, 'cut_height_mm must be between 1 and 10000.' unless cut.is_a?(Numeric) && cut.between?(1, 10_000)

      origin = Geom::Point3d.new(0, 0, (level + cut).mm)
      normal = Z_AXIS.reverse
      summary = "plan at #{level + cut} mm"
    else
      line = request.fetch('line_mm') { raise ArgumentError, 'Give line_mm for a section.' }
      raise ArgumentError, 'line_mm must hold two points.' unless line.is_a?(Array) && line.size == 2

      a, b = line.map { |p| validate_xy(p, 'line_mm point') }
      run = Geom::Vector3d.new(b[0] - a[0], b[1] - a[1], 0)
      raise ArgumentError, 'line_mm points must be at least 1 mm apart.' if run.length < 1

      look = request['look'] || 'left'
      raise ArgumentError, 'look must be left or right.' unless %w[left right].include?(look)

      left = Geom::Vector3d.new(-run.y, run.x, 0).normalize
      # A section plane keeps what lies on the side its normal points to.
      normal = look == 'left' ? left : left.reverse
      origin = Geom::Point3d.new(a[0].mm, a[1].mm, 0)
      summary = "section along (#{a.join(', ')}) → (#{b.join(', ')}), looking #{look}"
    end
    hide = validate_tags(model, request['hide_tags'])
    faces = request.key?('faces') ? request['faces'] == true : true
    fill = section_fill_of(request)

    raise 'User declined in SketchUp.' unless confirm_edit("Create section '#{name}' (#{summary}) and a scene in #{model.title.empty? ? 'Untitled' : model.title}?")
    check_deadline(request)

    model.start_operation('Create Section', true)
    begin
      sp = model.entities.add_section_plane([origin, normal])
      sp.name = name
      sp.symbol = name[0, 3] if sp.respond_to?(:symbol=)
      sp.set_attribute(SECTION_DICT, 'section_kind', kind)
      sp.set_attribute(SECTION_DICT, 'hide_tags', hide.map(&:name))
      sp.set_attribute(SECTION_DICT, 'fill', fill)
      layer = section_tag(model, name)
      result = faces ? build_section_faces(model, sp, layer, hide, fill) : {}
      sp.activate
      view = model.active_view
      view.camera = section_camera(model, kind, origin, normal)
      view.zoom_extents
      view.zoom(0.9)
      # SketchUp's own section fill paints one flat colour over the cut and hides the material faces.
      native_fill_off = faces && model.rendering_options.keys.include?('SectionCutFilled')
      if native_fill_off
        model.rendering_options['SectionCutFilled'] = false
        model.rendering_options['SectionCutWidth'] = 3 if model.rendering_options.keys.include?('SectionCutWidth') && model.rendering_options['SectionCutWidth'].to_i < 3
        # Scenes re-apply their style, so the style must keep the change too.
        model.styles.update_selected_style if model.styles.respond_to?(:update_selected_style)
      end
      page = model.pages.add(name)
      page.use_section_planes = true if page.respond_to?(:use_section_planes=)
      hide.each { |l| page.set_visibility(l, false) }
      # Each scene shows only its own cut faces.
      model.layers.each do |l|
        next unless l.name.start_with?(SECTION_TAG_PREFIX)

        page.set_visibility(l, false) unless l == layer
      end
      model.pages.each { |p| p.set_visibility(layer, false) unless p == page }
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'section_id' => sp.persistent_id.to_s, 'scene' => page.name, 'faces_tag' => layer.name, 'native_section_fill_turned_off' => native_fill_off }.merge(result)
  end

  def self.update_section(model, request)
    raise 'The active model changed. Call model_info again.' if request['model_token'] != model_token(model)

    ensure_root_editing_context(model)
    sp = find_section(model, request)
    label = sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name
    fill = section_fill_of(request, sp)
    overrides = request['hatch_overrides']
    if overrides
      raise ArgumentError, 'hatch_overrides must be an object of material names.' unless overrides.is_a?(Hash) && overrides.size <= 64

      overrides.each { |k, ov| clean_hatch_override(k, ov) unless ov.nil? || ov == {} }
    end
    raise 'User declined in SketchUp.' unless confirm_edit("Rebuild the cut faces of '#{label}' in #{model.title.empty? ? 'Untitled' : model.title}?")
    check_deadline(request)

    model.start_operation('Update Section Faces', true)
    begin
      save_hatch_overrides(model, overrides) if overrides
      result = rebuild_section(model, sp, fill)
      layer = section_tag(model, label)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'section_id' => sp.persistent_id.to_s, 'faces_tag' => layer.name }.merge(result)
  end

  # Rebuild one section's cut faces; call inside an operation.
  def self.rebuild_section(model, sp, fill)
    label = sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name
    erase_section_faces(model, sp)
    layer = section_tag(model, label)
    hidden = Array(sp.get_attribute(SECTION_DICT, 'hide_tags')).map { |n| model.layers[n] }.compact
    sp.set_attribute(SECTION_DICT, 'fill', fill)
    result = build_section_faces(model, sp, layer, hidden, fill)
    model.pages.each { |p| p.set_visibility(layer, false) unless p.name == sp.name }
    result
  end

  # Sections that carry cut faces made by this extension.
  def self.sections_with_faces(model)
    ids = model.entities.grep(Sketchup::Group).map { |g| g.get_attribute(SECTION_DICT, 'section_faces') }.compact
    model.entities.grep(Sketchup::SectionPlane).select { |sp| ids.include?(sp.persistent_id.to_s) || sp.get_attribute(SECTION_DICT, 'section_kind') }
  end

  # ---------------------------------------------------------------- KEY board
  # Tags in use in the model, not counting the KEY board's own cells or the cut faces,
  # so a tag that is no longer used drops off the board when it is rebuilt.
  def self.key_tags_in_use(model, prefixes)
    used = Hash.new(0)
    note = lambda { |e| used[e.layer.name] += 1 if e.layer && prefixes.any? { |p| e.layer.name.start_with?(p) } }
    seen = {}
    walk = lambda do |entities, depth|
      entities.each do |c|
        if c.is_a?(Sketchup::Face) || c.is_a?(Sketchup::Edge)
          note.call(c)
        elsif c.is_a?(Sketchup::Group) || c.is_a?(Sketchup::ComponentInstance)
          next if c.get_attribute(SECTION_DICT, 'key_board') || c.get_attribute(SECTION_DICT, 'section_faces')

          note.call(c)
          next if seen[c.definition] || depth >= 12

          seen[c.definition] = true
          walk.call(c.definition.entities, depth + 1)
        end
      end
    end
    walk.call(model.entities, 0)
    used
  end

  def self.create_key_board(model, request)
    raise 'The active model changed. Call model_info again.' if request['model_token'] != model_token(model)

    ensure_root_editing_context(model)
    prefixes = request['prefixes'] || KEY_PREFIXES
    unless prefixes.is_a?(Array) && (1..8).cover?(prefixes.size) && prefixes.all? { |p| p.is_a?(String) && (1..16).cover?(p.size) }
      raise ArgumentError, 'prefixes takes 1–8 short prefixes such as m_.'
    end
    w, h = request['swatch_mm'] || [600, 300]
    raise ArgumentError, 'swatch_mm must be [width, height] between 50 and 5000 mm.' unless [w, h].all? { |n| n.is_a?(Numeric) && n.between?(50, 5000) }

    text = request['text_height_mm'] || 120
    raise ArgumentError, 'text_height_mm must be between 20 and 1000.' unless text.is_a?(Numeric) && text.between?(20, 1000)

    origin = request['origin_mm'] ? triple(request['origin_mm'], positive: false) : nil
    old = model.entities.grep(Sketchup::Group).select { |g| g.get_attribute(SECTION_DICT, 'key_board') }
    used = key_tags_in_use(model, prefixes)
    raise ArgumentError, "No tag starting with #{prefixes.join(', ')} is used in this model." if used.empty?

    raise 'User declined in SketchUp.' unless confirm_edit("#{old.empty? ? 'Create' : 'Rebuild'} the KEY board with #{used.size} tags in #{model.title.empty? ? 'Untitled' : model.title}?")
    check_deadline(request)

    model.start_operation('KEY Board', true)
    begin
      place = old.first&.transformation
      old.each { |g| g.erase! if g.valid? }
      board = model.entities.add_group
      board.name = 'KEY'
      board.set_attribute(SECTION_DICT, 'key_board', true)
      board.layer = model.layers['KEY'] || model.layers.add('KEY')
      gap = h * 0.4
      rows = used.keys.sort.each_with_index.map do |tag_name, i|
        layer = model.layers[tag_name]
        y = -i * (h + gap)
        cell = board.entities.add_group
        cell.name = tag_name
        cell.layer = layer
        if tag_name.start_with?('edge_')
          cell.entities.add_line([0, (y + h / 2.0).mm, 0], [w.mm, (y + h / 2.0).mm, 0]).layer = layer
        else
          face = cell.entities.add_face([0, y.mm, 0], [w.mm, y.mm, 0], [w.mm, (y + h).mm, 0], [0, (y + h).mm, 0])
          face.reverse! if face.normal.z.negative?
          mat = model.materials[tag_name]
          unless mat
            # Same stand-in as the cut faces (SF_<tag>), instead of a new colour material on every rebuild.
            mat = model.materials["SF_#{tag_name}"[0, 64]] || model.materials.add("SF_#{tag_name}"[0, 64])
            mat.color = layer.color
          end
          face.material = mat
        end
        label = board.entities.add_group
        label.name = "#{tag_name} label"
        label.entities.add_3d_text(tag_name, TextAlignLeft, 'Arial', false, false, text.mm, 0.0, 0.0, true, 0.0)
        label.transform!(Geom::Transformation.translation([(w + gap).mm, (y + (h - text) / 2.0).mm, 0]))
        { 'tag' => tag_name, 'uses' => used[tag_name], 'hatch_material' => !model.materials[tag_name].nil? || tag_name.start_with?('edge_') }
      end
      if origin
        board.transformation = Geom::Transformation.translation(origin.map(&:mm))
      elsif place
        board.transformation = place
      else
        rest = Geom::BoundingBox.new
        model.entities.each { |e| rest.add(e.bounds) unless e == board || e.is_a?(Sketchup::SectionPlane) }
        start = rest.empty? ? ORIGIN : Geom::Point3d.new(rest.max.x + 2000.mm, rest.max.y, 0)
        board.transformation = Geom::Transformation.translation(start)
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'key_board_id' => board.persistent_id.to_s, 'rows' => rows, 'replaced' => !old.empty? }
  end
end
