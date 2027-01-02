module AISketchBridge
  # The scenes of a drawing set, from the storeys of a house: a plan of every storey, the roof, the elevations, the sections the
  # user names and views from outside. Every cut comes as a pair, one flat for the drawing and one in perspective on the same cut.
  # What to show is worked out in plain Ruby: tests/test_scene_set.rb.
  module SceneSet
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[SIDES CORNERS MAX_CUTS EDGE PAPER EVEN_LIGHT DAYLIGHT].each { |c| remove_const(c) if const_defined?(c, false) }
    SIDES = { 'front' => ['MĐ trước', [0, -1, 0]], 'back' => ['MĐ sau', [0, 1, 0]], 'left' => ['MĐ trái', [-1, 0, 0]], 'right' => ['MĐ phải', [1, 0, 0]] }.freeze
    CORNERS = { 'front_right' => ['PC trước phải', [1, -1.4, 0.5]], 'front_left' => ['PC trước trái', [-1, -1.4, 0.5]], 'back_right' => ['PC sau phải', [1, 1.4, 0.5]], 'back_left' => ['PC sau trái', [-1, 1.4, 0.5]] }.freeze
    PAPER = { 'DrawHorizon' => false, 'DrawGround' => false, 'DisplaySectionPlanes' => false }.freeze # look of the flat scenes
    # A room cut open lies in the dark otherwise: light from above on every face, without cast shadows.
    EVEN_LIGHT = { 'UseSunForAllShading' => false, 'Light' => 80, 'Dark' => 45, 'DisplayShadows' => false }.freeze # elevations and cuts: no side lies in the shade
    DAYLIGHT = { 'UseSunForAllShading' => true, 'Light' => 80, 'Dark' => 60, 'DisplayShadows' => false }.freeze
    MAX_CUTS = 20
    EDGE = 1500.0 # mm of paper left around the house

    class << self
      # floors: { storey name => level }, box: [x0, y0, z0, x1, y1, z1] of the house, both in the mm the request counts in.
      # Returns the scenes in order: { name:, pair:, kind: 'view', 'elevation', 'roof', 'plan' or 'section', ... }.
      def list(request, floors, box)
        lines = sections(request['sections'])
        cut = cut_height(request)
        views = pick(request, 'views', CORNERS, %w[front_right back_left]).map { |k| { name: CORNERS[k][0], kind: 'view', direction: CORNERS[k][1] } }
        flat = pick(request, 'elevations', SIDES, SIDES.keys).map { |k| { name: SIDES[k][0], kind: 'elevation', direction: SIDES[k][1] } }
        wanted = pick(request, 'storeys', floors, floors.keys) - over_top(request, floors, box)
        plans = wanted.sort_by { |n| floors[n] }.map do |n|
          { name: "MB #{n}"[0, 50], kind: 'plan', storey: n, level: floors[n] + cut, crop: [[box[0] - EDGE, box[1] - EDGE], [box[3] + EDGE, box[4] + EDGE]] }
        end
        roof = request['roof'] == false ? [] : [{ name: 'MB mái', kind: 'roof', direction: [0, 0, 1] }]
        cuts = plans + lines.map { |s| section(s, box) }
        raise ArgumentError, "At most #{MAX_CUTS} plans and sections in one call; this one has #{cuts.size}. Name the storeys." if cuts.size > MAX_CUTS

        cuts.each { |c| c[:pair] = "#{c[:name]} - PC" }
        all = views + flat + roof + cuts
        raise ArgumentError, 'Nothing to make: every list is empty.' if all.empty?

        twice = all.flat_map { |v| v.values_at(:name, :pair).compact }.tally.select { |_, n| n > 1 }.keys
        raise ArgumentError, "These scene names come twice: #{twice.join(', ')}." if twice.any?

        all
      end

      # A tiled roof, a lift pit or a railing is no wall or slab, and reaches past the frame. box of the frame, and the boxes of what
      # else is drawn: those that lie within the plan of the house and its eaves make it taller or deeper, a site or a tree does not.
      def whole_height(box, others)
        own = others.select { |o| [0, 1].all? { |k| o[k] >= box[k] - EDGE && o[k + 3] <= box[k + 3] + EDGE } }
        [*box[0, 2], [box[2], *own.map { |o| o[2] }].min, *box[3, 2], [box[5], *own.map { |o| o[5] }].max]
      end

      # Storeys whose plan would be cut above the house, such as a roof slab: the roof scene shows them.
      def over_top(request, floors, box)
        floors.select { |_, level| level + cut_height(request) >= box[5] }.keys
      end

      # Points from the middle of a box, seen along back with up on top: the height that shows them all in a picture of this
      # width to height, and a tenth more.
      def picture_height(points, back, up, ratio)
        right = [up[1] * back[2] - up[2] * back[1], up[2] * back[0] - up[0] * back[2], up[0] * back[1] - up[1] * back[0]]
        wide, high = [right, up].map { |axis| points.map { |p| p.zip(axis).sum { |a, b| a * b } }.minmax.then { |a, b| b - a } }
        [high, wide / ratio].max * 1.1
      end

      # How far from the middle an eye must stand, looking level or down along back, to see all points and a tenth more.
      def eye_distance(points, back, ratio, half)
        flat = Math.hypot(back[0], back[1])
        right = [-back[1] / flat, back[0] / flat, 0]
        up = [-back[2] * back[0] / flat, -back[2] * back[1] / flat, flat]
        points.map do |p|
          deep, wide, high = [back, right, up].map { |axis| p.zip(axis).sum { |a, b| a * b } }
          deep + ([high.abs, wide.abs / ratio].max * 1.1 / half)
        end.max
      end

      private

      def cut_height(request)
        cut = request['cut_height_mm'] || 1200
        raise ArgumentError, 'cut_height_mm must be between 1 and 10000.' unless cut.is_a?(Numeric) && cut.between?(1, 10_000)

        cut
      end

      def pick(request, key, known, usual)
        list = request.key?(key) ? request[key] : usual
        raise ArgumentError, "#{key} must be a list of #{known.keys.join(', ')}." unless list.is_a?(Array) && list.uniq.size == list.size && (list - known.keys).empty?

        list
      end

      def sections(list)
        list ||= []
        good = list.is_a?(Array) && list.all? do |s|
          s.is_a?(Hash) && (s.keys - %w[name line_mm look]).empty? && s['name'].is_a?(String) && (1..40).cover?(s['name'].strip.size) && [nil, 'left', 'right'].include?(s['look']) &&
            s['line_mm'].is_a?(Array) && s['line_mm'].size == 2 && s['line_mm'].all? { |p| p.is_a?(Array) && p.size == 2 && p.all? { |v| v.is_a?(Numeric) && v.finite? } }
        end
        raise ArgumentError, 'Each section needs name and line_mm, two points [x, y] in plan mm, and may have look: left or right.' unless good

        list
      end

      def section(spec, box)
        a, b = spec['line_mm']
        long = Math.hypot(b[0] - a[0], b[1] - a[1])
        raise ArgumentError, "Section #{spec['name']}: the points of line_mm must be at least 1 mm apart." if long < 1

        run = [(b[0] - a[0]) / long, (b[1] - a[1]) / long]
        ends = [box[0], box[3]].product([box[1], box[4]]).map { |x, y| [x - a[0], y - a[1]] }
        across = ends.map { |x, y| run[0] * y - run[1] * x }
        raise ArgumentError, "Section #{spec['name']} does not go through the house." unless across.min.negative? && across.max.positive?

        along = ends.map { |x, y| x * run[0] + y * run[1] }.minmax
        { name: "MC #{spec['name'].strip}", kind: 'section', line: [a, b], look: spec['look'] || 'left',
          crop: [[along[0] - EDGE, box[2] - EDGE], [along[1] + EDGE, box[5] + EDGE]] }
      end
    end
  end

  def self.create_scene_set(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    ensure_root_editing_context(model)
    house, rows = finish_house(model, request['house'])
    solids, floors, = finish_frame(model, rows)
    place = path_transform(model, [house].compact)
    raise ArgumentError, "#{house} was turned. Its elevations and plans would stand askew: make the scenes before turning it, or use create_section." unless place.xaxis.samedirection?(X_AXIS) && place.zaxis.samedirection?(Z_AXIS)

    lows, highs = solids.map { |s| s[:box] }.then { |b| [b.map { |x| x[0, 3] }.transpose.map(&:min), b.map { |x| x[3, 3] }.transpose.map(&:max)] }
    list = SceneSet.list(request, floors, frame = lows + highs)
    tall = SceneSet.whole_height(frame, drawn_boxes(model, place, rows.first['origin'] || [0, 0], frame))
    lows[2], highs[2] = tall.values_at(2, 5)
    list.each { |v| v[:crop] = [[v[:crop][0][0], tall[2] - SceneSet::EDGE], [v[:crop][1][0], tall[5] + SceneSet::EDGE]] if v[:kind] == 'section' }
    # Paper for the grid lines and dimensions around a plan, and a little more.
    list.each do |v|
      cover = v[:storey] && notes_cover(model, house, v[:storey]) or next
      v[:crop] = [v[:crop][0].zip(cover[0, 2]).map { |a, b| [a, b - 500].min }, v[:crop][1].zip(cover[2, 2]).map { |a, b| [a, b + 500].max }]
    end
    hidden = { flat: validate_tags(model, request['hide_tags_2d']), deep: validate_tags(model, request['hide_tags_3d']) | model.layers.select { |l| tag_key(l).start_with?('ANNO-') } }
    # Pieces from the user's library: a plan shows their lines, everything else their bodies.
    symbol, body = object_tags(model)
    hidden[:plan] = hidden[:flat] | [body].compact
    hidden[:flat] |= [symbol].compact
    hidden[:deep] |= [symbol].compact
    # Grid lines, dimensions and names of a storey: only its own flat plan shows them.
    hidden.each_value { |l| l.concat(note_tags(model) - l) }
    planes = model.entities.grep(Sketchup::SectionPlane).to_h { |s| [s.name, s] }
    # What is there already keeps its scene; only its cut faces are drawn again.
    old, fresh = list.partition { |v| model.pages[v[:name]] }
    taken = fresh.flat_map { |v| [v[:pair] && model.pages[v[:pair]] && v[:pair], v[:pair] && planes[v[:name]] && v[:name]] }.compact
    raise ArgumentError, "These names are in use already, by a scene or a section plane: #{taken.join(', ')}. Rename or delete them first." if taken.any?

    bare = old.select { |v| v[:pair] && !planes[v[:name]] }.map { |v| v[:name] }
    raise "These scenes lost their section: #{bare.join(', ')}. If Undo took it away, SketchUp cannot save this file any more: tell the user to close it without saving and open the copy or the last saved file." if bare.any?

    old = old.filter_map { |v| planes[v[:name]] if v[:pair] }
    raise 'Save the model once first (File > Save), then call again: SketchUp cannot copy a model that was never saved, and that copy is the way back if somebody undoes this step.' if model.path.empty? && fresh.any? { |v| v[:pair] }

    raise ArgumentError, 'flat_look must be colour or technical.' unless [nil, 'colour', 'technical'].include?(request['flat_look'])

    technical = request['flat_look'] == 'technical'
    fill = section_fill_of(request)
    pen = section_pen({ 'scale' => 100 }.merge(request.slice('scale', 'cut_line_mm')))
    names = fresh.flat_map { |v| [v[:name], v[:pair]].compact }
    raise 'User declined in SketchUp.' unless confirm_edit("Make #{names.size} scenes of #{house || 'this model'}#{" and draw #{old.size} cuts again" if old.any?}?\n\n#{names.first(30).join("\n")}\n\nTo take a section away later, delete its scene and the section. Do not use Undo for it: SketchUp could not save the file any more. A copy with the scenes is kept beside the file.")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    at = ->(x, y, z) { Geom::Point3d.new(x.mm + (rows.first['origin'] || [0, 0])[0].mm, y.mm + (rows.first['origin'] || [0, 0])[1].mm, z.mm).transform(place) }
    box = Geom::BoundingBox.new.add(at.(*lows), at.(*highs))
    cuts = fresh.select { |v| v[:pair] }
    redrawn = {}
    model.start_operation('Create Scene Set', true)
    begin
      # Cuts made before the first piece was placed do not know its tags yet.
      old.each { |sp| sp.set_attribute(SECTION_DICT, 'scene_tags', Array(sp.get_attribute(SECTION_DICT, 'scene_tags')) | [body.name]) } if body
      old.each { |sp| redrawn[sp.name] = rebuild_section(model, sp, sp.get_attribute(SECTION_DICT, 'fill') || fill) }
      cuts.each do |v|
        origin, normal, crop = scene_cut(v, at)
        v[:plane], v[:layer], v[:faces] = place_section(model, name: v[:name], kind: v[:kind], origin: origin, normal: normal, crop: crop, fill: fill, pen: pen, extra: [{ hide: hidden.values.flatten.uniq }])
        # Cut faces of parts on a tag that one of the pair hides go on a tag of their own, switched with the part.
        # Its frame is seen only where the section is.
        v[:plane].layer = v[:layer]
      end
      if fresh.any?
        model.entities.active_section_plane = nil
        show_only_tag(model, nil)
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    tags = ->(page, kind) { hidden.values.flatten.uniq.each { |l| page.set_visibility(l, !hidden[kind].include?(l)) } }
    look = { 'DisplaySectionPlanes' => false }
    line = cuts.map { |v| v[:faces]['cut_line_mm'] }.compact.first
    # The one in perspective first: it takes over the sky and ground on screen, the flat one goes without.
    looks = { deep: -> { use_cut_style(model, line, '3D', look) }, flat: -> { technical ? use_technical_style(model, line) : use_cut_style(model, line, '2D', SceneSet::PAPER.merge('BackgroundColor' => Sketchup::Color.new(255, 255, 255))) } }
    outside, flat = (fresh - cuts).partition { |v| v[:kind] == 'view' }
    outside.each do |v|
      aim_outside(model.active_view, box, Geom::Vector3d.new(*v[:direction]).normalize)
      tags.call(by_daylight(model) { model.pages.add(v[:name]) }, :deep)
    end
    styles = fresh.size > outside.size ? %i[deep flat].map { |k| looks[k].call } : []
    flat.each do |v|
      up = v[:kind] == 'roof' ? Y_AXIS : Z_AXIS
      back = Geom::Vector3d.new(*v[:direction])
      frame_box(model.active_view, { direction: v[:direction], up: up.to_a, perspective: false }, box)
      model.active_view.camera.height = seen_height(model.active_view, box, back, up)
      tags.call(by_daylight(model, SceneSet::EVEN_LIGHT) { model.pages.add(v[:name]) }, :flat)
    end
    cuts.each { |v| cut_scenes(model, v, box, looks, tags) }
    first = fresh.first && model.pages[fresh.first[:name]]
    model.pages.selected_page = first if first
    # Undo takes sections away only when this call made some.
    copy = copy_with_scenes(model) if cuts.any?
    missing = (cuts.map { |v| v[:faces] } + redrawn.values).flat_map { |r| r['missing_hatch_materials'] || [] }.uniq
    { 'scenes' => names, 'cuts_drawn_again' => redrawn.keys, 'without_cut_faces' => (cuts.select { |v| v[:faces]['empty_cut'] }.map { |v| v[:name] } + redrawn.select { |_, r| r['empty_cut'] }.keys), 'missing_hatch_materials' => missing, 'hatch_tags_warning' => (cuts.map { |v| v[:faces] } + redrawn.values).filter_map { |r| r['hatch_tags_warning'] }.first,
      'plans_left_out_above_the_house' => SceneSet.over_top(request, floors, frame), 'styles' => styles.map { |x| x['style'] }, 'style_warning' => styles.map { |x| x['style_warning'] }.compact.first, 'copy_with_scenes' => copy, 'copy_warning' => (cuts.any? && copy.nil? ? 'No copy could be written. Tell the user to save the file now, before anything else.' : nil), 'paper_size_mm' => cuts.to_h { |v| [v[:name], crop_sizes(v[:plane])['paper_size_mm']] }, 'seams_hidden' => !model.layers[SEAM_TAG].nil?,
      'note' => 'MB plans, MĐ elevations, MC sections, PC perspectives; a name with - PC is the same cut in perspective. After the model changed, call it again: the scenes stay and their cuts are drawn again. ' \
                'Tell the user to delete a section with its scenes, not to undo past this step: after Undo SketchUp 2025 cannot save the file any more. Tell the user where copy_with_scenes is.' }
  end

  # Boxes of the groups that are drawn, in mm of the plan. A group that holds more than the house, such as a storey with its
  # yard, is opened, a few levels deep.
  def self.drawn_boxes(model, place, origin, frame)
    back = place.inverse
    out = []
    walk = lambda do |entities, tr, depth|
      entities.each do |e|
        next unless (e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)) && !e.hidden? && e.layer.visible?
        next if tag_key(e.layer).match?(/\A(ANNO|A-SECTION|SECTION)/) || e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'key_board')

        pts = (0..7).map { |i| p = e.bounds.corner(i).transform(tr).transform(back); [p.x.to_mm - origin[0], p.y.to_mm - origin[1], p.z.to_mm] }
        box = pts.transpose.map(&:min) + pts.transpose.map(&:max)
        if depth < 3 && SceneSet.whole_height(frame, [box]) == frame && (box[2] < frame[2] || box[5] > frame[5])
          walk.call(e.definition.entities, tr * e.transformation, depth + 1)
        else
          out << box
        end
      end
    end
    walk.call(model.entities, IDENTITY, 0)
    out
  end

  # Plane and crop of a plan or a section of the set, in the model.
  def self.scene_cut(view, at)
    if view[:kind] == 'plan'
      low, high = view[:crop].map { |x, y| at.(x, y, view[:level]) }
      corners = [low, high].map { |p| [p.x.to_mm, p.y.to_mm] }
      return [Geom::Point3d.new(0, 0, low.z), Z_AXIS.reverse, section_crop(corners, ORIGIN, X_AXIS, Y_AXIS)]
    end
    a, b = view[:line].map { |x, y| at.(x, y, 0) }
    origin, normal, along = section_line([a.x.to_mm, a.y.to_mm], [b.x.to_mm, b.y.to_mm], view[:look])
    lift = a.z.to_mm
    [origin, normal, section_crop(view[:crop].map { |u, z| [u, z + lift] }, origin, along, Z_AXIS)]
  end

  # What the block makes keeps the light of a clear day, or the one given; the view gets its own light back.
  def self.by_daylight(model, wanted = SceneSet::DAYLIGHT)
    light = model.shadow_info
    before = [*wanted.keys, 'ShadowTime'].to_h { |k| [k, light[k]] }
    wanted.each { |k, v| light[k] = v }
    light['ShadowTime'] = Time.utc(Time.now.year, 6, 21, 11)
    yield
  ensure
    before.each { |k, v| light[k] = v }
  end

  # The two scenes of a cut. Outside of the step that made it, as in create_section.
  def self.cut_scenes(model, view, box, looks, tags)
    sp = view[:plane]
    model.start_operation('Show Section', true, false, true)
    sp.activate
    show_only_tag(model, view[:layer].name)
    model.commit_operation
    aim_section(model, sp)
    looks[:flat].call
    flat = by_daylight(model, SceneSet::EVEN_LIGHT) { add_section_scene(model, view[:name], view[:layer], []) }
    tags.call(flat, view[:kind] == 'plan' ? :plan : :flat)
    show_own_notes(model, flat)
    # The pattern of the floors would lie under the lines and texts of the drawing.
    paved = tag_layer(model, 'A-FINISH-FLOOR')
    if paved && view[:kind] == 'plan'
      flat.set_visibility(paved, false)
      # On the scene on screen this switched it off in the view as well, and the next scenes would take that over.
      paved.visible = true
    end
    looks[:deep].call
    aim_deep(model.active_view, sp, box)
    deep = by_daylight(model) { add_section_scene(model, view[:pair], view[:layer], []) }
    tags.call(deep, :deep)
    watch_section(model, sp, [flat, deep])
  end

  # From outside in perspective, as near as shows the whole house.
  def self.aim_outside(view, box, back)
    points = (0..7).map { |i| (box.corner(i) - box.center).to_a }
    away = SceneSet.eye_distance(points, back.to_a, view.vpwidth.to_f / [view.vpheight, 1].max, Math.tan(35.0.degrees / 2))
    camera = Sketchup::Camera.new(box.center.offset(back, away), box.center, Z_AXIS, true)
    camera.fov = 35.0
    view.camera = camera
  end

  # Straight at the cut in perspective, near enough for the house to fill the picture.
  def self.aim_deep(view, plane, box)
    origin, normal = plane_of(plane)
    back = normal.reverse.normalize
    up = back.z.abs > 0.999 ? Y_AXIS : Z_AXIS
    middle = box.center.project_to_plane([origin, normal])
    away = seen_height(view, box, back, up) / (2 * Math.tan(35.0.degrees / 2))
    camera = Sketchup::Camera.new(middle.offset(back, away), middle, up, true)
    camera.fov = 35.0
    view.camera = camera
  end

  # Height of a picture that shows the whole box from this direction, with a small edge.
  def self.seen_height(view, box, back, up)
    SceneSet.picture_height((0..7).map { |i| (box.corner(i) - box.center).to_a }, back.to_a, up.to_a, view.vpwidth.to_f / [view.vpheight, 1].max)
  end

  # A copy beside the model, made while its scenes and sections are whole: the way back when Undo has broken the file.
  def self.copy_with_scenes(model)
    # The time keeps an older copy that somebody went on working in.
    path = File.join(File.dirname(model.path), "#{File.basename(model.path, '.*')} - ban sao co scene #{Time.now.strftime('%Y-%m-%d %H%M%S')}.skp").tr('\\', '/')
    return unless model.save_copy(path)

    (@scene_copies ||= {})[model.object_id] = path
  rescue StandardError
    nil
  end
end
