module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[SECTION_DICT SECTION_TAG_PREFIX SECTION_FACE_OFFSET_MM KEY_PREFIXES KEY_SEPARATOR CUT_STYLE WELD_MM CUT_LINE_MM CUT_LINE_DEPTH_MM SectionWatcher].each { |c| remove_const(c) if const_defined?(c, false) }
  # Drawings for LayOut: model checks, section planes with scenes, cut faces that carry the
  # material of each m_* tag, and a KEY board of the material tags in use.
  SECTION_DICT = 'ai_sketch_bridge'
  SECTION_TAG_PREFIX = 'SF-'
  SECTION_FACE_OFFSET_MM = 0.5
  # Pen width on paper for the drawn cut outline, and how far behind the cut the hatch sits under it.
  CUT_LINE_MM = 0.3
  CUT_LINE_DEPTH_MM = 2.0
  KEY_PREFIXES = %w[m_ face_ edge_].freeze
  KEY_SEPARATOR = ' · '

  # Leaf parts with faces, their world transformation and the instances above them. With a block only what it says yes to
  # is gone into, so that a section of a large house reads what it cuts and not the rest.
  def self.document_parts(model, budget: 6000)
    out = []
    walk = lambda do |entities, tr, chain, depth|
      entities.each do |e|
        next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        next if e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'key_board') || e.get_attribute(SECTION_DICT, 'plan_notes')
        raise ArgumentError, 'Model is too large to check at once.' if out.size >= budget

        world = tr * e.transformation
        next if block_given? && !yield(entity: e, tr: world)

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
    # Pieces from the user's library are as their files drew them.
    pieces, parts = document_parts(model).partition { |p| p[:chain].any? { |g| g.get_attribute('AISketchBridge', 'object_file') } }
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
    check_contacts(parts, solids).each { |k, rows| found[k] = rows }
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
      'library_parts_not_checked' => pieces.size,
      'loose_geometry_at_root' => loose,
      'issues' => report,
      'clean' => report.values.all? { |r| r['count'].zero? } && loose.zero? && size_fails.zero? && off_plan.zero?,
      'standard' => check_standard(model, parts).transform_values { |rows| { 'count' => rows.size, 'sample' => rows.first([limit, 10].min).map { |p| part_label(p) } } },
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
                'standard: how the model is organised, no fault in the shape and not part of clean. no_material_tag: no m_* tag, so a section cannot hatch it; no_name; no_storey: not inside a storey group; ' \
                'colour_on_structure: a colour on walls, columns, beams or slabs, which belongs on a finish in front of them. Put right what you built yourself; in a file with a system of its own ask first. ' \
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
    # Never a tag that shows the faces of another section: the scenes of both would hide and show them together.
    used = model.entities.grep(Sketchup::Group).select { |g| g.get_attribute(SECTION_DICT, 'section_faces') }.map { |g| g.layer.name }
    tag_name = "#{SECTION_TAG_PREFIX}#{name}"[0, 64]
    tag_name = (2..99).lazy.map { |n| "#{SECTION_TAG_PREFIX}#{name}"[0, 60] + " #{n}" }.find { |t| !used.include?(t) } || tag_name if used.include?(tag_name)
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
    # Files of an object library put whole pieces on m_others: then the piece's own tag and material say more.
    own = tagged && tagged.layer.name == 'm_others' && part[:chain].any? { |e| e.get_attribute('AISketchBridge', 'object_file') }
    return tagged.layer.name if tagged && !own

    holder = part[:chain].reverse.find(&:material)
    key = [part_building_tag(part), holder ? holder.material.name : nil].compact.join(KEY_SEPARATOR)
    key.empty? ? nil : key[0, 64]
  end

  # Nearest tag on the part or a group above it that is not Untagged, an m_* tag or a section-face tag.
  def self.part_building_tag(part)
    holder = part[:chain].reverse.find do |e|
      l = e.layer
      l && l != e.model.layers[0] && l.name != 'I-BODY-3D' && !l.name.start_with?('m_') && !l.name.start_with?(SECTION_TAG_PREFIX)
    end
    holder && tag_key(holder.layer)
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

    planes = sections.map { |sp| plane_of(sp) }
    parts = document_parts(model) { |p| planes.any? { |origin, normal| straddles?(p, origin, normal) } }.reject { |p| p[:nested] }
    solid = {}
    sections.each do |sp|
      origin, normal = plane_of(sp)
      hidden = Array(sp.get_attribute(SECTION_DICT, 'hide_tags')).map { |n| tag_layer(model, n) }.compact
      hidden_here = scene_hidden(model, sp)
      parts.each do |p|
        next unless cut_visible?(p, hidden, hidden_here) && straddles?(p, origin, normal)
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
    # Inches: a part that only touches the plane is not cut.
    sides.min < -1e-4 && sides.max > 1e-4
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
  def self.cut_visible?(part, hidden_layers, scene_hidden = nil)
    part[:chain].none? do |e|
      gone = scene_hidden ? scene_hidden[e.persistent_id] : e.hidden?
      gone || (e.layer && hidden_layers.include?(e.layer))
    end
  end

  # Objects the section's own scene hides, so the cut is the same whatever scene is on screen. nil
  # when the section has no scene or its scene does not store hidden objects.
  def self.scene_hidden(model, sp)
    name = sp.get_attribute(SECTION_DICT, 'scene')
    page = name && model.pages[name]
    return nil unless page && page.respond_to?(:hidden_entities)
    return nil if page.respond_to?(:use_hidden_objects?) && !page.use_hidden_objects?

    page.hidden_entities.to_a.each_with_object({}) { |e, h| h[e.persistent_id] = true if e.respond_to?(:persistent_id) }
  end

  def self.section_fill_of(request, sp = nil)
    fill = request['fill'] || (sp && sp.get_attribute(SECTION_DICT, 'fill')) || hatch_settings(Sketchup.active_model)['default_fill'] || 'hatch'
    raise ArgumentError, "fill must be one of #{SECTION_FILLS.join(', ')}." unless SECTION_FILLS.include?(fill)

    fill
  end

  # Print scale (75 for 1/75) and pen width on paper. Without a scale no outline is drawn and
  # hatches keep their size, as before.
  def self.section_pen(request, sp = nil)
    scale = request.key?('scale') ? request['scale'] : (sp && sp.get_attribute(SECTION_DICT, 'scale'))
    raise ArgumentError, 'scale must be between 1 and 2000 (75 for 1/75).' unless scale.nil? || (scale.is_a?(Numeric) && scale.between?(1, 2000))

    pen = request.key?('cut_line_mm') ? request['cut_line_mm'] : (sp && sp.get_attribute(SECTION_DICT, 'cut_line_mm'))
    raise ArgumentError, 'cut_line_mm is the pen width on paper, 0 to 2 mm.' unless pen.nil? || (pen.is_a?(Numeric) && pen.between?(0, 2))
    raise ArgumentError, 'cut_line_mm needs scale.' if pen && pen.positive? && scale.nil?

    { scale: scale&.to_f, pen: scale ? (pen || CUT_LINE_MM).to_f : 0.0 }
  end

  def self.store_section_pen(sp, pen)
    return unless pen[:scale]

    sp.set_attribute(SECTION_DICT, 'scale', pen[:scale])
    sp.set_attribute(SECTION_DICT, 'cut_line_mm', pen[:pen])
  end

  # The part of a drawing a detail shows: two corners measured on the cut, x and y in a plan,
  # distance along line_mm and height in a section.
  # turn: degrees counter-clockwise, about the middle of the crop. The view stands upright on it, the model stays as it is.
  def self.section_crop(value, origin, across, up, turn = nil)
    raise ArgumentError, 'rotate_deg must be a number from -360 to 360.' unless turn.nil? || (turn.is_a?(Numeric) && turn.between?(-360, 360))
    raise ArgumentError, 'rotate_deg needs crop_mm.' if turn && value.nil?
    return nil if value.nil?
    raise ArgumentError, 'crop_mm must hold two corner points.' unless value.is_a?(Array) && value.size == 2

    a, b = value.map { |p| validate_xy(p, 'crop_mm corner') }
    min = [[a[0], b[0]].min, [a[1], b[1]].min]
    max = [[a[0], b[0]].max, [a[1], b[1]].max]
    raise ArgumentError, 'crop_mm must be at least 10 mm wide and high.' if max[0] - min[0] < 10 || max[1] - min[1] < 10

    if turn && turn != 0
      cos = Math.cos(turn * Math::PI / 180)
      sin = Math.sin(turn * Math::PI / 180)
      half = (0..1).map { |i| (max[i] - min[i]) / 2.0 }
      x, y = (0..1).map { |i| (max[i] + min[i]) / 2.0 }
      mid = [x * cos + y * sin, y * cos - x * sin]
      min, max = [-1, 1].map { |s| (0..1).map { |i| (mid[i] + s * half[i]).round(3) } }
      flat = across.to_a.zip(up.to_a)
      across = Geom::Vector3d.new(*flat.map { |a_, u| a_ * cos + u * sin })
      up = Geom::Vector3d.new(*flat.map { |a_, u| u * cos - a_ * sin })
    end
    { 'origin' => origin.to_a.map { |n| n * 25.4 }, 'across' => across.to_a, 'up' => up.to_a, 'min' => min, 'max' => max }
  end

  # The crop of a plane that is already there. In a section the first number is where the cut runs: X of the model, or Y
  # when it runs along Y; the second is the height.
  def self.crop_of_plane(sp, value, turn)
    return nil if value == []

    _, normal = plane_of(sp)
    return section_crop(value, ORIGIN, X_AXIS, Y_AXIS, turn) if normal.z.abs > 0.999
    raise ArgumentError, 'A sloping section plane cannot be cropped.' if normal.z.abs > 0.001
    raise ArgumentError, 'rotate_deg is for plans.' if turn

    run = Geom::Vector3d.new(-normal.y, normal.x, 0)
    run = run.reverse if run.x < -0.001 || (run.x.abs <= 0.001 && run.y.negative?)
    section_crop(value, plane_of(sp).first, run, Z_AXIS)
  end

  # Points the camera at a section: its crop when it has one, else the whole model.
  def self.aim_section(model, sp)
    origin, normal = plane_of(sp)
    view = model.active_view
    crop = stored_crop(sp)
    if crop
      view.camera = crop_camera(crop, origin, normal, view.vpwidth.to_f / [view.vpheight, 1].max)
    else
      view.camera = section_camera(model, normal.z.abs > 0.999 ? 'plan' : 'section', origin, normal)
      view.zoom_extents
      view.zoom(0.9)
    end
  end

  # What the viewport in LayOut has to measure for the crop to end at its edge.
  def self.crop_sizes(sp)
    crop = stored_crop(sp)
    return {} unless crop

    size = (0..1).map { |i| (crop['max'][i] - crop['min'][i]).round(1) }
    scale = sp.get_attribute(SECTION_DICT, 'scale')
    out = { 'crop_size_mm' => size }
    out['paper_size_mm'] = size.map { |n| (n / scale).round(1) } if scale
    out
  end

  def self.stored_crop(sp)
    raw = sp.get_attribute(SECTION_DICT, 'crop')
    raw.is_a?(String) ? (JSON.parse(raw) rescue nil) : nil
  end

  def self.store_crop(sp, crop)
    crop ? sp.set_attribute(SECTION_DICT, 'crop', JSON.generate(crop)) : sp.delete_attribute(SECTION_DICT, 'crop')
  end

  def self.show_only_tag(model, name)
    model.layers.each { |l| l.visible = l.name == name if l.name.start_with?(SECTION_TAG_PREFIX) }
  end

  # World points are in inches, the crop in mm.
  def self.crop_touches?(crop, points)
    us, vs = %w[across up].map do |axis|
      points.map { |p| (0..2).sum { |i| (p.to_a[i] * 25.4 - crop['origin'][i]) * crop[axis][i] } }
    end
    us.max >= crop['min'][0] && us.min <= crop['max'][0] && vs.max >= crop['min'][1] && vs.min <= crop['max'][1]
  end

  # Triangles of a band along the inner side of a closed loop of [u, v] points, mitred at the
  # corners. The loop runs with the material on its left. width is one number, or one per side; a
  # side of width 0 gets no band and its neighbours run straight up to it.
  def self.outline_band(loop, width)
    n = loop.size
    widths = width.is_a?(Array) ? width : Array.new(n, width)
    normals = (0...n).map do |i|
      a = loop[i]
      b = loop[(i + 1) % n]
      dx = b[0] - a[0]
      dy = b[1] - a[1]
      len = Math.hypot(dx, dy)
      len < 1e-9 ? [0.0, 0.0] : [-dy / len, dx / len]
    end
    inner = (0...n).map do |i|
      p = normals[i - 1]
      q = normals[i]
      wp = widths[i - 1]
      wq = widths[i]
      det = p[0] * q[1] - p[1] * q[0]
      # Two sides in one line: each keeps its own width, so a change of width is a step, not a slope.
      if det.abs < 0.02
        next [[p, wp], [q, wq]].map { |side, w| [loop[i][0] + side[0] * w, loop[i][1] + side[1] * w] }
      end

      move = [(wp * q[1] - wq * p[1]) / det, (p[0] * wq - q[0] * wp) / det]
      # A sharp corner would throw the mitre far away and draw a black spike.
      far = Math.hypot(*move)
      limit = 1.5 * [wp, wq].max
      k = far > limit ? limit / far : 1.0
      [[loop[i][0] + move[0] * k, loop[i][1] + move[1] * k]] * 2
    end
    (0...n).select { |i| widths[i].positive? }.flat_map do |i|
      j = (i + 1) % n
      [[loop[i], loop[j], inner[j][0]], [loop[i], inner[j][0], inner[i][1]]]
    end
  end

  def self.loop_area(points)
    points.each_index.sum { |i| a = points[i - 1]; b = points[i]; a[0] * b[1] - b[0] * a[1] } / 2.0
  end

  # Mean thickness of the piece each face belongs to: faces joined through edges they share count as one.
  def self.piece_thickness(faces)
    out = {}
    faces.each do |start|
      next if out[start]

      piece = [start]
      seen = { start => true }
      piece.each { |f| f.edges.each { |e| e.faces.each { |g| (seen[g] = true; piece << g) unless seen[g] } } }
      rim = piece.flat_map(&:edges).select { |e| e.faces.size == 1 }.sum(&:length)
      mean = rim.positive? ? 2.0 * piece.sum(&:area) / rim : 0.0
      piece.each { |f| out[f] = mean }
    end
    out
  end

  # The cut outline as real faces, so its width follows the print scale and thin layers stay
  # readable: the band is at most a fifth of a layer's thickness. An edge between two faces of one
  # material (a beam cast with its slab) is hidden and gets no band; where two materials meet, each
  # side draws half of it. The lines sit in the group of their faces and hide with it.
  def self.add_cut_lines(model, groups, normal, width)
    across, up, = normal.axes
    mat = model.materials['SF_cut_line'] || model.materials.add('SF_cut_line').tap { |m| m.color = Sketchup::Color.new(0, 0, 0) }
    all = groups.flat_map { |g| g.entities.grep(Sketchup::Face).map { |f| [g, f, f.bounds] } }
    forward = Geom::Transformation.translation(normal.clone.tap { |v| v.length = (CUT_LINE_DEPTH_MM - SECTION_FACE_OFFSET_MM).mm }.reverse)
    groups.sum do |grp|
      mesh = Geom::PolygonMesh.new
      faces = grp.entities.grep(Sketchup::Face)
      thick = piece_thickness(faces)
      others = all.reject { |g, _f, _b| g == grp }
      faces.each do |f|
        base = f.vertices.first.position
        flat = lambda { |p| d = p - base; [d.dot(across), d.dot(up)] }
        world = lambda { |u, v| base.offset(across, u).offset(up, v) }
        band = [width, 0.2 * thick[f]].min
        f.loops.each do |l|
          verts = l.vertices
          pts = verts.map { |v| flat.call(v.position) }
          unless loop_area(pts).positive? == l.outer?
            verts = verts.reverse
            pts = pts.reverse
          end
          widths = verts.each_index.map do |i|
            e = verts[i].common_edge(verts[(i + 1) % verts.size])
            next 0.0 if e && e.faces.size > 1

            a = pts[i]
            b = pts[(i + 1) % pts.size]
            len = Math.hypot(b[0] - a[0], b[1] - a[1])
            next 0.0 if len < 1e-6

            # A point 1 mm outside this side: in another material, the line is shared.
            beside = world.call((a[0] + b[0]) / 2.0 + (b[1] - a[1]) / len * 1.mm, (a[1] + b[1]) / 2.0 - (b[0] - a[0]) / len * 1.mm)
            meets = others.any? { |_g, o, box| box.contains?(beside) && o.classify_point(beside) == Sketchup::Face::PointInside }
            meets ? band / 2.0 : band
          end
          outline_band(pts, widths).each do |tri|
            mesh.add_polygon(tri.map { |u, v| world.call(u, v) }) unless loop_area(tri).abs < 1e-8
          end
        end
      end
      grp.entities.grep(Sketchup::Edge).each { |e| e.hidden = true if e.faces.size > 1 }
      next 0 if mesh.count_polygons.zero?

      lines = grp.entities.add_group
      lines.name = 'cut lines'
      lines.entities.add_faces_from_mesh(mesh, 0, mat, mat)
      lines.entities.grep(Sketchup::Edge).each { |e| e.hidden = true }
      # In front of the hatch, still behind the cut.
      lines.transform!(forward)
      lines.entities.grep(Sketchup::Face).size
    end
  end

  # The cut faces of one part, left in the given entities. A face is kept when most of its area,
  # judged by its largest triangles, lies inside the part.
  def self.add_part_cut(entities, part, origin, normal)
    segs = cut_segments(part, origin, normal)
    count = draw_part_cut(entities, part, segs)
    return count unless count.zero? && segs.any?

    # A round bar of many faces is cut into pieces too short for SketchUp, and the outline stays open. Ends close together become one.
    draw_part_cut(entities, part, weld_segments(segs.map { |s| s.map(&:to_a) }, WELD_MM / 25.4).map { |s| s.map { |p| Geom::Point3d.new(*p) } })
  end

  # Segments [[point, point], ...] whose ends nearer than tol share one point; those that shrink to a point are left out.
  def self.weld_segments(segs, tol)
    near = [-1, 0, 1].product([-1, 0, 1], [-1, 0, 1])
    cells = Hash.new { |h, k| h[k] = [] }
    one = lambda do |p|
      cell = p.map { |v| (v / tol).floor }
      near.each do |d|
        key = cell.zip(d).map(&:sum)
        hit = cells.key?(key) && cells[key].find { |q| Math.sqrt(p.zip(q).sum { |a, b| (a - b)**2 }) <= tol }
        return hit if hit
      end
      cells[cell] << p
      p
    end
    segs.map { |s| s.map { |p| one.call(p) } }.reject { |a, b| a.equal?(b) }.uniq { |s| s.sort }
  end

  def self.draw_part_cut(entities, part, segs)
    segs.each { |a, b| entities.add_line(a, b) }
    entities.grep(Sketchup::Edge).each { |e| e.find_faces if e.valid? }
    entities.grep(Sketchup::Face).each do |f|
      mesh = f.mesh(0)
      tris = mesh.polygons.map { |t| t.map { |i| mesh.point_at(i.abs) } }
      sized = tris.map { |a, b, c| [((b - a) * (c - a)).length / 2.0, a, b, c] }.max_by(5, &:first)
      inside = sized.sum do |area, *pts|
        mid = Geom::Point3d.new(pts.sum(&:x) / 3.0, pts.sum(&:y) / 3.0, pts.sum(&:z) / 3.0)
        point_inside?(part, mid) ? area : 0.0
      end
      f.erase! if inside * 2 <= sized.sum(&:first)
    end
    entities.grep(Sketchup::Edge).each { |e| e.erase! if e.valid? && e.faces.empty? }
    entities.grep(Sketchup::Face).size
  end

  def self.build_section_faces(model, sp, layer, hidden_layers = [], fill = 'hatch')
    origin, normal = plane_of(sp)
    hidden_here = scene_hidden(model, sp)
    parts = document_parts(model) { |p| straddles?(p, origin, normal) }.reject { |p| p[:nested] }.select { |p| cut_visible?(p, hidden_layers, hidden_here) }
    pen = section_pen({}, sp)
    crop = stored_crop(sp)
    crossing = parts.select { |p| straddles?(p, origin, normal) }
    if crop
      crossing = crossing.select do |p|
        b = p[:entity].definition.bounds
        crop_touches?(crop, (0..7).map { |i| b.corner(i).transform(p[:tr]) })
      end
    end
    solids, open = crossing.partition { |p| p[:entity].manifold? }
    holder = model.entities.add_group
    holder.name = "Section faces – #{sp.name}"
    holder.set_attribute(SECTION_DICT, 'section_faces', sp.persistent_id.to_s)
    holder.layer = layer
    missing = []
    uncut = []
    # Parts on a tag that only some scenes of this cut hide get their own group on that tag, so
    # their cut faces hide with them.
    scene_tags = Array(sp.get_attribute(SECTION_DICT, 'scene_tags'))
    by_key = solids.group_by do |p|
      [cut_material_key(p), p[:chain].reverse.map(&:layer).find { |l| l && scene_tags.include?(l.name) }]
    end
    stats = by_key.map do |(key, scene_layer), group_parts|
      grp = holder.entities.add_group
      grp.name = key || 'no material'
      grp.layer = scene_layer if scene_layer
      # Each part is cut on its own first: neighbours that touch or overlap cannot spoil its faces.
      group_parts.each do |p|
        own = grp.entities.add_group
        if add_part_cut(own.entities, p, origin, normal).zero?
          uncut << p
          own.erase! if own.valid?
        else
          own.explode
        end
      end
      missing << key if key && !key_material_name(model, key) && HATCH_RULES.none? { |re, _| key.match?(re) }
      mat = section_fill_material(model, key, group_parts.first, fill, pen[:scale])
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
    # With a drawn outline the hatch sits a little deeper and the outline in front of it.
    outline = 0
    if pen[:pen].positive?
      groups = holder.entities.grep(Sketchup::Group).select(&:valid?)
      outline = add_cut_lines(model, groups, normal, (pen[:pen] * pen[:scale]).mm)
    end
    depth = outline.positive? ? CUT_LINE_DEPTH_MM : SECTION_FACE_OFFSET_MM
    holder.transform!(Geom::Transformation.translation(normal.clone.tap { |v| v.length = depth.mm }))
    holder.erase! if holder.entities.length.zero?
    # The same hatches on tags, for the black and white look.
    tagged = holder.valid? ? paint_hatch_tags(model, [holder]) : {}
    {
      'faces_group_id' => holder.valid? ? holder.persistent_id.to_s : nil,
      'fill' => fill,
      'scale' => pen[:scale],
      'cut_line_mm' => outline.positive? ? pen[:pen] : nil,
      'materials' => stats.reject { |s| s['faces'].zero? },
      'missing_hatch_materials' => missing.uniq,
      'hatch_tags_warning' => tagged['hatch_tags_warning'],
      'empty_cut' => stats.all? { |s| s['faces'].zero? },
      'solid_parts_without_faces' => uncut.size,
      'solid_parts_without_faces_sample' => uncut.first(10).map { |p| part_label(p) },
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
      layer = tag_layer(model, validate_visible_name(n, label: 'Tag'))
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

  # Frame the crop of a detail, whatever the shape of the SketchUp window.
  def self.crop_camera(crop, origin, normal, aspect)
    across, up, base = %w[across up origin].map { |k| crop[k] }
    mid = (0..1).map { |i| (crop['min'][i] + crop['max'][i]) / 2.0 }
    point = Geom::Point3d.new(*(0..2).map { |i| (base[i] + across[i] * mid[0] + up[i] * mid[1]).mm })
    target = point.offset(normal, -(point - origin).dot(normal))
    width, height = (0..1).map { |i| (crop['max'][i] - crop['min'][i]).mm }
    size = [height, width / aspect].max * 1.05
    cam = Sketchup::Camera.new(target.offset(normal, -[size * 2, 10_000.mm].max), target, Geom::Vector3d.new(*up))
    cam.perspective = false
    cam.height = size
    cam
  end

  # More scenes on the same cut, each with its own hidden tags (layout, dimensions, doors, tiling…).
  def self.validate_extra_scenes(model, list, name)
    return [] if list.nil?
    raise ArgumentError, 'extra_scenes accepts up to 12 scenes.' unless list.is_a?(Array) && list.size <= 12

    taken = [name]
    list.map do |s|
      raise ArgumentError, 'Each extra scene is an object with name and hide_tags.' unless s.is_a?(Hash)

      label = validate_visible_name(s['name'], label: 'Scene name')
      raise ArgumentError, "A scene named '#{label}' already exists." if model.pages[label] || taken.include?(label)

      taken << label
      { name: label, hide: validate_tags(model, s['hide_tags']) }
    end
  end

  def self.add_section_scene(model, name, layer, hide)
    page = model.pages.add(name)
    page.use_section_planes = true if page.respond_to?(:use_section_planes=)
    hide.each { |l| page.set_visibility(l, false) }
    # Each scene shows only its own cut faces.
    model.layers.each { |l| page.set_visibility(l, l == layer) if l.name.start_with?(SECTION_TAG_PREFIX) }
    page
  end

  WELD_MM = 0.2
  CUT_STYLE = 'Section Hatch'

  # Hatches need a style that shows textures, without SketchUp's flat section fill over them and,
  # beside a drawn outline, without its thick cut line (it turns thin layers solid black).
  # technical: black and white for the 2D drawing, Hidden Line with the hatches of the tags (hatch_tags.rb).
  def self.cut_look_ready?(model, outlined, technical = false)
    o = model.rendering_options
    keys = o.keys
    return false if keys.include?('SectionCutFilled') && o['SectionCutFilled']
    if technical
      return false unless o['RenderMode'] == 1 && o['DisplayColorByLayer']
    else
      return false if keys.include?('RenderMode') && [0, 1, 5].include?(o['RenderMode'])
      return false if keys.include?('Texture') && o['Texture'] == false
      return false if keys.include?('DisplayColorByLayer') && o['DisplayColorByLayer']
    end

    !keys.include?('SectionCutWidth') || (outlined ? o['SectionCutWidth'].to_i <= 1 : o['SectionCutWidth'].to_i >= 3)
  end

  # Hidden Line with Color by Tag on screen, where the hatch tags can be made.
  def self.tag_look?(model)
    o = model.rendering_options
    HatchTags.available? && o['RenderMode'] == 1 && o['DisplayColorByLayer'] == true
  end

  # Puts the hatch on a style of its own that otherwise looks like the current one: changing the
  # current style would change every scene that uses it. Ruby cannot copy a style, so one of
  # SketchUp's own style files is loaded, renamed and given the current settings.
  # own: a style of this name beside the usual one, made with the values of extra on top of the look on screen.
  def self.use_cut_style(model, outlined, own = nil, extra = {}, technical: false)
    if own.nil? && tag_look?(model)
      # Black and white already, here or in a style of the user's: the hatches show there by their tags, and it stays that way.
      return cut_look_ready?(model, outlined, true) ? { 'style' => nil } : use_technical_style(model, outlined)
    end
    return { 'style' => nil } if own.nil? && cut_look_ready?(model, outlined)

    styles = model.styles
    name = [CUT_STYLE, own].compact.join(' ')
    name += ' - drawn cut line' if outlined
    options = model.rendering_options
    unless styles[name]
      before = styles.selected_style
      look = options.keys.map { |k| [k, extra.fetch(k, options[k])] }
      taken = styles.map(&:name)
      folders = [Sketchup.find_support_file('Default Styles', 'Styles'), Sketchup.find_support_file('Styles')].compact.uniq
      files = folders.flat_map { |f| Dir.glob(File.join(f.tr('\\', '/'), '**', '*.style')).sort }
      fresh = nil
      loaded = files.reject { |f| taken.include?(File.basename(f, '.style')) }.first(20).any? do |f|
        have = styles.to_a
        styles.add_style(f, false) && (fresh = (styles.to_a - have).first)
      end
      unless loaded
        styles.selected_style = before if before
        return { 'style' => nil, 'style_warning' => 'No SketchUp style file was found, so the style was left as it is. Hatches show only in a shaded style with textures and with Section Fill off.' }
      end
      # Rename before selecting: update_selected_style writes the old name back to a selected style.
      fresh.name = name
      styles.selected_style = fresh
      look.each do |k, v|
        options[k] = v unless options[k] == v
      rescue StandardError
        next
      end
      styles.update_selected_style
    end
    styles.selected_style = styles[name]
    unless cut_look_ready?(model, outlined, technical)
      (technical ? { 'RenderMode' => 1, 'Texture' => false, 'DisplayColorByLayer' => true } : { 'RenderMode' => 2, 'Texture' => true, 'DisplayColorByLayer' => false }).merge('SectionCutFilled' => false, 'SectionCutWidth' => outlined ? 1 : 3).each do |k, v|
        options[k] = v if options.keys.include?(k)
      end
      styles.update_selected_style
    end
    { 'style' => name }
  end

  # The plane through a line drawn in plan, a and b in mm: [origin, normal, direction of the line].
  def self.section_line(a, b, look)
    run = Geom::Vector3d.new(b[0] - a[0], b[1] - a[1], 0)
    raise ArgumentError, 'line_mm points must be at least 1 mm apart.' if run.length < 1
    raise ArgumentError, 'look must be left or right.' unless %w[left right].include?(look)

    left = Geom::Vector3d.new(-run.y, run.x, 0).normalize
    # A section plane keeps what lies on the side its normal points to.
    [Geom::Point3d.new(a[0].mm, a[1].mm, 0), look == 'left' ? left : left.reverse, run.normalize]
  end

  # panel_cut: the id of a line in the 2D plan panel, whose button the user has just pressed. No second question then.
  def self.create_section(model, request, panel_cut: nil)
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
      crop = section_crop(request['crop_mm'], ORIGIN, X_AXIS, Y_AXIS, request['rotate_deg'])
      summary = "plan at #{level + cut} mm"
    else
      line = request.fetch('line_mm') { raise ArgumentError, 'Give line_mm for a section.' }
      raise ArgumentError, 'line_mm must hold two points.' unless line.is_a?(Array) && line.size == 2

      raise ArgumentError, 'rotate_deg is for plans.' if request['rotate_deg']

      a, b = line.map { |p| validate_xy(p, 'line_mm point') }
      look = request['look'] || 'left'
      origin, normal, along = section_line(a, b, look)
      crop = section_crop(request['crop_mm'], origin, along, Z_AXIS)
      summary = "section along (#{a.join(', ')}) → (#{b.join(', ')}), looking #{look}"
    end
    # The panel sends every tag that is off, under the names they have.
    hide = panel_cut ? Array(request['hide_tags']).filter_map { |n| model.layers[n] } : validate_tags(model, request['hide_tags'])
    faces = request.key?('faces') ? request['faces'] == true : true
    fill = section_fill_of(request)
    pen = section_pen(request)
    raise ArgumentError, 'scene must be true or false.' unless [nil, true, false].include?(request['scene'])

    extra = validate_extra_scenes(model, request['extra_scenes'], name)
    scene = request['scene'] == true || extra.any?

    raise 'User declined in SketchUp.' unless panel_cut || confirm_edit("Create section '#{name}' (#{summary})#{" and #{extra.size + 1} scene(s)" if scene} in #{model.title.empty? ? 'Untitled' : model.title}?")
    check_deadline(request)

    # One step without scenes: SketchUp 2025 keeps a scene when a step is undone, and can no longer save the file when that
    # scene shows a section plane or a style that Undo took away. So scenes are made only when asked for, after the step.
    model.start_operation('Create Section', true)
    begin
      sp, layer, result = place_section(model, name: name, kind: kind, origin: origin, normal: normal, crop: crop, hide: hide, fill: fill, pen: pen, faces: faces, extra: extra, panel_cut: panel_cut)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    aim_section(model, sp)
    result.merge!(use_cut_style(model, result['cut_line_mm'])) if faces
    own = scene ? section_scenes(model, sp, name, layer, hide, extra) : []
    result.merge!(crop_sizes(sp))
    { 'section_id' => sp.persistent_id.to_s, 'scene' => own.first&.name, 'scenes' => own.map(&:name), 'faces_tag' => layer.name }.merge(result)
  end

  # A section plane with its cut faces, shown alone. Runs inside the operation of whoever calls it.
  def self.place_section(model, name:, kind:, origin:, normal:, crop:, fill:, pen:, hide: [], faces: true, extra: [], panel_cut: nil)
    sp = model.entities.add_section_plane([origin, normal])
    sp.name = name
    sp.symbol = name[0, 3] if sp.respond_to?(:symbol=)
    sp.set_attribute(SECTION_DICT, 'section_kind', kind)
    sp.set_attribute(SECTION_DICT, 'panel_cut', panel_cut) if panel_cut
    sp.set_attribute(SECTION_DICT, 'hide_tags', hide.map(&:name))
    sp.set_attribute(SECTION_DICT, 'fill', fill)
    sp.set_attribute(SECTION_DICT, 'crop', JSON.generate(crop)) if crop
    sp.set_attribute(SECTION_DICT, 'scene', name)
    sp.set_attribute(SECTION_DICT, 'scene_tags', extra.flat_map { |x| x[:hide].map(&:name) }.uniq) unless extra.empty?
    store_section_pen(sp, pen)
    layer = section_tag(model, name)
    result = faces ? build_section_faces(model, sp, layer, hide, fill) : {}
    sp.activate
    # First: on the scene on screen this switches the tag off in the view as well.
    model.pages.each { |p| p.set_visibility(layer, false) }
    hide.each { |l| l.visible = false }
    model.layers.each { |l| l.visible = l == layer if l.name.start_with?(SECTION_TAG_PREFIX) }
    [sp, layer, result]
  end

  def self.update_section(model, request)
    raise 'The active model changed. Call model_info again.' if request['model_token'] != model_token(model)

    ensure_root_editing_context(model)
    sp = find_section(model, request)
    label = sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name
    fill = section_fill_of(request, sp)
    pen = section_pen(request, sp)
    cropped = request.key?('crop_mm')
    raise ArgumentError, 'rotate_deg needs crop_mm.' if request['rotate_deg'] && !cropped

    crop = cropped ? crop_of_plane(sp, request['crop_mm'], request['rotate_deg']) : nil
    scenes = request['show_in_scenes']
    unless scenes.nil?
      raise ArgumentError, 'show_in_scenes accepts 1–64 scene names.' unless scenes.is_a?(Array) && (1..64).cover?(scenes.size)

      scenes.each { |n| raise ArgumentError, "Scene not found: #{n}" unless n.is_a?(String) && model.pages[n] }
    end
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
      store_section_pen(sp, pen)
      if cropped
        store_crop(sp, crop)
        sp.activate
      end
      result = rebuild_section(model, sp, fill, scenes)
      show_only_tag(model, result['faces_tag']) if cropped
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    if cropped
      aim_section(model, sp)
      # Its scene takes the new frame; nothing else in that scene changes.
      page = model.pages[sp.get_attribute(SECTION_DICT, 'scene').to_s]
      page&.update(PAGE_USE_CAMERA)
      result['scene_reframed'] = page.name if page
    end
    result.merge!(cut_look(model, sp, result['cut_line_mm'])).merge!(crop_sizes(sp))
    { 'section_id' => sp.persistent_id.to_s }.merge(result)
  end

  # Rebuild one section's cut faces; call inside an operation.
  # Scenes keep showing or hiding the faces as they did, so a scene may have any name. Only a tag made
  # here has to be hidden elsewhere: it shows in the scene named like the section or, failing that,
  # in the scene on screen while this section is active. show_in names the scenes outright.
  def self.rebuild_section(model, sp, fill, show_in = nil)
    label = sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name
    id = sp.persistent_id.to_s
    old = model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == id }
    layer = old && old.layer.name.start_with?(SECTION_TAG_PREFIX) ? old.layer : nil
    fresh = layer.nil? && model.layers["#{SECTION_TAG_PREFIX}#{label}"[0, 64]].nil?
    layer ||= section_tag(model, label)
    active = model.entities.active_section_plane == sp
    if show_in.nil? && fresh
      shown = model.pages[sp.name] || (active ? model.pages.selected_page : nil)
      show_in = shown ? [shown.name] : []
      layer.visible = active
    end
    if show_in && show_in.any?
      sp.set_attribute(SECTION_DICT, 'scene', show_in.first)
      # A section placed by hand: what its scene hides now stays out of the cut.
      if active && sp.get_attribute(SECTION_DICT, 'hide_tags').nil? && model.pages.selected_page&.name == show_in.first
        off = model.layers.reject { |l| (l.visible? && (l.folder.nil? || l.folder.visible?)) || l.name.start_with?(SECTION_TAG_PREFIX) }
        sp.set_attribute(SECTION_DICT, 'hide_tags', off.map(&:name))
      end
    end
    erase_section_faces(model, sp)
    hidden = Array(sp.get_attribute(SECTION_DICT, 'hide_tags')).map { |n| tag_layer(model, n) }.compact
    sp.set_attribute(SECTION_DICT, 'fill', fill)
    result = build_section_faces(model, sp, layer, hidden, fill)
    model.pages.each { |p| p.set_visibility(layer, show_in.include?(p.name)) } if show_in
    result['faces_tag'] = layer.name
    result['shown_in_scenes'] = show_in if show_in
    result
  end

  # The style of a rebuilt section. Call it after the operation: a scene must not hold a style that Undo can take away.
  # Only the scene on screen can take a style, and only when it is this section's own.
  def self.cut_look(model, sp, outlined)
    page = model.pages.selected_page
    return {} unless model.entities.active_section_plane == sp && (page.nil? || page.name == sp.get_attribute(SECTION_DICT, 'scene'))

    look = use_cut_style(model, outlined)
    page.update(PAGE_USE_RENDERING_OPTIONS) if look['style'] && page
    look
  end

  # Scenes of the section now on screen. Call it outside of any operation.
  def self.section_scenes(model, sp, name, layer, hide, extra = [])
    page = add_section_scene(model, name, layer, hide)
    own = [page] + extra.map { |x| add_section_scene(model, x[:name], layer, hide | x[:hide]) }
    model.pages.selected_page = page if own.size > 1
    watch_section(model, sp, own)
    own
  end

  # Says so when Undo takes away a section that a scene still shows. Nothing is repaired: erasing that scene ends SketchUp 2025.
  class SectionWatcher < (defined?(Sketchup::ModelObserver) ? Sketchup::ModelObserver : Object)
    def onTransactionUndo(model)
      UI.start_timer(0, false) { AISketchBridge.section_undone(model) }
    end
  end

  def self.watch_section(model, sp, pages)
    @section_scenes ||= {}
    @section_scenes[[model.object_id, sp.persistent_id]] = pages.map(&:name)
    return if @section_watch && @section_watch[0] == model

    @section_watch[0].remove_observer(@section_watch[1]) if @section_watch && @section_watch[0].valid?
    @section_watch = [model, SectionWatcher.new]
    model.add_observer(@section_watch[1])
  end

  def self.section_undone(model)
    return unless model.valid? && @section_scenes

    here = model.entities.grep(Sketchup::SectionPlane).map(&:persistent_id)
    lost = @section_scenes.select { |(id, pid), names| id == model.object_id && !here.include?(pid) && names.any? { |n| model.pages[n] } }
    return if lost.empty?

    lost.each_key { |k| @section_scenes.delete(k) }
    copy = (@scene_copies || {})[model.object_id]
    open = copy && File.file?(copy) ? "Mở bản sao có đủ scene: #{copy}" : 'Mở lại bản đã lưu trước đó.'
    UI.messagebox("Ctrl+Z đã bỏ section mà scene #{lost.values.flatten.first(3).join(', ')} đang dùng. SketchUp 2025 không lưu được file này nữa.\n\nĐóng file và chọn không lưu. Đừng bấm Ctrl+Y vì cũng không cứu được.\n\n#{open}")
  end

  # Section planes placed inside groups or components: their cut cannot be hatched here.
  def self.nested_section_count(model)
    model.definitions.sum { |d| d.count_used_instances.zero? ? 0 : d.entities.grep(Sketchup::SectionPlane).size }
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
