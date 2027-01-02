module AISketchBridge
  # A house taken apart the way it is built: one scene for every step on site, each with what stood there before, and one scene for
  # every sort of part on its own. Tags do all of it, so nothing is copied. Worked out in plain Ruby: tests/test_build_steps.rb.
  module BuildSteps
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[BELOW FRAME LATER PARTS COLORS KIND AROUND MARK].each { |c| remove_const(c) if const_defined?(c, false) }
    BELOW = [['Bê tông lót', %w[S-PILE S-BLINDING]], ['Móng', %w[S-FOOTING]], ['Dầm móng', %w[S-GROUND-BEAM]], ['Bể, hố', %w[S-TANK S-PIT]], ['Xây chân tường', %w[A-PLINTH]]].freeze
    FRAME = %w[S-COLUMN S-WALL S-BEAM S-SLAB S-STAIR S-PLATE S-REBAR].freeze
    LATER = [['Cầu thang', %w[A-STAIR A-RAMP]], ['Xây tường, lanh tô', %w[A-WALL A-PARTITION S-LINTEL A-PARAPET]], ['Mái', %w[A-ROOF A-CHIMNEY]],
             ['Lát sàn', %w[A-FINISH-FLOOR A-FINISH-SKIRTING]], ['Hoàn thiện tường, trần, mái', %w[A-FINISH-WALL A-FINISH-CEILING A-FINISH-ROOF I-MOLDING A-MOULDING]],
             ['Cửa', %w[A-OPENING A-DOOR A-WINDOW A-WALL-CURTAIN A-SHADING]], ['Lan can', %w[A-RAILING]]].freeze
    PARTS = [['Móng', BELOW.flat_map(&:last)], ['Cột, dầm', %w[S-COLUMN S-BEAM S-WALL S-LINTEL]], ['Sàn', %w[S-SLAB S-PLATE]], ['Tường xây', %w[A-PLINTH A-WALL A-PARTITION A-PARAPET]],
             ['Cầu thang', %w[S-STAIR A-STAIR A-RAMP A-RAILING]], ['Mái', %w[A-ROOF A-CHIMNEY A-FINISH-ROOF]], ['Lớp hoàn thiện', %w[A-FINISH-FLOOR A-FINISH-SKIRTING A-FINISH-WALL A-FINISH-CEILING I-MOLDING A-MOULDING]],
             ['Cửa', %w[A-DOOR A-WINDOW A-WALL-CURTAIN A-SHADING]]].freeze
    # One colour for a sort of part, to tell them apart while the finishes are off.
    COLORS = { 'S-BLINDING' => [238, 226, 150], 'S-FOOTING' => [150, 138, 126], 'S-GROUND-BEAM' => [122, 104, 92], 'S-TANK' => [96, 170, 120], 'S-PIT' => [96, 170, 120], 'A-PLINTH' => [196, 72, 56],
               'S-COLUMN' => [70, 120, 190], 'S-BEAM' => [110, 160, 215], 'S-WALL' => [70, 120, 190], 'S-SLAB' => [135, 140, 143], 'S-STAIR' => [240, 200, 70], 'A-STAIR' => [240, 200, 70],
               'S-LINTEL' => [140, 140, 140], 'A-WALL' => [222, 142, 104], 'A-PARTITION' => [222, 142, 104], 'A-PARAPET' => [222, 142, 104] }.freeze
    KIND = /\A(?:A|S|I|M|P|E|F|Q)-[A-Z][A-Z0-9-]*\z/.freeze # a tag for a sort of part, as setup_tags names them
    AROUND = /\A(?:SITE|CTX-|L-)/.freeze # the ground would cover the foundation
    MARK = 'build_scene'.freeze

    class << self
      # rows: [{ kind: tag, storey: tag or nil, title: name of the storey, low: z in mm }]
      # Returns { steps: [{ name:, kinds:, storeys: }], parts: [...] }: what is visible, of the tags in rows.
      def plan(rows)
        have = rows.map { |r| r[:kind] }.uniq
        storeys = rows.map { |r| r[:storey] }.compact.uniq
        steps = []
        shown = []
        add = lambda do |title, kinds, levels|
          shown |= kinds
          steps << { name: format('TC %02d %s', steps.size + 1, title)[0, 50].strip, kinds: shown.dup, storeys: levels }
        end
        holding = ->(kinds) { rows.select { |r| kinds.include?(r[:kind]) }.map { |r| r[:storey] }.compact.uniq }
        BELOW.each { |title, kinds| title = { %w[S-TANK] => 'Bể tự hoại', %w[S-PIT] => 'Hố pit' }[kinds & have] || title
                     add.call(title, kinds & have, holding.call(shown | kinds)) if (kinds & have).any? }

        frame = FRAME & have
        if frame.any?
          levels = rows.select { |r| r[:storey] && frame.include?(r[:kind]) }.group_by { |r| r[:storey] }.sort_by { |_, l| l.map { |r| r[:low] }.min }
          up = holding.call(shown)
          levels.each { |tag, l| add.call(neck?(rows, tag, l) ? 'Cổ cột' : "Khung #{l.first[:title]}", frame, up |= [tag]) }
          add.call('Khung', frame, storeys) if levels.empty?
        end
        LATER.each do |title, kinds|
          title = title.delete_suffix(', lanh tô') unless have.include?('S-LINTEL')
          add.call(title, kinds & have, storeys) if (kinds & have).any?
        end
        rest = have - shown
        add.call('Thiết bị, đồ đạc', rest, storeys) if rest.any?

        parts = PARTS.filter_map { |title, kinds| { name: "BP #{title}", kinds: kinds & have, storeys: storeys } if (kinds & have).any? }
        { steps: steps, parts: parts }
      end

      private

      # A storey of foundations holds columns only up to the ground.
      def neck?(rows, storey, frame)
        frame.all? { |r| r[:kind] == 'S-COLUMN' } && rows.any? { |r| r[:storey] == storey && BELOW.flat_map(&:last).include?(r[:kind]) }
      end
    end
  end

  def self.create_build_scenes(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    ensure_root_editing_context(model)
    wanted = { steps: request['steps'] != false, parts: request['parts'] != false }
    colors = request.key?('colors') ? request['colors'] == true : true
    found = build_groups(model)
    raise ArgumentError, 'No groups of walls, columns, beams or slabs are in this model. Build them with create_walls first.' if found[:kinds].empty?

    plan = BuildSteps.plan(found[:kinds].map { |r| r.slice(:kind, :storey, :title, :low) })
    list = wanted.select { |_, on| on }.keys.flat_map { |k| plan[k] }
    old = model.pages.select { |p| p.get_attribute('AISketchBridge', BuildSteps::MARK) }
    taken = list.map { |v| v[:name] }.select { |n| model.pages[n] && !old.include?(model.pages[n]) }
    raise ArgumentError, "These scene names are in use already: #{taken.join(', ')}. Rename or delete them first." if taken.any?

    bare = found[:bare]
    what = [("Make #{list.size} scenes" if list.any?), ("replace #{old.size} made by an earlier call" if list.any? && old.any?), ("give #{bare.size} groups the tag of their name" if bare.any?),
            (colors ? 'paint the structure in one colour per sort of part' : 'take the colours of the sorts of parts off')].compact.join(', ')
    raise 'User declined in SketchUp.' unless confirm_edit("#{what}?\n\n#{list.map { |v| v[:name] }.join("\n")}\n\nThe colours lie on the groups and come off again: menu Extensions > AI Sketch Bridge > Build Step Colors.")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    model.start_operation('Create Build Scenes', true)
    begin
      bare.each { |g| g.layer = tag_layer!(model, g.name) }
      painted = paint_kinds(model, found[:kinds], colors)
      if list.any?
        model.entities.active_section_plane = nil
        show_only_tag(model, nil)
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    style = make_build_scenes(model, list, old, found) if list.any?
    { 'scenes' => list.map { |v| v[:name] }, 'replaced' => list.any? ? old.size : 0, 'tagged_by_name' => bare.map(&:name).tally, 'colors' => colors, 'painted_groups' => painted,
      'never_hidden' => found[:loose].first(30), 'style_warning' => style && style['style_warning'],
      'note' => 'After several Undo steps the scenes may show the wrong parts: call this again. TC scenes follow the building site, each with all steps before it. BP scenes show one sort of part. never_hidden lists groups without a tag for their sort: they show as soon as their storey does, so give them one (A-STAIR, A-RAILING, S-TANK ...) and call again. ' \
                'The colours show in every scene where no finish covers the structure: call again with colors false, steps false and parts false before you make perspectives.' }.compact
  end

  # Menu item: the colours on or off, whichever they are not.
  def self.toggle_build_colors(model)
    kinds = build_groups(model)[:kinds]
    on = kinds.none? { |r| r[:group].get_attribute('AISketchBridge', 'build_color') }
    model.start_operation('Build Step Colors', true)
    count = paint_kinds(model, kinds, on)
    model.commit_operation
    [on, count]
  end

  # The groups of one sort of part, under their storey: kinds to switch; bare groups named like a tag that do not carry one; loose
  # names of groups that no tag switches.
  def self.build_groups(model)
    out = { kinds: [], bare: [], loose: [] }
    add = lambda do |kind, e, tr, storey|
      box = (0..7).map { |i| e.bounds.corner(i).transform(tr) }
      out[:kinds] << { kind: kind, storey: storey && storey[0], title: storey && storey[1], low: box.map { |p| p.z.to_mm }.min, group: e, box: box }
    end
    # The railing of a stair lies inside it and has a step of its own.
    within = lambda do |stair, tr, storey|
      stair.definition.entities.grep(Sketchup::Group).each do |e|
        if tag_key(e.layer) == 'A-RAILING' then add.call('A-RAILING', e, tr, storey)
        elsif !e.layer.name.start_with?('m_') then within.call(e, tr * e.transformation, storey)
        end
      end
    end
    walk = lambda do |entities, tr, storey, depth|
      entities.each do |e|
        next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        next if e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'key_board')

        tag = e.layer == model.layers[0] ? nil : tag_key(e.layer)
        next if tag && (tag.match?(BuildSteps::AROUND) || tag.match?(/\A(?:ANNO|A-SECTION|SECTION)/))

        named = tag.nil? && e.name.match?(BuildSteps::KIND)
        out[:bare] << e if named
        kind = named ? e.name : tag
        at = tr * e.transformation
        if kind&.match?(BuildSteps::KIND)
          add.call(kind, e, tr, storey)
          within.call(e, at, storey) if kind == 'A-STAIR'
        elsif tag&.start_with?('LVL-') && e.is_a?(Sketchup::Group)
          walk.call(e.definition.entities, at, [tag, e.name.empty? ? tag : e.name], depth + 1)
        elsif tag.nil? || tag == 'BLDG'
          inner = e.is_a?(Sketchup::Group) && depth < 3 && e.definition.entities.any? { |x| x.is_a?(Sketchup::Group) || x.is_a?(Sketchup::ComponentInstance) }
          inner ? walk.call(e.definition.entities, at, storey, depth + 1) : out[:loose] << (e.name.empty? ? e.definition.name : e.name)
        else
          out[:loose] << e.name
        end
      end
    end
    walk.call(model.entities, IDENTITY, nil, 0)
    out
  end

  # A colour on the group of a sort: parts and faces with a material of their own keep it. Only colours put on here come off.
  def self.paint_kinds(model, kinds, on)
    kinds.count do |r|
      g = r[:group]
      ours = g.get_attribute('AISketchBridge', 'build_color')
      if on
        rgb = BuildSteps::COLORS[r[:kind]]
        next false unless rgb && g.is_a?(Sketchup::Group) && (g.material.nil? || ours)

        name = "TC #{r[:kind]}"
        paint = model.materials[name] || model.materials.add(name).tap { |m| m.color = Sketchup::Color.new(*rgb) }
        g.material = paint
        g.set_attribute('AISketchBridge', 'build_color', true)
      elsif ours
        # Somebody may have painted it since.
        g.material = nil if g.material&.name == "TC #{r[:kind]}"
        g.delete_attribute('AISketchBridge', 'build_color')
      end
      on || ours
    end
  end

  # Outside of the step above, as the scenes of create_scene_set: one camera for all, so that they play as a film of the site.
  def self.make_build_scenes(model, list, old, found)
    box = Geom::BoundingBox.new
    found[:kinds].each { |r| box.add(*r[:box]) }
    old.each { |p| model.pages.erase(p) }
    kinds = found[:kinds].map { |r| r[:kind] }.uniq
    storeys = found[:kinds].map { |r| r[:storey] }.compact.uniq
    symbol, body = object_tags(model)
    away = model.layers.select { |l| tag_key(l).match?(/\AANNO-/) || tag_key(l).match?(BuildSteps::AROUND) } | [symbol].compact | note_tags(model)
    style = use_cut_style(model, nil, 'TC', SceneSet::PAPER.merge('BackgroundColor' => Sketchup::Color.new(255, 255, 255)))
    aim_outside(model.active_view, box, Geom::Vector3d.new(1, -1.4, 0.9).normalize)
    list.each do |v|
      page = by_daylight(model) { model.pages.add(v[:name]) }
      page.set_attribute('AISketchBridge', BuildSteps::MARK, true)
      kinds.each { |k| page.set_visibility(tag_layer(model, k), v[:kinds].include?(k)) }
      storeys.each { |s| page.set_visibility(tag_layer(model, s), v[:storeys].include?(s)) }
      away.each { |l| page.set_visibility(l, false) }
      # A new scene takes over what the scene on screen hides, and a plan hides the bodies of furniture.
      page.set_visibility(body, true) if body
      # A slab lies level with its beams: the lines between them are wanted, until a finish covers the structure.
      page.set_visibility(model.layers[SEAM_TAG], v[:kinds].none? { |k| k.start_with?('A-FINISH') }) if model.layers[SEAM_TAG]
    end
    model.pages.selected_page = model.pages[list.first[:name]]
    style
  end
end
