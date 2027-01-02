require 'tmpdir'
require 'fileutils'
# Geometry quality gate: run inside SketchUp before signing a release (see docs/release-checklist.md).
#
#   "C:\Program Files\SketchUp\SketchUp 2025\SketchUp\SketchUp.exe" -RubyStartup "<repo>\tests\sketchup_gate.rb" "<an empty .skp>"
#
# Builds synthetic samples with the plugin's own write tools from this checkout (no customer drawings):
# an arched opening, a curved stair body with a smoothed underside, a moulding with arcs and square
# corners, boxes cut by a boolean, a welded curve and a section. Each sample is checked for a closed solid,
# no open edges, no edges that only split a flat face, chord error within tolerance, and no clashes
# between samples. Results go to %TEMP%\ai_sketch_bridge_gate.json. The model is never saved.
# Set GATE_CLEAR=1 to clear a model that is not empty; set GATE_QUIT=1 to close SketchUp afterwards.
require 'json'

module AISketchBridgeGate
  ROOT = File.expand_path('..', __dir__)
  OUT = File.join(ENV['TEMP'] || Dir.tmpdir, 'ai_sketch_bridge_gate.json')
  TOL = 0.5

  def self.run
    model = Sketchup.active_model
    results = []
    check = ->(name, ok, detail = nil) { results << { 'check' => name, 'pass' => ok ? true : false, 'detail' => detail } }
    begin
      if model.entities.length.positive?
        raise 'Open an empty .skp (or set GATE_CLEAR=1): the gate does not build into a real model.' unless ENV['GATE_CLEAR'] == '1'

        model.entities.clear!
      end
      %w[materials surface_patterns scene curves geometry extrusions wall_openings bent_walls structure_fit create_walls plan_check finishes seams plan_edit plan_sync plan2d plan_links plan_lines plan_look drawing plan_reader sheet_plans underlay tag_names tags clashes views hatch hatch_tags sections scene_set build_steps company_doors object_library plan_notes approvals].each { |f| load File.join(ROOT, 'ai_sketch_bridge', "#{f}.rb") }
      b = AISketchBridge
      # Run the tools headless: no confirmation boxes, no deadline, a fixed token.
      b.define_singleton_method(:model_token) { |_m| 'gate' }
      b.define_singleton_method(:check_deadline) { |_r| nil }
      b.define_singleton_method(:confirm_edit) { |_m, always_ask: false| true }
      b.define_singleton_method(:ensure_root_editing_context) { |_m| nil }
      b.define_singleton_method(:model_epoch) { 1 } unless b.respond_to?(:model_epoch)
      t = { 'model_token' => 'gate' }
      # GATE_DOTS=1 builds everything in a file that writes its tags A. DOOR.
      dots = ENV['GATE_DOTS'] == '1'
      b.setup_tags('preset' => 'ifc_compact', 'naming' => 'dot') if dots
      group = ->(name) { model.entities.grep(Sketchup::Group).find { |g| g.name == name } }
      quality = lambda do |label, name|
        row = b.quality_report(group.call(name))
        check.call("#{label}: closed solid", row['is_solid'])
        check.call("#{label}: no open edges", row['open_edges'].zero?, row['open_edges'])
        check.call("#{label}: no flat split edges", row['flat_split_edges'].zero?, row['flat_split_edges'])
      end

      # 1. Wall with an arched window (jambs run tangent into a semicircle of radius 500).
      b.create_extrusions(model, t.merge('profiles' => [{
        'name' => 'Gate_ArchWall', 'plane' => 'XZ', 'origin_mm' => [0, 0, 0], 'depth_mm' => 200, 'curve_tolerance_mm' => TOL,
        'points_mm' => [[0, 0], [3000, 0], [3000, 3000], [0, 3000]],
        'holes_mm' => [[[1000, 500], [2000, 500], [2000, 1800, 1], [1000, 1800]]]
      }]))
      quality.call('arched wall', 'Gate_ArchWall')
      g = group.call('Gate_ArchWall')
      on_arc = ->(pt) { (Math.hypot(pt.x.to_mm - 1500, pt.z.to_mm - 1800) - 500).abs < 0.05 && pt.z.to_mm > 1799.9 }
      arc_edges = g.entities.grep(Sketchup::Edge).select { |e| on_arc.call(e.start.position) && on_arc.call(e.end.position) && (e.start.position.y - e.end.position.y).abs < 0.001 }
      worst = arc_edges.map { |e| m = Geom.linear_combination(0.5, e.start.position, 0.5, e.end.position); 500 - Math.hypot(m.x.to_mm - 1500, m.z.to_mm - 1800) }.max
      check.call('arched wall: chord error <= tolerance', worst && worst <= TOL + 1e-6, worst&.round(3))
      springing = g.entities.grep(Sketchup::Edge).select { |e| [e.start.position, e.end.position].all? { |p| (p.x.to_mm - 2000).abs < 0.01 && (p.z.to_mm - 1800).abs < 0.01 } }
      check.call('arched wall: tangent springing is smooth', springing.any? && springing.all?(&:smooth?), springing.size)
      corner = g.entities.grep(Sketchup::Edge).select { |e| [e.start.position, e.end.position].all? { |p| p.x.to_mm.abs < 0.01 && p.z.to_mm.abs < 0.01 } }
      check.call('arched wall: square corner stays hard', corner.any? && corner.none?(&:smooth?), corner.size)

      # 2. Quarter-turn stair body with a twisted underside: only the listed underside edges are smoothed.
      n = 12
      verts = []
      (0..n).each do |k|
        a = Math::PI / 2 * k / n
        top = 150 + 1200.0 * k / n
        [[300, top], [1200, top], [300, top - 150], [1200, top - 150]].each { |r, z| verts << [4000 + r * Math.cos(a), r * Math.sin(a), z] }
      end
      faces = []
      smooth = []
      (0...n).each do |k|
        it, ot, ib, ob = (0..3).map { |j| 4 * k + j }
        it2, ot2, ib2, ob2 = (0..3).map { |j| 4 * (k + 1) + j }
        faces.push([it, ot, ot2], [it, ot2, it2], [ib, ob2, ob], [ib, ib2, ob2], [it, it2, ib2], [it, ib2, ib], [ot, ob, ob2], [ot, ob2, ot2])
        smooth.push([ib, ob2])
        smooth.push([ib2, ob2]) if k < n - 1
      end
      faces.push([0, 2, 3, 1], [4 * n, 4 * n + 1, 4 * n + 3, 4 * n + 2])
      b.create_mesh(model, t.merge('meshes' => [{ 'name' => 'Gate_StairBody', 'vertices_mm' => verts, 'faces' => faces,
                                                  'smooth_edges' => smooth, 'require_solid' => true }]))
      quality.call('stair body', 'Gate_StairBody')
      sg = group.call('Gate_StairBody')
      below = sg.entities.grep(Sketchup::Edge).select { |e| e.faces.size == 2 && e.faces.all? { |f| f.normal.z < -0.2 } }
      check.call('stair body: underside smoothed', below.any? && below.all?(&:smooth?), below.size)
      check.call('stair body: arrises stay hard', sg.entities.grep(Sketchup::Edge).count { |e| !e.smooth? } >= 4 * n)

      # 3. Moulding: quarter-round profile swept along a path with a square corner and a tangent arc.
      b.follow_me(model, t.merge('sweeps' => [{
        'name' => 'Gate_Moulding', 'plane' => 'XY', 'origin_mm' => [0, 3000, 0], 'curve_tolerance_mm' => TOL,
        'profile_2d_mm' => [[0, 0], [60, 0, Math.tan(Math::PI / 8)], [0, 60]],
        'path_2d_mm' => [[0, 0], [1500, 0], [1500, 900, -Math.tan(Math::PI / 8)], [1800, 1200], [2400, 1200]]
      }]))
      quality.call('moulding', 'Gate_Moulding')

      # 4. Boxes and a boolean cut.
      b.create_boxes(model, t.merge('boxes' => [{ 'name' => 'Gate_Block', 'origin_mm' => [0, 6000, 0], 'size_mm' => [1000, 600, 900] },
                                               { 'name' => 'Gate_Cutter', 'origin_mm' => [200, 5900, 300], 'size_mm' => [300, 800, 300] }]))
      cut = b.boolean_solid(model, t.merge('operations' => [{ 'operation' => 'subtract', 'target_name' => 'Gate_Block', 'tool_name' => 'Gate_Cutter', 'result_name' => 'Gate_Block' }]))
      block = group.call('Gate_Block') || model.entities.grep(Sketchup::ComponentInstance).find { |c| c.name == 'Gate_Block' }
      check.call('boolean: result is a solid', block&.manifold?, cut['results']&.size || cut.keys)
      check.call('boolean: cutter consumed', group.call('Gate_Cutter').nil?)

      # 5. A welded curve.
      curve = b.create_curves(model, t.merge('curves' => [{ 'name' => 'Gate_Curve', 'weld' => true,
                                                           'points_3d_mm' => (0..24).map { |i| [6000 + 500 * Math.cos(i * Math::PI / 12), 6000 + 500 * Math.sin(i * Math::PI / 12), 0] } }]))
      check.call('curve: created', Array(curve['created']).any?)

      # 6. A section through the arched wall.
      sec = b.create_section(model, t.merge('name' => 'Gate Section', 'kind' => 'section', 'line_mm' => [[1500, -500], [1500, 3500]], 'look' => 'left'))
      check.call('section: created without a scene', !sec.nil? && !sec.key?('error') && sec['scenes'] == [] && model.pages['Gate Section'].nil?, sec && sec.keys.first(6))
      detail = b.create_section(model, t.merge('name' => 'Gate Detail', 'kind' => 'section', 'line_mm' => [[1500, -500], [1500, 3500]], 'look' => 'left',
                                               'crop_mm' => [[0, 0], [1500, 1000]], 'scale' => 20, 'extra_scenes' => [{ 'name' => 'Gate Detail 2' }]))
      check.call('section detail: outline drawn, two scenes', detail['cut_line_mm'] == 0.3 && detail['scenes'].size == 2 && detail['paper_size_mm'] == [75.0, 50.0], detail)
      check.call('section: no solid left without a cut face', detail['solid_parts_without_faces'].zero?, detail['solid_parts_without_faces_sample'])
      # A plane placed by hand, in a scene with another name.
      hand = model.entities.add_section_plane([[1500.mm, 0, 0], [1, 0, 0]])
      hand.name = 'Gate Hand'
      hand.activate
      model.styles.selected_style = model.styles.find { |x| !x.name.start_with?(b::CUT_STYLE) }
      model.rendering_options['RenderMode'] = 1
      model.styles.update_selected_style
      plain = model.pages.add('Gate Plain')
      model.pages.selected_page = model.pages.add('Gate Other Name')
      first = b.update_section(model, t.merge('name' => 'Gate Hand', 'scale' => 75))
      check.call('section by hand: hatch gets its own style, the other scene keeps its own',
                 model.rendering_options['RenderMode'] == 2 && plain.style != model.pages['Gate Other Name'].style && plain.rendering_options['RenderMode'] == 1, first.slice('style', 'style_warning'))
      again = b.update_section(model, t.merge('name' => 'Gate Hand'))
      check.call('section by hand: hatched, shown in its scene, kept on rebuild',
                 first['shown_in_scenes'] == ['Gate Other Name'] && !again.key?('shown_in_scenes') && again['scale'] == 75 && first['materials'].any?, [first, again])

      # Cropping a plane that is already there, and a plan turned upright on its crop.
      tight = b.update_section(model, t.merge('name' => 'Gate Hand', 'crop_mm' => [[0, 0], [1500, 1000]]))
      check.call('section by hand: cropped, its scene reframed', tight['paper_size_mm'] == [20.0, 13.3] && tight['scene_reframed'] == 'Gate Other Name' && !model.active_view.camera.perspective?, tight)
      wide = b.update_section(model, t.merge('name' => 'Gate Hand', 'crop_mm' => []))
      check.call('section by hand: crop taken away', !wide.key?('crop_size_mm') && hand.get_attribute(b::SECTION_DICT, 'crop').nil?, wide)
      turned = b.create_section(model, t.merge('name' => 'Gate Turned Plan', 'kind' => 'plan', 'elevation_mm' => 0, 'crop_mm' => [[0, 0], [3000, 1000]], 'rotate_deg' => 90, 'scale' => 50))
      camera = model.active_view.camera
      check.call('plan: turned 90 degrees, west is up, centred on the crop', turned['paper_size_mm'] == [60.0, 20.0] && camera.up.samedirection?([-1, 0, 0]) && camera.target.distance([1500.mm, 500.mm, 1200.mm]) < 1.mm, [camera.up.to_a, camera.target.to_a, turned])

      # 7. Walls from a list of parts, then the model held against the plan they were built from.
      wall = ->(id, x0, x1, y0, y1) { { 'id' => id, 'type' => 'wall', 'storey' => 1, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1 } }
      house = b.create_walls(model, t.merge('parent_group' => 'Gate_House', 'origin_mm' => [10_000, 0], 'storeys' => [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3000 }], 'parts' => [
        wall.call('Gate_W1', 0, 5000, 0, 200), wall.call('Gate_W2', 0, 200, 200, 4000), wall.call('Gate_W3', 4800, 5000, 200, 4000),
        { 'id' => 'Gate_D1', 'type' => 'door', 'storey' => 1, 'x_from' => 1000, 'x_to' => 1900, 'y_from' => 0, 'y_to' => 200, 'in' => 'Gate_W1', 'height_mm' => 2200 },
        { 'id' => 'Gate_S1', 'type' => 'window', 'storey' => 1, 'x_from' => 0, 'x_to' => 200, 'y_from' => 1500, 'y_to' => 2700, 'in' => 'Gate_W2', 'base_mm' => 900, 'height_mm' => 1300 }
      ]))
      check.call('walls: closed solids of the right size', house['not_solid'].empty? && house['off_size'].empty?, house.slice('not_solid', 'off_size'))
      plan = AISketchBridge::PlanCheck.check(model)
      check.call('walls: match their plan', plan['pass'] == 3 && plan['openings'] == 2, plan)
      group.call('Gate_House').transform!(Geom::Transformation.rotation(ORIGIN, Z_AXIS, 180.degrees) * Geom::Transformation.translation([0, 20_000.mm, 0]))
      plan = AISketchBridge::PlanCheck.check(model)
      check.call('walls: a house moved and turned still matches', plan['pass'] == 3 && plan['moved_as_a_whole'], plan)

      # 8. Columns, beams, a slab with a stair hole and walls in one call: no part may overlap another (checked in 10).
      up = { 'storey' => 2 }
      frame = b.create_walls(model, t.merge('parent_group' => 'Gate_Frame', 'origin_mm' => [40_000, 0],
                                            'storeys' => [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3480 }, { 'storey' => 2, 'base_mm' => 3600, 'top_mm' => 6900 }], 'parts' => [
        wall.call('Gate_S2', 0, 6000, 0, 4000).merge(up).merge('type' => 'slab', 'height_mm' => 120, 'holes_mm' => [[[3500, 1000], [5500, 1000], [5500, 3000], [3500, 3000]]]),
        wall.call('Gate_B1', 0, 6000, 0, 200).merge(up).merge('type' => 'beam', 'height_mm' => 400),
        wall.call('Gate_B2', 1000, 1200, 200, 4000).merge(up).merge('type' => 'beam', 'height_mm' => 300),
        *[0, 2900, 5800].each_with_index.map { |x, i| wall.call("Gate_C#{i + 1}", x, x + 200, 0, 200).merge('type' => 'column') },
        wall.call('Gate_FW1', 0, 6000, 0, 200), wall.call('Gate_FW2', 0, 200, 200, 4000), wall.call('Gate_FW3', 200, 3000, 2000, 2100),
        { 'id' => 'Gate_FD1', 'type' => 'door', 'storey' => 1, 'x_from' => 3500, 'x_to' => 4400, 'y_from' => 0, 'y_to' => 200, 'in' => 'Gate_FW1', 'height_mm' => 2200 }
      ]))
      check.call('structure: closed solids of the right size', frame['not_solid'].empty? && frame['off_size'].empty?, frame.slice('not_solid', 'off_size'))
      check.call('structure: cut at the columns', frame['split'] == { 'Gate_B1' => %w[Gate_B1 Gate_B1.2], 'Gate_FW1' => %w[Gate_FW1 Gate_FW1.2], 'Gate_S2' => %w[Gate_S2 Gate_S2.2] } && frame['to_look_at'].empty?, frame.slice('split', 'to_look_at'))
      plan = AISketchBridge::PlanCheck.check(model)
      check.call('structure: matches its plan', plan['fail_count'].zero? && plan['missing_count'].zero? && !plan['openings_not_read'], plan)

      # Finishes on that frame, and stone on the house that was moved and turned. Overlaps come out in 10.
      tile = { 'thick_mm' => 10, 'kind' => 'tile' }
      done = b.create_finishes(model, t.merge('house' => 'Gate_Frame', 'rooms' => [{ 'id' => 'Gate_R1', 'points_mm' => [[100, 100], [3000, 100], [3000, 2050], [100, 2050]], 'floor' => tile, 'walls' => tile.merge('height_mm' => 2400), 'ceiling' => { 'thick_mm' => 10, 'kind' => 'gypsum', 'height_mm' => 2700 } }]))
      check.call('finishes: closed solids, named and counted', done['not_solid'].empty? && done['created'].size == done['names'].size && done['names'].size >= 5 && done['rooms'][0]['floor_m2'] == 5.04, done)
      brick = model.entities.add_group
      brick.entities.add_face([0, 0, 0], [500.mm, 0, 0], [500.mm, 0, 500.mm], [0, 0, 500.mm])
      look = b.validate_material_spec({ 'pattern' => { 'kind' => 'brick', 'size_mm' => [200, 50], 'joint_mm' => 10 } })
      b.apply_material_spec(model, brick, look)
      size = brick.material.texture && [brick.material.texture.width.to_mm, brick.material.texture.height.to_mm]
      check.call('pattern: the picture has the size of its pieces', size && size.zip(look[:size_mm]).all? { |x, y| (x - y).abs < 0.5 } && (size[0] % 210).round % 210 == 0, [size, look])
      brick.erase!
      stone = b.create_finishes(model, t.merge('house' => 'Gate_House', 'faces' => [{ 'id' => 'Gate_ST1', 'wall' => 'Gate_W1', 'side' => 'front', 'thick_mm' => 20, 'kind' => 'stone' }]))
      clad = b.collect_instances_with_tr(model.entities).find { |e, _| e.name == 'Gate_ST1' }
      wall1 = b.collect_instances_with_tr(model.entities).find { |e, _| e.name == 'Gate_W1' }
      stands = [clad, wall1].map { |e, tr| b.world_bounds_mm(e, tr).values_at('min', 'max') }
      gap = [0, 2].flat_map { |k| [0, 1].map { |i| (stands[0][i][k] - stands[1][i][k]).abs } }.push((stands[0][0][1] - stands[1][1][1]).abs).max
      check.call('finishes: stone follows a house that was turned', stone['not_solid'].empty? && gap < 0.1, [stone, gap])
      check.call('finishes: tags are there to hatch by', %w[m_ceramic m_gypsum m_stone].all? { |n| model.layers.any? { |l| l.name.start_with?(n) } }, model.layers.map(&:name))

      # The lines between the parts of the frame: hidden, still closed solids, still the plan, and back on request.
      before = b.document_parts(model).count { |p| !p[:nested] && p[:entity].manifold? }
      seams = b.hide_seams(model, t)
      check.call('seams: hidden on a tag that is off', seams['hidden_lines'] > 20 && !model.layers['A-SEAM'].visible?, seams)
      check.call('seams: the parts stay closed solids', b.document_parts(model).count { |p| !p[:nested] && p[:entity].manifold? } == before, before)
      plan = AISketchBridge::PlanCheck.check(model)
      check.call('seams: the plan and its openings still read', plan['fail_count'].zero? && plan['missing_count'].zero? && !plan['openings_not_read'], plan)
      again = b.hide_seams(model, t)
      check.call('seams: the same lines the second time', again['hidden_lines'] == seams['hidden_lines'] && again['lines_cut_in_two'].zero?, again)
      b.hide_seams(model, t.merge('show' => true))
      check.call('seams: shown again on request', model.layers['A-SEAM'].visible?)

      # The scenes of a drawing set: a cut and its perspective share the section, elevations have none.
      set = b.create_scene_set(model, t.merge('house' => 'Gate_Frame', 'elevations' => ['front'], 'views' => ['front_right'], 'sections' => [{ 'name' => 'A', 'line_mm' => [[2000, -500], [2000, 4500]] }]))
      check.call('scenes: views, elevation, roof and pairs of cuts', set['scenes'].size == 7 && set['scenes'].all? { |n| model.pages[n] } && set['without_cut_faces'].empty?, set)
      own = set['scenes'].grep(/ - PC\z/).map { |n| [model.pages[n.delete_suffix(' - PC')], model.pages[n]] }
      check.call('scenes: flat and in perspective', own.size == 2 && own.all? { |a, c| !a.camera.perspective? && c.camera.perspective? }, own.flatten.map(&:name))
      cut_tags = ->(page) { model.layers.select { |l| l.name.start_with?('SF-') } - page.layers.to_a }
      check.call('scenes: a pair shows its own cut faces, an elevation none', own.all? { |a, c| cut_tags.call(a).size == 1 && cut_tags.call(a) == cut_tags.call(c) } && cut_tags.call(model.pages['MĐ trước']).empty?)
      paved = b.tag_layer(model, 'A-FINISH-FLOOR')
      bare = model.pages.select { |x| set['scenes'].include?(x.name) && x.layers.to_a.include?(paved) }.map(&:name)
      rest = set['scenes'].grep(/\AMB (?!mái)/).reject { |n| n.end_with?(' - PC') }
      # page.layers lists the tags a scene switches from their default, which is on.
      check.call('scenes: only the flat plans leave the floors out', bare.sort == rest.sort, [bare, rest])
      style_of = ->(page) { page.style&.name.to_s }
      check.call('scenes: one style for flat, one for perspective', own.all? { |a, c| style_of.call(a).include?('2D') && style_of.call(c).include?('3D') } && style_of.call(model.pages['MĐ trước']).include?('2D'), own.flatten.map { |x| style_of.call(x) })
      check.call('scenes: a whole copy is kept', set['copy_with_scenes'] && File.file?(set['copy_with_scenes']), set['copy_with_scenes'])
      # A part hidden in one of the pair: its cut face goes and comes with it.
      extra = model.entities.add_group
      extra.entities.add_face([500.mm, 500.mm, 0], [900.mm, 500.mm, 0], [900.mm, 900.mm, 0], [500.mm, 900.mm, 0]).pushpull(-2000.mm)
      extra.layer = model.layers.add('GATE-3D')
      two = b.create_scene_set(model, t.merge('house' => 'Gate_Frame', 'elevations' => [], 'views' => [], 'roof' => false, 'storeys' => [], 'hide_tags_2d' => ['GATE-3D'], 'sections' => [{ 'name' => 'H', 'line_mm' => [[700, -500], [700, 4500]] }]))
      sp = model.entities.grep(Sketchup::SectionPlane).find { |s| s.name == 'MC H' }
      hidden_faces = Array(sp.get_attribute(b::SECTION_DICT, 'scene_tags')).include?('GATE-3D')
      off = model.pages['MC H'].layers.to_a.include?(extra.layer)
      on = model.pages['MC H - PC'].layers.to_a.include?(extra.layer)
      check.call('scenes: a tag hidden in 2D shows in perspective with its cut', hidden_faces && off != on, [two['scenes'], hidden_faces, off, on])
      extra.erase!
      more = b.create_scene_set(model, t.merge('house' => 'Gate_Frame', 'elevations' => ['front'], 'views' => ['front_right'], 'sections' => [{ 'name' => 'A', 'line_mm' => [[2000, -500], [2000, 4500]] }]))
      check.call('scenes: the second time only the cuts are drawn again', more['scenes'].empty? && more['cuts_drawn_again'].size == 2 && model.entities.grep(Sketchup::SectionPlane).count { |s| s.name.start_with?('MB ', 'MC ') } == 3, more)

      # A piece from a library: its back found, against the tiles, on the finished floor, its lines in the plan only.
      Dir.mktmpdir do |dir|
        lib = b::ObjectLibrary
        lib.home = File.join(dir, 'home').tr('\\', '/')
        FileUtils.mkdir_p(File.join(dir, 'lib', 'Sanitary'))
        drawn = model.definitions.add('Gate_Bowl')
        body = drawn.entities.add_group
        body.entities.add_face([0, -200.mm, 0], [700.mm, -200.mm, 0], [700.mm, 200.mm, 0], [0, 200.mm, 0]).pushpull(-800.mm)
        sign = drawn.entities.add_group
        sign.entities.add_line([0, -300.mm, 10.mm], [900.mm, 300.mm, 10.mm])
        sign.layer = model.layers.add('#2d_gate')
        drawn.save_as(File.join(dir, 'lib', 'Sanitary', 'Toilet gate.skp'))
        model.definitions.remove(drawn) if model.definitions.respond_to?(:remove)
        model.layers.remove('#2d_gate')
        lib.folder = File.join(dir, 'lib')
        seen = b.find_objects(model, { 'kind' => 'toilet' })['objects']
        row = b.find_objects(model, { 'files' => seen.map { |o| o['file'] } })
        check.call('library: found, measured without its symbol, back known', row['problems'].empty? && row['objects'][0].values_at('width_mm', 'depth_mm', 'height_mm', 'back', 'symbol_2d') == [400, 700, 800, 'left', true], row)
        put = b.place_objects(model, t.merge('house' => 'Gate_Frame', 'objects' => [{ 'id' => 'Gate_WC', 'file' => seen[0]['file'], 'at_mm' => [1200, 1200], 'back_to' => 'left' }]))
        piece, tr = b.collect_instances_with_tr(model.entities).find { |e, _| e.name == 'Gate_WC' }
        low = piece && (0..7).map { |i| piece.definition.entities.grep(Sketchup::Group).max_by { |g| g.bounds.depth }.bounds.corner(i).transform(tr * piece.transformation) }.map { |x| x.to_a.map { |v| v.to_mm.round(1) } }.transpose.map(&:min)
        check.call('library: against the tiles, on the finished floor', low == [40_210, 1000, 10], [low, put])
        check.call('library: no empty tag comes along', model.layers.none? { |l| l.name == '#2d_gate' && model.definitions.none? { |d| d.entities.any? { |e| e.layer == l } } }, model.layers.map(&:name).last(6))
        flat = model.pages.find { |x| b.top_view?(x) }
        deep = model.pages['PC trước phải'] || model.pages.find { |x| x.camera.perspective? }
        off = ->(page) { page.layers.map(&:name) & %w[I-SYMBOL-2D I-BODY-3D] }
        check.call('library: the plan shows the lines, a perspective the body', flat && off.call(flat) == ['I-BODY-3D'] && off.call(deep) == ['I-SYMBOL-2D'], [flat&.name, flat && off.call(flat), off.call(deep)])
        redo_cuts = b.create_scene_set(model, t.merge('house' => 'Gate_Frame', 'elevations' => ['front'], 'views' => ['front_right'], 'sections' => [{ 'name' => 'A', 'line_mm' => [[2000, -500], [2000, 4500]] }]))
        check.call('library: scenes keep working with the piece', redo_cuts['scenes'].empty? && off.call(flat) == ['I-BODY-3D'], redo_cuts)
      end

      # Grid lines, dimensions and names: on the plan of their storey only, no parts of the building, replaced the second time.
      parts = b.document_parts(model).size
      ask = t.merge('house' => 'Gate_Frame', 'grids' => [{ 'id' => '1', 'axis' => 'x', 'at' => 100 }, { 'id' => '2', 'axis' => 'x', 'at' => 5900 }, { 'id' => 'A', 'axis' => 'y', 'at' => 100 }],
                    'plans' => [{ 'rooms' => [{ 'name' => 'PHÒNG NGỦ', 'at_mm' => [1500, 1000], 'points_mm' => [[200, 200], [3000, 200], [3000, 2000], [200, 2000]] }] }])
      noted = b.annotate_plans(model, ask)
      storey = noted['plans'][0]['storey']
      tag = model.layers["ANNO-PLAN #{storey}"]
      own = model.pages["MB #{storey}"]
      showing = model.pages.reject { |x| x.layers.to_a.include?(tag) }.map(&:name)
      check.call('notes: drawn, with the area of the room', noted['plans'][0]['rooms'] == [{ 'name' => 'PHÒNG NGỦ', 'area_m2' => 5.04 }] && noted['to_look_at'].size == 1 && noted['to_look_at'][0].include?('without a door: [3950, 100]'), noted)
      check.call('notes: only the plan of the storey shows them, on wider paper', showing == [own&.name] && noted['scenes_framed_again'] == [storey], [showing, noted['scenes_framed_again']])
      sheet = b.notes_group(model, 'Gate_Frame', storey)
      ink = sheet.entities.grep(Sketchup::Group).find { |x| x.name == 'ANNO-TEXT' }.entities.grep(Sketchup::Group)[0]
      size = ink.bounds
      check.call('notes: letters lie flat, centred, in the size of the scale', (size.center.x - sheet.entities[0].bounds.min.x).positive? && (size.center.x.to_mm - 1500).abs < 1 && size.depth.to_mm < 0.1 && size.height.to_mm.between?(340, 560), [size.center.x.to_mm, size.height.to_mm])
      again = b.annotate_plans(model, t.merge('house' => 'Gate_Frame', 'plans' => [{ 'storey' => storey }]))
      check.call('notes: remembered and replaced', again['plans'] == noted['plans'] && b.collect_instances_with_tr(model.entities).count { |e, _| e.name == tag.name } == 1, again)
      check.call('notes: no part of the building', b.document_parts(model).size == parts)
      # A unit of the door library, hinged on the right and opening in: made by hand here, the planner needs a server.
      unit = b.remember_door(model.definitions.add('Gate_Unit'), { 'type' => 'wood_flat', 'width_mm' => 900, 'height_mm' => 2200, 'wall_mm' => 200, 'hinge' => 'right', 'swing' => 'in' }, 'D9', 'A-DOOR')
      leaf = unit.entities.add_group
      leaf.name = 'D9_Leaf_1'
      slab = leaf.entities.add_group
      slab.name = 'D9_Leaf_1_Slab'
      slab.entities.add_face([50, 850].product([160, 200]).values_at(0, 1, 3, 2).map { |x, y| Geom::Point3d.new(x.mm, y.mm, 0) }).pushpull(-2100.mm)
      placed = model.entities.add_instance(unit, Geom::Transformation.translation([43_500.mm, 0, 0]))
      signs = b.annotate_plans(model, t.merge('house' => 'Gate_Frame', 'zero_mm' => -450, 'plans' => [{ 'storey' => storey, 'levels' => [{ 'at_mm' => [1000, 1000] }], 'stairs' => [{ 'points_mm' => [[4500, 1500], [4500, 3500]] }] }]))
      arc = b.notes_group(model, 'Gate_Frame', storey).entities.grep(Sketchup::Group).find { |x| x.name == 'ANNO-SYMBOL' }.entities.grep(Sketchup::Edge).filter_map { |e| e.curve if e.curve.is_a?(Sketchup::ArcCurve) }.find { |c| (c.radius.to_mm - 800).abs < 0.1 }
      check.call('notes: the swing of a door that stands in the model', signs['to_look_at'].empty? && arc && (arc.center.x.to_mm - 4350).abs < 0.1 && (arc.center.y.to_mm - 200).abs < 0.1 && arc.vertices.map { |v| v.position.x.to_mm }.max < 4351 && arc.vertices.map { |v| v.position.y.to_mm }.max > 999, [signs, arc&.center&.to_a&.map(&:to_mm)])
      check.call('notes: level on the finished floor and the sections of the set', signs['plans'][0]['levels'].map { |l| l['level'] } == ['+0,460'] && signs['section_marks'].include?('A'), signs)
      placed.erase!
      kept = b.create_scene_set(model, t.merge('house' => 'Gate_Frame', 'elevations' => ['front'], 'views' => ['front_right'], 'sections' => [{ 'name' => 'A', 'line_mm' => [[2000, -500], [2000, 4500]] }]))
      check.call('notes: scenes keep working with them', kept['scenes'].empty? && model.pages.reject { |x| x.layers.to_a.include?(tag) }.map(&:name) == [own.name], kept)

      # The hatches and letters also hang on tags, so that they stay in Hidden Line with Color by Tag.
      holders = b.hatch_holders(model)
      told = ->(l) { l.get_attribute(b::SECTION_DICT, 'hatch_material') }
      astray = 0
      used = Hash.new(0)
      holders.each { |x| b.each_face_in(x.entities) { |f| f.material && told.(f.layer) == f.material.name ? used[f.layer.name] += 1 : astray += 1 } }
      check.call('hatch tags: every cut face and letter is on the tag of its hatch', used.size > 3 && astray.zero? && used.key?('HATCH_ANNO_INK') && kept['hatch_tags_warning'].nil?, [used, astray])
      b.update_section(model, t.merge('name' => 'Gate Hand', 'scale' => 40))
      b.update_section(model, t.merge('name' => 'Gate Hand', 'hatch_overrides' => { 'A-WALL' => { 'pattern' => 'ansi37', 'scale_mm' => 200 } }))
      marks = model.layers.map(&told).compact
      check.call('hatch tags: one tag for each hatch after changes, none left under a passing name', marks.uniq.size == marks.size && model.layers.none? { |l| l.name.start_with?('HATCH_new ') }, marks)
      colours = model.pages.to_h { |x| [x.name, x.style.name] }
      paper = model.pages.reject { |x| x.camera.perspective? }.map(&:name)
      model.pages.selected_page = own
      b.switch_technical_look(model)
      looks = model.pages.to_h { |x| [x.name, x.style.name] }
      o = model.rendering_options
      check.call('2D technical look: this scene only, in Hidden Line with the colours of the tags', looks.reject { |k, v| colours[k] == v }.keys == [own.name] && o['RenderMode'] == 1 && o['DisplayColorByLayer'] && own.rendering_options['RenderMode'] == 1, [looks[own.name], o['RenderMode'], o['DisplayColorByLayer']])
      dark = lambda do
        shot = File.join(Dir.tmpdir, 'gate_look.png')
        model.active_view.write_image(filename: shot, width: 1000, height: 700, antialias: false)
        rep = Sketchup::ImageRep.new(shot)
        rep.colors.count { |c| c.red + c.green + c.blue < 380 }
      end
      transition = model.options['PageOptions']['ShowTransition']
      model.options['PageOptions']['ShowTransition'] = false
      model.pages.selected_page = own
      with = dark.call
      hatches = model.layers.select { |l| told.(l) }
      hatches.each { |l| l.visible = false }
      without = dark.call
      hatches.each { |l| l.visible = true }
      check.call('2D technical look: hatches and letters are drawn in it', with > without * 1.2, [with, without])
      b.switch_technical_look(model)
      check.call('2D technical look: back to the style before', model.pages.to_h { |x| [x.name, x.style.name] } == colours && o['RenderMode'] == 2, o['RenderMode'])
      b.switch_technical_look(model, all: true)
      check.call('2D technical look: all scenes without perspective, and no other', model.pages.select { |x| b.technical_style?(x.style) }.map(&:name) == paper)
      b.switch_technical_look(model, all: true)
      check.call('2D technical look: all of them back', model.pages.to_h { |x| [x.name, x.style.name] } == colours, colours)
      # Undo takes the tags away: the scenes must not stay black and white without them.
      b.switch_technical_look(model, all: true)
      model.set_attribute(b::SECTION_DICT, b::HatchTags::TURN, 'before')
      b.look_undone(model)
      check.call('2D technical look: undone together with its tags', model.pages.to_h { |x| [x.name, x.style.name] } == colours && b.instance_variable_get(:@look_turns).empty?, model.pages.map { |x| x.style.name })
      cut = model.entities.grep(Sketchup::SectionPlane).find { |x| x.get_attribute(b::SECTION_DICT, 'scene') && paper.include?(x.get_attribute(b::SECTION_DICT, 'scene')) }
      model.pages.selected_page = model.pages[cut.get_attribute(b::SECTION_DICT, 'scene')]
      b.switch_technical_look(model, all: true)
      b.update_section(model, t.merge('name' => cut.name))
      check.call('2D technical look: stays when its section is drawn again', model.pages.select { |x| b.technical_style?(x.style) }.map(&:name) == paper, model.pages.map { |x| [x.name, x.style.name] })
      b.switch_technical_look(model, all: true)
      check.call('2D technical look: and goes back after that', model.pages.to_h { |x| [x.name, x.style.name] } == colours, colours)
      model.options['PageOptions']['ShowTransition'] = transition

      # 9. The 2D plan: build, change one door, then a part moved by hand in 3D is asked about before anything is drawn.
      p2 = AISketchBridge::Plan2d
      doc = { 'version' => 1, 'types' => {}, 'grids' => [], 'storeys' => [{ 'storey' => 1, 'name' => 'Tầng 1', 'base_mm' => 0, 'top_mm' => 3000 }],
              'parts' => [wall.call('Gate_PW1', 60_000, 65_000, 0, 200).merge('kind' => 'Tường 200'), wall.call('Gate_PW2', 60_000, 60_200, 200, 4000).merge('kind' => 'Tường 200'),
                          { 'id' => 'Gate_PD1', 'type' => 'door', 'kind' => 'Cửa', 'storey' => 1, 'x_from' => 61_000, 'x_to' => 61_900, 'y_from' => 0, 'y_to' => 200, 'in' => 'Gate_PW1', 'height_mm' => 2200 }] }
      one = p2.build(model, doc)
      check.call('2D plan: built as closed solids', one[:drawn] == 2 && one[:open].empty?, one)
      check.call('2D plan: nothing to do the second time', p2.build(model, doc).values_at(:drawn, :erased) == [0, 0])
      doc['parts'][2]['x_to'] = 62_000
      two = p2.build(model, doc)
      find = ->(name) { b.collect_instances_with_tr(model.entities).map(&:first).select { |e| e.name == name } }
      check.call('2D plan: a wider door draws only its wall', two[:drawn] == 1 && find.call('Gate_PW1').size == 1, two)
      find.call('Gate_PW2').first.transform!(Geom::Transformation.translation([0, 500.mm, 0]))
      doc['parts'][1]['x_to'] = 60_300
      asked = p2.build(model, doc)
      check.call('2D plan: a wall moved by hand is asked about', asked[:changed]&.map { |c| c['id'] } == ['Gate_PW2'], asked)
      check.call('2D plan: kept on request', p2.build(model, doc, 'keep')[:kept] == ['Gate_PW2'] && find.call('Gate_PW2').first.bounds.width.to_mm.round == 200)
      check.call('2D plan: drawn again on request', p2.build(model, doc, 'replace')[:drawn] == 1 && find.call('Gate_PW2').map { |e| e.bounds.width.to_mm.round } == [300])
      doc['parts'][2]['x_to'] = 62_200
      check.call('2D plan: a stroke draws only its own wall', p2.build(model, doc, 'live')[:drawn] == 1 && find.call('Gate_PW1').size == 1)
      find.call('Gate_PW2').first.transform!(Geom::Transformation.translation([0, 500.mm, 0]))
      doc['parts'][2]['x_to'] = 62_100
      check.call('2D plan: a stroke elsewhere is not held up by a part moved by hand', p2.build(model, doc, 'live')[:drawn] == 1)
      doc['parts'][1]['x_to'] = 60_400
      check.call('2D plan: a stroke on it asks, once', p2.build(model, doc, 'live')[:changed]&.size == 1 && !p2.build(model, doc, 'live', ['Gate_PW2'])[:changed])
      p2.build(model, doc, 'replace')
      check.call('2D plan: the drawing is kept in the file', p2.stored(model, p2::KEY) == doc)

      # A storey copied upwards is the user's: a wall that moves in the plan moves in the storey it was drawn in only.
      level = group.call(p2::HOUSE).entities.grep(Sketchup::Group).first
      ups = [3000, 6000].map { |z| level.parent.entities.add_instance(level.definition, Geom::Transformation.translation([0, 0, z.mm]) * level.transformation) }
      walls_in = ->(g) { b.collect_instances_with_tr(g.definition.entities).map(&:first).select { |e| e.name.start_with?('Gate_P') }.map { |e| [e.name, e.bounds.width.to_mm.round] }.sort }
      was = walls_in.call(ups[0])
      doc['parts'][1]['x_to'] = 60_250
      moved = p2.build(model, doc, 'live')
      check.call('2D plan: a changed wall leaves the copied storeys alone', moved[:drawn] == 1 && ups.all? { |g| walls_in.call(g) == was }, [was, ups.map { |g| walls_in.call(g) }])
      check.call('2D plan: and is there once in its own storey', walls_in.call(level).count { |n, _| n == 'Gate_PW2' } == 1 && walls_in.call(level).include?(['Gate_PW2', 250]), walls_in.call(level))
      check.call('2D plan: nothing counts as changed by hand after that', p2.build(model, doc).values_at(:drawn, :erased) == [0, 0])
      doc['parts'] << { 'id' => 'Gate_PC1', 'type' => 'column', 'kind' => 'Cột', 'storey' => 1, 'x_from' => 63_000, 'x_to' => 63_300, 'y_from' => 2000, 'y_to' => 2300 }
      check.call('2D plan: a new column stays out of the copies', p2.build(model, doc, 'live')[:drawn] == 1 && ups.all? { |g| walls_in.call(g) == was } && find.call('Gate_PC1').size == 1)
      ups.each(&:erase!)

      doc['storeys'][0].update('floors' => 4, 'pitch_mm' => 3120)
      2.times { p2.repeat(model, doc, 1) }
      copies = level.parent.entities.grep(Sketchup::Group).select { |g| g.get_attribute(b::PlanCheck::DICT, 'copy_of') == 1 }
      check.call('2D plan: a typical storey is copied up once, however often it is asked', copies.map { |g| ((g.bounds.min.z - level.bounds.min.z) * 25.4).round }.sort == [3120, 6240, 9360], copies.size)
      check.call('2D plan: and its copies are not taken for the drawing', p2.build(model, doc).values_at(:drawn, :erased) == [0, 0])
      doc['storeys'][0].update('base_mm' => 500, 'top_mm' => 3700, 'pitch_mm' => 3320)
      p2.build(model, doc, 'live')
      level = p2.level_of(model, doc, 1)
      copies = p2.copies_of(level.parent.entities, 1)
      check.call('2D plan: copies follow when the storey gets another height', copies.map { |g| ((g.bounds.min.z - level.bounds.min.z) * 25.4).round }.sort == [3320, 6640, 9960], copies.size)
      copies.each(&:erase!)

      # 9a. 2D and 3D follow each other: what is changed in 3D goes into the drawing, and a build leaves it alone.
      sync = b::PlanSync
      doc = { 'version' => 1, 'types' => {}, 'grids' => [], 'storeys' => [{ 'storey' => 1, 'name' => 'Tầng 1', 'base_mm' => 500, 'top_mm' => 3700 }],
              'parts' => [wall.call('Gate_Y1', 70_000, 76_000, 0, 200), wall.call('Gate_Y2', 70_000, 70_200, 200, 4000),
                          { 'id' => 'Gate_YD', 'type' => 'door', 'storey' => 1, 'x_from' => 71_000, 'x_to' => 71_900, 'y_from' => 0, 'y_to' => 200, 'in' => 'Gate_Y1', 'height_mm' => 2200 }] }
      doc, = b::PlanEdit.merge(nil, doc.slice('storeys').merge('add' => doc['parts']))
      p2.build(model, doc, 'replace')
      part = ->(d, id) { d['parts'].find { |x| x['id'] == id } }
      at = ->(d, id) { part.call(d, id)&.values_at('x_from', 'x_to', 'y_from', 'y_to') }
      check.call('2D and 3D: an untouched house changes nothing', p2.caught_up(model, doc) == doc)
      y1 = find.call('Gate_Y1').first
      y1.transform!(Geom::Transformation.translation([0, -700.mm, 0]))
      doc = p2.caught_up(model, doc)
      check.call('2D and 3D: a wall moved by hand moves in the drawing with its door', at.call(doc, 'Gate_Y1') == [70_000, 76_000, -700, -500] && at.call(doc, 'Gate_YD') == [71_000, 71_900, -700, -500], doc['parts'])
      pid = y1.persistent_id
      check.call('2D and 3D: and the build does not draw it again', p2.build(model, doc).values_at(:drawn, :changed) == [0, nil] && find.call('Gate_Y1').map(&:persistent_id) == [pid])
      check.call('2D and 3D: the plan the model is checked against knows it', !(b::PlanCheck.check(model)['fail'] || []).any? { |f| f['id'] == 'Gate_Y1' })
      house = group.call(p2::HOUSE)
      level, walls_group = y1.parent.instances.first.then { |g| [g.parent.instances.first, g] }
      house.transform!(Geom::Transformation.translation([0, 0, 250.mm]) * Geom::Transformation.rotation(ORIGIN, Z_AXIS, 30.degrees))
      check.call('2D and 3D: the whole house moved and turned changes nothing', p2.caught_up(model, doc) == doc)
      p2.plan_frame(model)
      [[house], [house, level], [house, level, walls_group]].each do |path|
        model.active_path = path
        check.call("2D and 3D: nor does an open group (#{path.size} deep)", p2.pulled(model, doc)&.first == doc)
      end
      turned = house.definition && p2.instance_variable_get(:@frames)[house.persistent_id]
      y1.transform!(turned * Geom::Transformation.translation([0, 300.mm, 0]) * turned.inverse)
      check.call('2D and 3D: a wall moved inside its open group', at.call(p2.pulled(model, doc)[0], 'Gate_Y1') == [70_000, 76_000, -400, -200], at.call(p2.pulled(model, doc)[0], 'Gate_Y1'))
      model.close_active while model.active_path
      doc = p2.caught_up(model, doc)
      check.call('2D and 3D: and after it was closed', at.call(doc, 'Gate_Y1') == [70_000, 76_000, -400, -200], at.call(doc, 'Gate_Y1'))
      p2.build(model, doc)
      house.transform!(Geom::Transformation.rotation(ORIGIN, Z_AXIS, -30.degrees) * Geom::Transformation.translation([0, 0, -250.mm]))
      y1 = find.call('Gate_Y1').first
      y1.transform!(Geom::Transformation.scaling(Geom::Point3d.new(70_000.mm, -400.mm, 500.mm), 1, 1.5, 1))
      doc = p2.caught_up(model, doc)
      check.call('2D and 3D: scaled to another thickness it keeps its sort and its door', part.call(doc, 'Gate_Y1')['kind'] == 'Tường 300' && at.call(doc, 'Gate_YD') == [71_000, 71_900, -400, -100], doc['parts'])
      p2.build(model, doc)
      twin = find.call('Gate_Y1').first.copy
      twin.transform!(Geom::Transformation.translation([0, 6000.mm, 0]))
      doc = p2.caught_up(model, doc)
      check.call('2D and 3D: a copy is a new wall with a door of its own', doc['parts'].count { |x| x['type'] == 'wall' } == 3 && doc['parts'].count { |x| x['type'] == 'door' } == 2, doc['parts'])
      check.call('2D and 3D: and stays as it is', p2.build(model, doc)[:drawn].zero? && twin.valid?)
      twin.erase!
      doc = p2.caught_up(model, doc)
      check.call('2D and 3D: deleted in 3D, gone from the drawing', doc['parts'].size == 3, doc['parts'])
      p2.build(model, doc)

      # A house the plan did not draw: read into a drawing, linked, and drawn again in its own group only where it is changed.
      own_house = model.entities.add_group
      own_house.name = 'Gate_Nha'
      solid = lambda do |name, x0, y0, x1, y1, z|
        g = own_house.entities.add_group
        g.name = name
        f = g.entities.add_face([[x0, y0], [x1, y0], [x1, y1], [x0, y1]].map { |x, y| Geom::Point3d.new(x.mm, y.mm, 0) })
        f.reverse! if f.normal.z.negative?
        f.pushpull(z.mm)
        g
      end
      long = solid.call('', 90_000, 0, 96_000, 220, 3300)
      solid.call('', 90_000, 220, 90_220, 5000, 3300)
      solid.call('Cột', 95_000, 4000, 95_300, 4300, 3300)
      solid.call('Bàn', 92_000, 2000, 93_200, 2600, 750)
      own_house.transform!(Geom::Transformation.translation([0, 0, 1000.mm]))
      long.layer = b.tag_layer!(model, 'A-WALL')
      long.material = 'red'
      solid.call('Cột to', 91_800, 2900, 93_000, 4100, 3300)
      solid.call('Tường nhỏ', 92_000, 3000, 92_800, 3100, 3300)
      seen = p2.solids_in(model, p2.links_of(model))[0].select { |f| f['solid']['box'][0] >= 89_000 && f['solid']['box'][3] <= 97_000 }
      got = sync.recognise(seen, doc)
      read = b::PlanEdit.merge(doc, got['ops'])[0]
      check.call('2D from 3D: three walls and two columns, no table', got['ops']['add'].map { |x| x['type'] }.sort == %w[column column wall wall wall], got['ops'])
      p2.instance_variable_set(:@model, model)
      p2.take_links(read, got['links'])
      count = model.entities.size
      check.call('2D from 3D: taken, nothing is drawn over it', p2.build(model, read)[:drawn].zero? && model.entities.size == count && long.valid?)
      seen = p2.plan_lines(model, { 'base_mm' => 500, 'top_mm' => 3700 }, 1400)
      inside = ->(x, y) { ->(r) { r.each_slice(2).map(&:first).minmax.then { |a, c| a <= x && x <= c } && r.each_slice(2).map(&:last).minmax.then { |a, c| a <= y && y <= c } } }
      rings = seen['cuts'].flat_map { |c| c[1] }
      check.call('section look: the cut wall and column are closed outlines at 1900', seen['cut'] == 1900 && rings.any? { |r| r.minmax && inside.call(92_400, 3050).call(r) } && at.call(doc, 'Gate_Y1').then { |x0, _, y0, _| rings.any? { |r| inside.call(x0 + 100, y0 + 100).call(r) } }, [seen['cut'], rings.size])
      table = seen['faces'].find { |z, r| z == 1750 && inside.call(92_600, 2300).call(r[0].each_slice(3).flat_map { |p| p[0, 2] }) }
      check.call('section look: the table is seen from above with four lines, and is not cut', table && table[1][0].each_slice(3).map(&:last) == [1, 1, 1, 1] && rings.none? { |r| r.each_slice(2).all? { |x, y| x.between?(92_000, 93_200) && y.between?(2000, 2600) } }, table)
      # A house without the group of the plan is cut as well, and only what shows is hatched.
      far = group.call(p2::HOUSE)
      far.name = 'Gate set aside'
      quiet = model.layers.add('Gate copies')
      twin = solid.call('Gate bản sao', 92_000, 5000, 93_000, 6000, 3300)
      twin.layer = quiet
      upstairs = model.layers.add('3_03-GATE')
      level_part = solid.call('Gate tầng', 92_000, 7000, 93_000, 8000, 3300)
      level_part.layer = upstairs
      [quiet, upstairs].each { |l| l.visible = false }
      said_now = []
      p2.define_singleton_method(:js) { |name, data| said_now << [name, data] }
      p2.instance_variable_set(:@epoch, b.model_epoch)
      p2.instance_variable_set(:@before_cut, nil)
      begin
        p2.send(:cut, { 'id' => 'VIEW-gate', 'name' => 'Gate mặt bằng', 'size' => [8000, 10_000], 'at' => [92_500, 4000], 'angle' => 0, 'base' => 500, 'cut' => 1200, 'scale' => 100 })
        plane = p2.send(:section_of, 'VIEW-gate')
        faces = model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(b::SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
        mids = faces.entities.grep(Sketchup::Group).flat_map { |g| g.entities.grep(Sketchup::Face).map { |f| f.bounds.center.transform(faces.transformation * g.transformation).to_a.first(2).map { |v| v.to_mm.round } } }
        check.call('cut from the panel: a house that stood there before is cut and hatched', mids.any? { |x, y| x == 92_500 && y == 7500 } && said_now.any? { |n, d| n == 'told' && !d['bad'] }, [mids, said_now.last])
        check.call('cut from the panel: what is off is not hatched, a storey that is off shows', mids.none? { |x, y| x == 92_500 && y == 5500 } && upstairs.visible? && !quiet.visible?, mids)
        p2.send(:uncut)
        check.call('cut from the panel: the whole house again, the storey is off as before', !upstairs.visible? && model.entities.active_section_plane.nil?)
        p2.send(:drop_cut, 'VIEW-gate')
        # The set of drawings: each line its section and scene, one that fails does not stop the rest.
        sheet = ->(id, name) { { 'id' => id, 'name' => name, 'size' => [8000, 10_000], 'at' => [92_500, 4000], 'angle' => 0, 'base' => 500, 'cut' => 1200, 'scale' => 100 } }
        p2.instance_variable_set(:@set, nil)
        said_now.clear
        model.pages.add('Gate taken')
        # Sections may take their tags from another scene than the one on screen.
        quiet.visible = true
        sun = model.shadow_info['DisplayShadows']
        model.shadow_info['DisplayShadows'] = !sun
        model.pages.add('Gate tags')
        model.shadow_info['DisplayShadows'] = sun
        quiet.visible = false
        view = p2.send(:view_now)
        like = { 'Gate tags' => p2.send(:tags_of, 'Gate tags') }
        check.call('drawing set: tags of a scene are read, the view stays', like['Gate tags'][quiet] && !quiet.visible? && model.shadow_info['DisplayShadows'] == sun && p2.send(:shown_in?, model.pages['Gate tags'], quiet) && !p2.send(:shown_in?, model.pages['Gate taken'], quiet))
        pages = model.pages.size
        p2.define_singleton_method(:visible?) { true }
        set = [sheet.call('VIEW-gate1', 'Gate P1'), sheet.call('VIEW-gate2', 'Gate taken'), { 'id' => 'CUT-gate3', 'name' => 'GT', 'a' => [92_500, -1000], 'b' => [92_500, 9000], 'look' => 'left', 'low' => 0, 'high' => 5000, 'scale' => 100, 'like' => 'Gate tags' }]
        p2.instance_variable_set(:@set, { lines: set, size: 3, made: [], renewed: [], notes: [], view: view, stairs: [], like: like })
        timer = UI.method(:start_timer)
        UI.define_singleton_method(:start_timer) { |*_a, &_b| nil }
        begin
          3.times { p2.send(:cut_next) }
        ensure
          UI.define_singleton_method(:start_timer, timer)
        end
        last = said_now.reverse.find { |n, _| n == 'told' }
        check.call('drawing set: two scenes made, the taken name is told', model.pages.size == pages + 2 && model.pages['Gate P1'] && model.pages['Mặt cắt GT-GT'] && last[1]['text'].include?('Đã tạo 2 scene') && last[1]['text'].include?('Gate taken'), last)
        tags = ->(page) { page.layers.to_a.map(&:name).grep(/\ASF-/) }
        check.call('drawing set: back to the whole house', model.entities.active_section_plane.nil? && !upstairs.visible?, tags.call(model.pages['Gate P1']))
        on_in = ->(name) { p2.instance_variable_set(:@page_tags, nil); p2.send(:shown_in?, model.pages[name], quiet) }
        check.call('drawing set: plan and section each with its own tags', !on_in.call('Gate P1') && on_in.call('Mặt cắt GT-GT'))
        p2.instance_variable_set(:@set, { lines: [sheet.call('VIEW-gate1', 'Gate P1').merge('like' => 'Gate tags')], size: 1, made: [], renewed: [], notes: [], view: view, stairs: [], like: like })
        p2.send(:cut_next)
        check.call('drawing set: a scene made before takes the tags chosen for it', on_in.call('Gate P1') && !quiet.visible? && model.shadow_info['DisplayShadows'] == sun && model.pages.size == pages + 2)
        %w[VIEW-gate1 CUT-gate3].each { |id| p2.send(:drop_cut, id) }
        ['Gate taken', 'Gate tags'].each { |n| model.pages.erase(model.pages[n]) }
        check.call('drawing set: taken away again', model.pages.size == pages - 2, model.pages.map(&:name))
      ensure
        %i[js visible?].each { |m| p2.singleton_class.send(:remove_method, m) if p2.singleton_methods(false).include?(m) }
        load File.join(ROOT, 'ai_sketch_bridge', 'plan2d.rb')
        load File.join(ROOT, 'ai_sketch_bridge', 'plan_links.rb')
        load File.join(ROOT, 'ai_sketch_bridge', 'plan_look.rb')
        p2.instance_variable_set(:@model, model)
        far.name = p2::HOUSE
        [twin, level_part].each { |e| e.erase! if e.valid? }
        [quiet, upstairs].each { |l| model.layers.remove(l) }
      end
      near = JSON.parse(JSON.generate(read))
      near['parts'] << wall.call('Gate_Y9', 90_500, 95_500, 3040, 3140)
      count = own_house.entities.size
      cut = p2.build(model, near, 'live')
      check.call('2D from 3D: a wall inside of a column stays when something is drawn beside it', own_house.entities.size == count && cut[:erased].zero? && cut[:drawn] >= 1, [cut, own_house.entities.size, count])
      p2.build(model, read)
      check.call('2D from 3D: and when that is taken out again', own_house.entities.size == count, own_house.entities.size)
      before = read
      model.start_operation('Delete', true)
      long.erase!
      model.commit_operation
      read = p2.caught_up(model, read)
      lost = before['parts'].size - read['parts'].size
      Sketchup.undo
      read = p2.caught_up(model, read)
      by_id = ->(d) { d['parts'].sort_by { |x| x['id'] } }
      check.call('2D from 3D: deleted, then undone: the same wall again', lost == 1 && by_id.call(read) == by_id.call(before) && p2.build(model, read)[:drawn].zero?, [lost, read['parts']])
      long = own_house.entities.grep(Sketchup::Group).find { |g| g.layer.name == 'A-WALL' }
      model.start_operation('Move', true)
      long.transform!(Geom::Transformation.translation([0, 400.mm, 0]))
      model.commit_operation
      read = p2.caught_up(model, read)
      Sketchup.undo
      read = p2.caught_up(model, read)
      steps = 0
      counter = Class.new(Sketchup::ModelObserver) { define_method(:onTransactionCommit) { |_| steps += 1 } }.new
      model.add_observer(counter)
      idle = p2.build(model, read)
      model.remove_observer(counter)
      check.call('2D from 3D: moved, undone, built: no step that costs the Redo', idle[:drawn].zero? && steps.zero?, [idle, steps])
      long = own_house.entities.grep(Sketchup::Group).find { |g| g.layer.name == 'A-WALL' }
      long.transform!(Geom::Transformation.translation([0, 1000.mm, 0]))
      read = p2.caught_up(model, read)
      id = got['links'].find { |l| l['entity'] == long.persistent_id.to_s }['ids'][0]
      check.call('2D from 3D: then it follows as well', at.call(read, id) == [90_000, 96_000, 1000, 1220], read['parts'])
      check.call('2D from 3D: and is left alone', p2.build(model, read)[:drawn].zero? && long.valid?)
      part.call(read, id)['x_to'] = 97_000
      wide = p2.build(model, read, 'live')
      fresh = own_house.entities.grep(Sketchup::Group).max_by { |g| g.bounds.max.x }
      box = b.world_bounds_mm(fresh, own_house.transformation)
      check.call('2D from 3D: a wall changed in the drawing is drawn in its own group, with its tag and colour', wide[:drawn] == 1 && !long.valid? && box['min'] == [90_000, 1000, 1000] && box['max'] == [97_000, 1220, 4300] && fresh.layer.name == 'A-WALL' && fresh.material&.name == 'red', [wide, box, fresh.layer.name])
      own_house.erase!
      p2.instance_variable_set(:@model, nil)

      # 9b. A small house with its foundation, lintels and the scenes of the building site.
      box = ->(id, type, x0, x1, y0, y1, more) { { 'id' => id, 'type' => type, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1 }.merge(more) }
      low = { 'storey' => 9 }
      posts = [[0, 0], [4800, 0], [0, 3800], [4800, 3800]].each_with_index
      site = posts.flat_map do |(x, y), i|
        [box.call("Gate_F#{i + 1}", 'footing', x - 300, x + 500, y - 300, y + 500, low.merge('top_mm' => -900, 'height_mm' => 300)), box.call("Gate_BC#{i + 1}", 'column', x, x + 200, y, y + 200, 'storey' => 1)]
      end
      { 'X1' => [0, 5000, 0, 200], 'X2' => [0, 5000, 3800, 4000], 'Y1' => [0, 200, 0, 4000], 'Y2' => [4800, 5000, 0, 4000] }.each do |id, at|
        site << box.call("Gate_G#{id}", 'ground_beam', *at, low.merge('top_mm' => -600, 'height_mm' => 300)) << box.call("Gate_B#{id}", 'beam', *at, 'storey' => 2, 'height_mm' => 350)
      end
      site << box.call('Gate_P1', 'plinth', 0, 5000, 0, 200, low.merge('base_mm' => -600, 'height_mm' => 450)) << box.call('Gate_S1', 'slab', 0, 5000, 0, 4000, 'storey' => 1, 'top_mm' => -50, 'height_mm' => 100) <<
        box.call('Gate_S2', 'slab', 0, 5000, 0, 4000, 'storey' => 2, 'height_mm' => 100) << box.call('Gate_BW1', 'wall', 0, 5000, 0, 200, 'storey' => 1) << box.call('Gate_BD1', 'door', 1500, 2400, 0, 200, 'in' => 'Gate_BW1', 'storey' => 1, 'height_mm' => 2200)
      raised = b.create_walls(model, t.merge('parent_path' => ['Gate_Site'], 'origin_mm' => [80_000, 0], 'parts' => site, 'blinding' => { 'thick_mm' => 100, 'edge_mm' => 100 }, 'lintels' => { 'height_mm' => 100, 'bearing_mm' => 200 },
                                             'storeys' => [{ 'storey' => 9, 'name' => 'MONG', 'base_mm' => 0, 'top_mm' => 300 }, { 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3000 }, { 'storey' => 2, 'base_mm' => 3100, 'top_mm' => 6000 }]))
      check.call('site: closed solids where they were given', raised['not_solid'].empty? && raised['off_size'].empty?, raised.slice('not_solid', 'off_size', 'to_look_at', 'others'))
      check.call('site: blinding, footings, ground beams, bricks and a lintel', raised['others'].slice('footing', 'ground_beam', 'lintel') == { 'footing' => 4, 'ground_beam' => 4, 'lintel' => 1 } && raised['others']['blinding'].to_i.positive?, raised['others'])
      top = raised['built'].select { |r| r['id'] =~ /\AGate_(S2|BX1|BC1)\z/ }.map { |r| r['z_to'] }.uniq
      check.call('site: slab, beam and column level', top == [3100], top)
      lintel = -> { b.collect_instances_with_tr(model.entities).find { |e, _| e.name == 'LT_Gate_BW1' }&.then { |e, tr| b.world_bounds_mm(e, tr).values_at('min', 'max').flatten.map(&:round) } }
      was = lintel.call
      wall_id = b.collect_instances_with_tr(model.entities).find { |e, _| e.name == 'Gate_BW1' }[0].persistent_id.to_s
      rows = b.inspect_entities(model, { 'target_ids' => [wall_id] }).then { |r| r.values.grep(Array).flatten.find { |x| x.is_a?(Hash) && x['wall'] }.dig('wall', 'openings') }
      b.edit_openings(model, t.merge('wall_id' => wall_id, 'changes' => [{ 'id' => rows[0]['id'], 'to_mm' => rows[0]['to_mm'] + 300 }]))
      check.call('site: the lintel follows a wider door', was && lintel.call && lintel.call[3] - was[3] == 300 && lintel.call[0] == was[0], [was, lintel.call, rows])
      plan = AISketchBridge::PlanCheck.check(model)
      check.call('site: the lintel is no wall out of place', plan['missing_count'].zero?, plan)

      bare = group.call('Gate_Site').entities.grep(Sketchup::Group).find { |x| x.name == 'LVL-01' }.entities.add_group
      bare.entities.add_face([0, 0, 0], [500.mm, 0, 0], [500.mm, 500.mm, 0], [0, 500.mm, 0]).pushpull(-300.mm)
      bare.transform!(Geom::Transformation.translation([82_000.mm, 2000.mm, 0]))
      bare.name = 'A-STAIR'
      before = model.pages.map(&:name)
      film = b.create_build_scenes(model, t)
      check.call('steps: scenes in the order of the site', film['scenes'].first(5).map { |n| n[6..] } == ['Bê tông lót', 'Móng', 'Dầm móng', 'Xây chân tường', 'Cổ cột'] && film['scenes'].all? { |n| model.pages[n] } && (before - model.pages.map(&:name)).empty?, film)
      check.call('steps: a group named like a tag gets it', film['tagged_by_name'] == { 'A-STAIR' => 1 } && b.tag_key(bare.layer) == 'A-STAIR', film['tagged_by_name'])
      off = ->(name) { model.pages[name].layers.map { |l| b.tag_key(l) } }
      feet = film['scenes'][1]
      last = film['scenes'].grep(/\ATC/).last
      check.call('steps: only what stands there by then', (%w[S-GROUND-BEAM S-COLUMN A-WALL LVL-01] - off.call(feet)).empty? && (off.call(feet) & %w[S-FOOTING S-BLINDING LVL-MONG]).empty? && (off.call(last) & %w[S-COLUMN A-WALL LVL-01 LVL-MONG S-FOOTING]).empty?, [off.call(feet), off.call(last)])
      kind = ->(name) { found = nil; b.collect_instances_with_tr(model.entities).each { |e, _| found ||= e if e.name == name && e.get_attribute('AISketchBridge', 'build_color') }; found }
      check.call('steps: one colour for a sort of part', kind.call('S-COLUMN')&.material&.name == 'TC S-COLUMN' && kind.call('S-SLAB')&.material&.name == 'TC S-SLAB', film['painted_groups'])
      body = model.layers['I-BODY-3D'] || model.layers.add('I-BODY-3D')
      body.visible = false
      twice = b.create_build_scenes(model, t)
      check.call('steps: furniture stays, also when a plan is on screen', twice['scenes'].none? { |n| off.call(n).include?('I-BODY-3D') }, twice['scenes'].select { |n| off.call(n).include?('I-BODY-3D') })
      body.visible = true
      check.call('steps: replaced the second time', twice['scenes'] == film['scenes'] && twice['replaced'] == film['scenes'].size && model.pages.size == before.size + film['scenes'].size, twice)
      b.create_build_scenes(model, t.merge('steps' => false, 'parts' => false, 'colors' => false))
      left = b.collect_instances_with_tr(model.entities).count { |e, _| e.material&.name.to_s.start_with?('TC ') }
      check.call('steps: the colours come off again', left.zero? && model.pages[last], left)
      bare.erase!

      # A wall that turns two corners, 30 degrees off the axes, in a group that is moved: doors and a window in two
      # stretches, one changed, all taken out again.
      b.create_extrusions(model, t.merge('profiles' => [{
        'name' => 'Gate_Bent', 'plane' => 'XY', 'origin_mm' => [0, 0, 0], 'depth_mm' => 3000,
        'points_mm' => [[0, 0], [5000, 0], [5000, 4000], [2000, 4000], [2000, 3800], [4800, 3800], [4800, 200], [0, 200]]
      }]))
      bent = group.call('Gate_Bent')
      bent.transform!(Geom::Transformation.translation([-30_000.mm, 30_000.mm, 120.mm]) * Geom::Transformation.rotation(ORIGIN, Z_AXIS, 30.degrees))
      whole = bent.volume
      faces = bent.entities.grep(Sketchup::Face).size
      stretch = ->(mm) { b.read_walls(bent, IDENTITY).find { |w| (w[:length] - mm).abs < 1 } }
      check.call('bent wall: a stretch for each side', b.read_walls(bent, IDENTITY).map { |w| w[:length].round }.sort == [2800, 3600, 4800], b.read_walls(bent, IDENTITY).map { |w| w[:length] })
      put = lambda do |mm, list|
        wall = stretch.call(mm)
        now = b::WallOpenings.number(list.call(wall[:state]))
        b.rebuild_wall(model, bent, IDENTITY, wall, now, *b.checked_rings(wall, now))
      end
      open = ->(s, *a) { b::WallOpenings.fresh(*a, s[:base]) }
      gone = -> { ((whole - bent.volume) * 25.4**3).round(-4) }
      put.call(4800, ->(s) { [open.call(s, 1000.0, 900, 2200, 0), open.call(s, 2600.0, 1200, 1400, 900)] })
      quality.call('bent wall, door and window', 'Gate_Bent')
      check.call('bent wall: as much taken out as the openings are', (gone.call - (900 * 2200 + 1200 * 1400) * 200).abs <= 20_000, gone.call)
      put.call(3600, ->(s) { [b::WallOpenings.reshape(open.call(s, 1000.0, 1000, 2400, 0), 'half_round', s[:base])] })
      quality.call('bent wall, arched door in the next side', 'Gate_Bent')
      put.call(2800, ->(s) { [open.call(s, 300.0, 900, 2200, 0), b::WallOpenings.reshape(open.call(s, 1500.0, 800, 800, 1200), 'round', s[:base])] })
      quality.call('bent wall, door and circle', 'Gate_Bent')
      put.call(4800, ->(s) { [open.call(s, 700.0, 1400, 2300, 0), s[:openings][1]] })
      quality.call('bent wall, wider door', 'Gate_Bent')
      check.call('bent wall: read again', stretch.call(4800)[:state][:openings].map { |o| o.values_at(:kind, :from, :to, :head).map { |v| v.is_a?(Numeric) ? v.round : v } } == [['door', 700, 2100, 2300], ['window', 2600, 3800, 2300]], stretch.call(4800)[:state][:openings].map { |o| o.values_at(:kind, :from, :to, :head) })
      [4800, 3600, 2800].each { |mm| put.call(mm, ->(_) { [] }) }
      check.call('bent wall: all filled, as it was drawn', bent.manifold? && gone.call.zero? && bent.entities.grep(Sketchup::Face).size == faces, [gone.call, bent.entities.grep(Sketchup::Face).size, faces])
      # Walls round a room: the first door opens the ring, the second cuts it in two.
      b.create_extrusions(model, t.merge('profiles' => [{
        'name' => 'Gate_Ring', 'plane' => 'XY', 'origin_mm' => [-50_000, 30_000, 0], 'depth_mm' => 3000,
        'points_mm' => [[0, 0], [5000, 0], [5000, 4000], [0, 4000]], 'holes_mm' => [[[200, 200], [4800, 200], [4800, 3800], [200, 3800]]]
      }]))
      bent = group.call('Gate_Ring')
      side = ->(k) { b.read_walls(bent, IDENTITY).select { |w| w[:along].x > 0.9 }.sort_by { |w| w[:origin].y }[k] }
      2.times do |k|
        wall = side.call(k)
        now = [open.call(wall[:state], 1000.0, 900, 2200, 0)]
        b.rebuild_wall(model, bent, IDENTITY, wall, now, *b.checked_rings(wall, now))
        quality.call("walls round a room, door #{k + 1}", 'Gate_Ring') if k.zero?
      end
      check.call('walls round a room: both doors read again', [0, 1].map { |k| side.call(k)[:state][:openings].size } == [1, 1] && bent.entities.grep(Sketchup::Edge).none? { |e| e.faces.size != 2 }, bent.entities.grep(Sketchup::Edge).count { |e| e.faces.size != 2 })

      # 10. No sample runs into another.
      cl = b.check_clashes(model, t)
      check.call('no clashes between samples', cl['clash_count'].zero?, cl['clashes']&.map { |c| [c['a']['path'], c['b']['path']] })
      check.call('clash check measured solids', cl['method'] == 'solid_intersection', cl['method'])

      # 11. Tags written with a dot and back: the scenes still show and hide the same parts.
      tag_names = -> { model.layers.map(&:name) }
      if dots
        twice = model.layers.select { |l| l.name == b.tag_key(l) && b::TagNames.dotted(l.name) != l.name }.map(&:name)
        check.call('dot names: no tool made a second tag with a hyphen', twice.empty?, twice)
      else
        shown = -> { model.pages.map { |x| x.layers.to_a.map { |l| l.persistent_id }.sort } }
        before = [tag_names.call, shown.call]
        told = b.setup_tags('naming' => 'dot')
        dotted = tag_names.call
        check.call('tag names: written with a dot', dotted.include?('A. WALL') && dotted.none? { |n| n == 'A-WALL' } && told['naming']['kept_name_taken'].nil?, [told['naming'], dotted.grep(/\A[A-Z]-/)])
        check.call('tag names: the scenes keep what they show', shown.call == before[1])
        check.call('tag names: the file is known as dotted', b::TagNames.standard(dotted - ['Layer0', 'Untagged']) == 'ifc_dot')
        Sketchup.undo
        check.call('tag names: one Undo takes it back', tag_names.call == before[0], tag_names.call - before[0])
        b.setup_tags('naming' => 'dot')
        b.setup_tags('preset' => 'ifc_bim')
        check.call('tag names: a preset follows the dots', tag_names.call.include?('M. BOILER') && tag_names.call.none? { |n| n.match?(/\A(A|M|LVL)-(?!SEAM|SECTION)/) }, tag_names.call.grep(/\A(A|M|LVL)-/))
        b.setup_tags('naming' => 'hyphen')
        check.call('tag names: back to the hyphen', (before[0] - tag_names.call).empty? && tag_names.call.include?('M-BOILER'), before[0] - tag_names.call)
      end

      # 12. The folders of the preset, in a file that still has those of 1.32.0.
      wall = b.tag_layer!(model, 'A-WALL')
      model.layers.add_folder('04 Architecture').add_layer(wall)
      other = model.layers[dots ? 'A-CHIMNEY' : 'A. CHIMNEY'] || model.layers.add(dots ? 'A-CHIMNEY' : 'A. CHIMNEY')
      one = model.layers[dots ? 'A. CHIMNEY' : 'A-CHIMNEY']
      model.layers.remove(one) if one
      mine = model.layers.add_folder('06 Structure')
      mine.add_layer(model.layers.add('Gate own tag'))
      (model.layers.folders.find { |f| f.name.start_with?('(S)') } || model.layers.add_folder('(S)')).name = '(S) Gate'
      b.setup_tags('preset' => 'ifc_bim')
      folders = model.layers.folders.map(&:name)
      check.call('tag folders: as in the preset, none twice', (b::IFC_BIM_FOLDERS.map { |f| f['name'] } - ['(S) STRUCTURAL'] - folders).empty? && folders.uniq.size == folders.size && folders.none? { |n| n == '(S) STRUCTURAL' }, folders)
      check.call('tag folders: a tag written the other way is taken, not doubled', other.valid? && other.folder&.name == '(A) ARCHITECTURAL' && model.layers.count { |l| b.tag_key(l) == 'A-CHIMNEY' } == 1, model.layers.map(&:name).grep(/CHIMNEY/))
      check.call('tag folders: the tags moved, the old folder is gone, one with a tag of the user stays', wall.folder.name == '(A) ARCHITECTURAL' && !folders.include?('04 Architecture') && folders.include?('06 Structure'), folders)
    rescue StandardError => e
      check.call('gate ran to the end', false, "#{e.class}: #{e.message} @ #{e.backtrace.first(3).join(' | ')}")
    end
    failed = results.reject { |r| r['pass'] }
    File.write(OUT, JSON.pretty_generate('sketchup' => Sketchup.version, 'passed' => failed.empty?, 'failed' => failed.size, 'checks' => results))
    puts "Geometry gate: #{failed.empty? ? 'PASS' : "#{failed.size} FAILED"} -> #{OUT}"
    return unless ENV['GATE_QUIT'] == '1'

    # Drop the samples first, or SketchUp stops at its save question instead of closing.
    model.close(true)
    Sketchup.quit
  end
end

UI.start_timer(3, false) { AISketchBridgeGate.run }
