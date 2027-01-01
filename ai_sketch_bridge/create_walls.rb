module AISketchBridge
  # Walls, columns, beams and slabs of a whole house from one list of parts, the same list read_drawing (recognize)
  # returns and plan_project keeps: plan boxes in mm, doors and windows named by the wall they sit in.
  # Everything is worked out and checked before anything is drawn. Plain Ruby: tests/test_create_walls.rb.
  module WallPlan
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[MAX_PARTS SOLIDS OPENINGS PART_KEYS STOREY_KEYS DEFAULT_KEYS MAX_PROBLEMS].each { |c| remove_const(c) if const_defined?(c, false) }
    MAX_PARTS = 400 # in one call
    SOLIDS = %w[wall column beam slab].freeze
    OPENINGS = %w[door window opening].freeze
    PART_KEYS = %w[id type storey x_from x_to y_from y_to in base_mm height_mm top_points_mm arch_rise_mm round top_mm points_mm holes_mm from note].freeze
    STOREY_KEYS = %w[storey name base_mm top_mm].freeze
    DEFAULT_KEYS = %w[door_height_mm window_base_mm window_height_mm].freeze
    MAX_PROBLEMS = 20

    class << self
      # Returns { bodies: [...], skipped: [...], split: {}, notes: [] }. Each body is one part ready to extrude.
      # fit: make the parts meet without overlapping (StructureFit); by default when there is a beam or slab.
      # most: how many parts are taken; the 2D plan holds whole buildings.
      def read(parts, storeys, defaults, origin, fit: nil, most: MAX_PARTS)
        raise ArgumentError, "Provide 1-#{most} parts." unless parts.is_a?(Array) && (1..most).cover?(parts.size)

        floors = floors(storeys)
        defaults = sizes(defaults || {}, DEFAULT_KEYS, 'defaults')
        problems = []
        list = parts.map { |p| part(p, problems) }.compact
        twice = list.group_by { |p| p['id'] }.select { |_, l| l.size > 1 }.keys
        problems << "These ids are used twice: #{twice.first(10).join(', ')}." if twice.any?
        lost = (list.map { |p| p['storey'] }.uniq - floors.keys).sort
        problems << "No heights for storey #{lost.join(', ')}: add them to storeys." if lost.any?
        stop(problems)

        openings, others = list.partition { |p| OPENINGS.include?(p['type']) }
        solids, skipped = others.partition { |p| SOLIDS.include?(p['type']) }
        raise ArgumentError, 'There is no wall, column, beam or slab in parts.' if solids.empty?

        walls = solids.select { |p| p['type'] == 'wall' }.map { |p| p['id'] }
        openings.each { |o| problems << "#{o['id']}: \"in\" must name a wall of this list." unless walls.include?(o['in']) }
        stop(problems)
        fit = solids.any? { |p| %w[beam slab].include?(p['type']) } if fit.nil?
        done = fit ? StructureFit.apply(solids, openings, floors, problems) : { solids: solids, openings: openings, split: {}, notes: [] }
        stop(problems)
        solids = done[:solids]
        openings = done[:openings]
        twice = solids.map { |p| p['id'] }.tally.select { |_, n| n > 1 }.keys
        problems << "Cutting parts gives these ids twice, rename them: #{twice.first(10).join(', ')}." if twice.any?
        held = openings.group_by { |o| o['in'] }
        bodies = solids.map { |p| body(p, held[p['id']] || [], floors[p['storey']], defaults, origin, problems) }
        stop(problems)
        { bodies: bodies, skipped: skipped.map { |p| p['id'] }, split: done[:split], notes: done[:notes] }
      end

      private

      def stop(problems)
        return if problems.empty?

        more = problems.size > MAX_PROBLEMS ? " (and #{problems.size - MAX_PROBLEMS} more)" : ''
        raise ArgumentError, "Nothing was drawn. Correct these first: #{problems.first(MAX_PROBLEMS).join(' ')}#{more}"
      end

      def number?(v)
        v.is_a?(Numeric) && v.finite? && v.abs <= 1_000_000
      end

      def sizes(hash, keys, name)
        raise ArgumentError, "#{name} must be an object." unless hash.is_a?(Hash)

        extra = hash.keys - keys
        raise ArgumentError, "Unknown key in #{name}: #{extra.first}" if extra.any?
        raise ArgumentError, "#{name} must be numbers in mm." unless hash.values.all? { |v| number?(v) }

        hash
      end

      def floors(storeys)
        raise ArgumentError, 'Provide 1-60 storeys with base_mm and top_mm.' unless storeys.is_a?(Array) && (1..60).cover?(storeys.size)

        storeys.each_with_object({}) do |s, out|
          raise ArgumentError, 'Each storey must be an object.' unless s.is_a?(Hash)

          extra = s.keys - STOREY_KEYS
          raise ArgumentError, "Unknown key in storeys: #{extra.first}" if extra.any?
          n = s['storey']
          raise ArgumentError, 'storey must be 1 to 60, each given once.' unless n.is_a?(Integer) && n.between?(1, 60) && !out[n]
          unless number?(s['base_mm']) && number?(s['top_mm']) && s['top_mm'] - s['base_mm'] >= 300
            raise ArgumentError, "Storey #{n} needs base_mm (where its walls start) and top_mm (underside of the slab or beam above), at least 300 mm apart."
          end
          out[n] = { base: s['base_mm'].to_f, top: s['top_mm'].to_f, name: s['name'] || format('LVL-%02d', n) }
        end
      end

      def part(raw, problems)
        unless raw.is_a?(Hash) && raw['id'].is_a?(String) && raw['type'].is_a?(String)
          problems << 'Every part needs an id and a type.'
          return nil
        end
        extra = raw.keys - PART_KEYS
        problems << "#{raw['id']}: unknown key #{extra.first}." if extra.any?
        p = raw.merge('storey' => raw['storey'] || 1)
        return p unless OPENINGS.include?(p['type']) || SOLIDS.include?(p['type'])

        return nil if p['type'] == 'slab' && !(p = outline(p, problems))

        unless %w[x_from x_to y_from y_to].all? { |k| number?(p[k]) } && p['x_to'] - p['x_from'] >= 1 && p['y_to'] - p['y_from'] >= 1
          problems << "#{p['id']}: needs x_from < x_to and y_from < y_to in mm."
          return nil
        end
        bad = %w[base_mm height_mm arch_rise_mm top_mm].find { |k| !p[k].nil? && !number?(p[k]) }
        problems << "#{p['id']}: #{bad} must be a number in mm." if bad
        if %w[beam slab].include?(p['type']) && !(p['height_mm'].is_a?(Numeric) && p['height_mm'].between?(20, 5000))
          problems << "#{p['id']}: needs height_mm (#{p['type'] == 'beam' ? 'depth of the beam from the top of the slab' : 'thickness of the slab'}). Ask the user, do not guess."
          return nil
        end
        if %w[beam slab].include?(p['type']) && p['top_mm'].nil? && number?(p['base_mm']) && !p['base_mm'].zero?
          problems << "#{p['id']}: a #{p['type']} hangs from its top. Give top_mm, its top above the floor of the storey (0 is level with the floor), and height_mm, not base_mm."
          return nil
        end
        bad ? nil : p
      end

      # A slab may have any outline (points_mm) and holes (holes_mm), in the same mm as the other parts.
      def outline(p, problems)
        rings = [p['points_mm'], *(p['holes_mm'] || [])].compact
        good = rings.all? { |r| r.is_a?(Array) && (3..200).cover?(r.size) && r.all? { |q| q.is_a?(Array) && q.size == 2 && q.all? { |v| number?(v) } } }
        unless good
          problems << "#{p['id']}: points_mm and each of holes_mm must be 3-200 points [x, y] in mm."
          return nil
        end
        return p unless p['points_mm']

        xs, ys = p['points_mm'].transpose
        p.merge('x_from' => xs.min, 'x_to' => xs.max, 'y_from' => ys.min, 'y_to' => ys.max)
      end

      def body(p, openings, floor, defaults, origin, problems)
        return flat(p, floor, origin) if %w[beam slab].include?(p['type'])

        column = p['type'] == 'column'
        sx = p['x_to'] - p['x_from']
        sy = p['y_to'] - p['y_from']
        base = floor[:base] + (p['base_mm'] || 0)
        height = p['height_mm'] || floor[:top] - base
        if height < 50
          problems << "#{p['id']}: is only #{height.round} mm high."
          return nil
        end
        at = [p['x_from'] + origin[0], p['y_from'] + origin[1], base]
        common = { id: p['id'], type: p['type'], level: floor[:name], origin: at }
        if column
          ring = [[0.0, 0.0], [sx, 0.0], [sx, sy], [0.0, sy]]
          return common.merge(plane: 'XY', outer: ring, holes: [], depth: height, openings: [], rows: [])
        end

        x = along_x?(p, sx, sy, openings)
        length, thick = x ? [sx, sy] : [sy, sx]
        contour = top(p, length.to_f, height.to_f, problems)
        return nil unless contour

        state = { contour: contour, openings: [], base: 0.0 }
        rows = openings.map { |o| opening(o, p, x, base, floor[:base], defaults, problems) }.compact
        list = rows.empty? ? [] : rows.each_slice(WallOpenings::MAX_CHANGES).reduce([]) { |all, some| WallOpenings.change(state.merge(openings: all), some) }
        outer, holes = WallOpenings.rings(state, list, bent: true)
        common.merge(plane: x ? 'XZ' : 'YZ', outer: outer, holes: holes, depth: thick, openings: openings.map { |o| o['id'] }, rows: WallOpenings.rows(list))
      rescue ArgumentError => e
        problems << "#{p['id']}: #{e.message}"
        nil
      end

      # Without beams and slabs around it (fit: false) a part still hangs from the floor it carries.
      def flat(p, floor, origin)
        top = floor[:base] + (p['top_mm'] || 0)
        low, high = p['z'] || [top - p['height_mm'], top]
        place = ->(r) { r.map { |x, y| [(x - p['x_from']).to_f, (y - p['y_from']).to_f] } }
        { id: p['id'], type: p['type'], level: floor[:name], origin: [p['x_from'] + origin[0], p['y_from'] + origin[1], low], plane: 'XY',
          outer: place.call(StructureFit.ring(p)), holes: (p['holes_mm'] || []).map(&place), depth: high - low, openings: [], rows: [] }
      end

      # The long side is the length. A short pier is read from its openings, which run right through it.
      def along_x?(p, sx, sy, openings)
        through = openings.find { |o| (o['x_to'] - o['x_from'] - sx).abs > 1 || (o['y_to'] - o['y_from'] - sy).abs > 1 }
        if through && (sx - sy).abs < [sx, sy].max * 0.5
          return true if (through['y_from'] - p['y_from']).abs <= 1 && (through['y_to'] - p['y_to']).abs <= 1
          return false if (through['x_from'] - p['x_from']).abs <= 1 && (through['x_to'] - p['x_to']).abs <= 1
        end
        sx >= sy
      end

      # Outline without openings. top_points_mm: [distance from the start, height] from one end to the other.
      def top(p, length, height, problems)
        points = p['top_points_mm']
        return [[0.0, 0.0], [length, 0.0], [length, height], [0.0, height]] unless points

        fine = points.is_a?(Array) && (2..40).cover?(points.size) && points.all? { |q| q.is_a?(Array) && q.size == 2 && q.all? { |v| number?(v) } && q[1] >= 50 } &&
               points.each_cons(2).all? { |a, b| b[0] >= a[0] } && points[0][0].abs <= 1 && (points[-1][0] - length).abs <= 1
        unless fine
          problems << "#{p['id']}: top_points_mm must run from [0, height] to [#{length.round}, height] in order, heights from the bottom of the wall."
          return nil
        end
        line = points.map { |q| q.map(&:to_f) }
        line[0][0] = 0.0
        line[-1][0] = length
        [[0.0, 0.0], [length, 0.0], *line.reverse]
      end

      def opening(o, wall, x, wall_base, floor_base, defaults, problems)
        lo, hi, low, high = x ? %w[x_from x_to y_from y_to] : %w[y_from y_to x_from x_to]
        if o[high] <= wall[low] || o[low] >= wall[high]
          problems << "#{o['id']}: does not lie in wall #{wall['id']}."
          return nil
        end
        window = o['type'] == 'window'
        sill = o['base_mm'] || (window ? defaults['window_base_mm'] : 0)
        tall = o['height_mm'] || (o['round'] == true ? o[hi] - o[lo] : nil) || defaults[window ? 'window_height_mm' : 'door_height_mm']
        unless sill && tall
          problems << "#{o['id']}: #{window ? 'no sill or height (base_mm, height_mm, or window_base_mm and window_height_mm in defaults)' : 'no height (height_mm, or door_height_mm in defaults)'}. Ask the user, do not guess."
          return nil
        end
        # Sizes count from the finished floor of the storey, also when the wall starts lower or higher.
        up = floor_base + sill - wall_base
        up = 0.0 if up.negative? && sill.zero?
        { 'from_mm' => o[lo] - wall[lo], 'to_mm' => o[hi] - wall[lo], 'sill_mm' => up, 'head_mm' => floor_base + sill + tall - wall_base }.merge(o.slice('arch_rise_mm', 'round'))
      end
    end
  end

  remove_const(:MADE_OF) if const_defined?(:MADE_OF, false)
  MADE_OF = { 'wall' => 'm_brick#1', 'column' => 'm_concrete#1', 'beam' => 'm_concrete#1', 'slab' => 'm_concrete#1' }.freeze

  def self.create_walls(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    parent = validate_parent_path(request['parent_group'], request['parent_path']) || []
    origin = request['origin_mm'] || [0, 0]
    unless origin.is_a?(Array) && origin.size == 2 && origin.all? { |v| v.is_a?(Numeric) && v.finite? && v.abs <= 1_000_000 }
      raise ArgumentError, 'origin_mm must be [x, y] in mm.'
    end
    plan = WallPlan.read(request['parts'], request['storeys'], request['defaults'], origin, fit: request['fit'])
    specs = structure_specs(plan[:bodies], parent, request, material_tags(model))

    # Two versions of one wall in one place are never wanted: say so instead of drawing over it.
    # Everything is measured in the axes of the parent group, so a house that was moved or turned stays its own frame.
    frame = path_transform(model, parent)
    back = frame.inverse
    boxes = specs.to_h { |b, s, _| [b[:id], spec_box(s)] }
    again = collect_instances_with_tr(model.entities).select do |e, tr|
      box = boxes[e.name]
      box && (now = world_bounds_mm(e, back * tr)) && (0..2).all? { |k| [now['max'][k], box[1][k]].min - [now['min'][k], box[0][k]].max > 1 }
    end
    if again.any?
      names = again.map { |e, _| e.name }.uniq
      raise ArgumentError, "Already in the model at the same place (#{names.size}): #{names.first(20).join(', ')}#{names.size > 20 ? ', ...' : ''}. " \
                           'Leave them out, or ask the user and delete the old ones first.'
    end

    sorts = plan[:bodies].group_by { |b| b[:type] }.transform_values(&:size)
    count = plan[:bodies].sum { |b| b[:openings].size }
    levels = plan[:bodies].group_by { |b| b[:level] }.map { |name, l| "#{name}: #{l.size} parts from #{l.map { |b| b[:origin][2] }.min.round} mm" }
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Draw #{sorts.map { |type, n| "#{n} #{type}#{'s' if n > 1}" }.join(', ')} with #{count} openings in #{model_name}?\n\n#{levels.join("\n")}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    made = []
    in_house = path_transform(model, parent.first(1)).inverse * frame
    model.start_operation(sorts.keys == ['wall'] ? 'Create Walls' : 'Create Structure', true)
    begin
      structure_tags(model, specs)
      specs.group_by { |_, _, path| path }.each do |path, list|
        target = resolve_parent_path_entities(model, path)
        list.each { |b, spec, _| made << [b, extrude_group(model, target, spec, []), spec] }
      end
      tag_storeys(model, specs)
      PlanCheck.remember(model, made.map { |b, group, spec| structure_entry(b, group, spec, parent.first, origin, in_house) })
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    # Measured on what was drawn, in the form plan_project takes as built. A storey group that was moved shows up as off_size.
    ids = made.to_h { |_, g, _| [g.persistent_id, true] }
    places = collect_instances_with_tr(model.entities).select { |e, _| ids[e.persistent_id] }.to_h { |e, tr| [e.persistent_id, tr] }
    off = []
    built = made.map do |b, group, spec|
      now = world_bounds_mm(group, back * (places[group.persistent_id] || frame))
      low, high = now.values_at('min', 'max')
      off << b[:id] if spec_box(spec).flatten.zip(low + high).any? { |x, y| (x - y).abs > 0.5 }
      { 'id' => b[:id], 'x_from' => low[0].round, 'x_to' => high[0].round, 'y_from' => low[1].round, 'y_to' => high[1].round, 'z_from' => low[2].round, 'z_to' => high[2].round }
    end
    moved = frame.identity? ? {} : { 'parent_moved' => 'The parent group was moved or turned after it was made. The walls are drawn in its own axes and follow it: keep using the origin_mm the rest of that house was built with. Sizes in built are in those axes too.' }
    { 'created' => made.map { |_, g, _| g.persistent_id.to_s }, 'walls' => sorts['wall'] || 0, 'openings' => count, 'columns' => sorts['column'] || 0, 'beams' => sorts['beam'] || 0, 'slabs' => sorts['slab'] || 0,
      'split' => plan[:split], 'to_look_at' => plan[:notes], 'built' => built,
      'not_solid' => made.reject { |_, g, _| g.manifold? }.map { |b, _, _| b[:id] }, 'off_size' => off, 'not_built' => plan[:skipped],
      'next_step' => 'created lists the entity ids in the order of built. Show the user a picture, run check_clashes, then build the units inside the openings. edit_openings changes a single opening later. The plan is kept in the model: check_model compares every part and opening with it again. split names the pieces of walls and beams cut at columns and deeper beams; use those ids from now on. to_look_at lists places where parts still overlap or a slab ends over a beam.' }.merge(moved)
  end

  # What each body of a WallPlan is drawn from: [body, extrusion spec, group path]. request may name other tags and materials.
  # storey group > group of the kind (A-WALL) > the part, tagged with what it is made of, which gives the hatch of a section.
  # made_of: { 'wall' => 'm_brick#1', ... } as material_tags gives it for the open file.
  def self.structure_specs(bodies, parent, request = {}, made_of = MADE_OF)
    tags = { 'wall' => 'A-WALL', 'column' => 'S-COLUMN', 'beam' => 'S-BEAM', 'slab' => 'S-SLAB' }.to_h { |type, tag| [type, request["#{type}_tag"] || tag] }
    problems = []
    specs = bodies.map do |b|
      profile = { 'name' => b[:id], 'plane' => b[:plane], 'origin_mm' => b[:origin], 'points_mm' => b[:outer], 'holes_mm' => b[:holes], 'depth_mm' => b[:depth], 'tag' => made_of[b[:type]] }
      profile['material'] = request["#{b[:type]}_material"] if request["#{b[:type]}_material"]
      path = validate_parent_path(nil, parent + [b[:level], tags[b[:type]]])
      [b, extrusion_spec(profile), path]
    rescue StandardError => e
      problems << "#{b[:id]}: #{b[:openings].any? ? "openings #{b[:openings].join(', ')} overlap or leave the wall. " : ''}#{e.message}"
      nil
    end
    raise ArgumentError, "Nothing was drawn. Correct these first: #{problems.first(20).join(' ')}" if problems.any?

    specs
  end

  # The m_* tags of the open file for brick and concrete; a company template may number them otherwise.
  def self.material_tags(model)
    names = model.layers.map(&:name)
    MADE_OF.transform_values { |tag| names.include?(tag) ? tag : names.select { |n| n.start_with?(tag[/\A[^#]+/]) }.min || tag }
  end

  # The groups of the kinds take the tag of their name when they are made, so a new file needs these tags first.
  def self.structure_tags(model, specs)
    specs.map { |_, _, path| path.last }.uniq.each { |kind| model.layers[kind] || model.layers.add(kind) }
  end

  # A storey group is filtered by its own tag: LVL-01, or LVL- and the name the user gave the storey.
  def self.tag_storeys(model, specs)
    specs.map { |_, _, path| path[0..-2] }.uniq.each do |path|
      group = path.reduce(nil) do |held, seg|
        (held ? held.definition.entities : model.entities).grep(Sketchup::Group).find { |g| g.name == seg } || break
      end
      next unless group && (group.layer.nil? || group.layer == model.layers[0])

      name = path.last.start_with?('LVL-') ? path.last : "LVL-#{path.last}"
      group.layer = model.layers[name] || model.layers.add(name)
    end
  end

  # The row PlanCheck keeps for a part that was drawn.
  def self.structure_entry(body, group, spec, house, origin, frame = nil)
    { 'id' => body[:id], 'entity' => group.persistent_id.to_s, 'house' => house, 'origin' => origin, 'box' => spec_box(spec, frame).flatten.map { |v| v.round(1) }, 'openings' => PlanCheck.openings(body[:rows]) }
  end

  # Corners of what a spec will draw; walls and columns are never rotated.
  def self.spec_box(spec, frame = nil)
    corners = frame && !frame.identity? ? spec[:vertices].map { |v| Geom::Point3d.new(*v).transform(frame).to_a } : spec[:vertices]
    points = corners.map { |v| v.map(&:to_mm) }
    low = (0..2).map { |k| points.map { |p| p[k] }.min }
    high = (0..2).map { |k| points.map { |p| p[k] }.max }
    high[spec[:direction]] += spec[:depth]
    [low, high]
  end
end
