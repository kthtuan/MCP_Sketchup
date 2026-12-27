require 'json'

# What a flat plan needs to be read: grid lines with their bubbles, chains of dimensions, room names with areas. Drawn as
# lines and flat texts just under the cut, in sizes that are right at one print scale. Where everything goes is worked out
# in plain Ruby: tests/test_plan_notes.rb.
module AISketchBridge
  module PlanNotes
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[SIDES FIRST NEXT_ROW BUBBLE TEXT_MM NAME_MM GAP_MM STEP PREFIX KEYS ROOM_KEYS DIM_KEYS GRID_KEYS MAX_ROOMS MAX_DIMS MAX_GRIDS MAX_POINTS].each { |c| remove_const(c) if const_defined?(c, false) }
    # side => [axis a chain on this side measures along, which way it lies from the house]
    SIDES = { 'front' => [0, -1], 'back' => [0, 1], 'left' => [1, -1], 'right' => [1, 1] }.freeze
    # All in mm of paper.
    FIRST = 10.0    # from the house to the first chain
    NEXT_ROW = 8.0  # between two chains
    BUBBLE = 4.0    # radius
    TEXT_MM = 2.5
    NAME_MM = 3.5
    GAP_MM = 0.8    # between a line and its number
    STEP = 300.0    # mm in the house: a face that lies this much further back gets its own mark
    PREFIX = 'ANNO-PLAN '
    KEYS = %w[storey rooms dims].freeze
    ROOM_KEYS = %w[name at_mm points_mm note].freeze
    DIM_KEYS = %w[axis at_mm points_mm].freeze
    GRID_KEYS = %w[id axis at].freeze
    MAX_ROOMS = 40
    MAX_DIMS = 20
    MAX_GRIDS = 60
    MAX_POINTS = 40

    class << self
      # solids as FinishPlan takes them; level: where the storey starts; cut: height of the cut above it. Returns { lines: [[a, b, tag]],
      # circles: [[middle, radius]], texts: [{ s:, at: middle, h:, turn: 0 or 90, bold:, tag: }], box: what it covers, rooms:, notes: }.
      def draw(plan, grids, sides, solids, level, cut, scale)
        rooms, dims = check(plan, grids, sides)
        out = { lines: [], circles: [], texts: [], rooms: [], notes: [] }
        at = level + cut
        stand = solids.select { |s| %w[wall column].include?(s[:type]) && s[:box][2] < at && s[:box][5] > at }
        raise ArgumentError, 'no walls or columns stand at the height of the cut.' if stand.empty?

        ground = solids.select { |s| s[:type] == 'slab' && s[:box][5].between?(level - 400, level + 10) }
        box = around(stand + ground)
        far = sides.to_h { |side| [side, chains(out, side, stand, grids, box, level, at, scale)] }
        axes(out, grids, sides, far, box, scale)
        dims.each { |d| chain(out, d['axis'] == 'x' ? 0 : 1, d['at_mm'].to_f, d['points_mm'].map(&:to_f), scale) }
        rooms.zip(areas(out, rooms, solids, level)) { |r, area| room(out, r, area, scale) }
        out[:lines] = clear_of_texts(out[:lines], out[:texts], scale)
        out.merge(box: cover(out, box))
      end

      # What a storey is seen to be made of from one side, above a line at each change: ends, steps in depth, openings.
      def marks(side, stand, level, at)
        k, way = SIDES[side]
        near = ->(s) { way.negative? ? s[:box][1 - k] : -s[:box][4 - k] }
        front = lambda do |u|
          stand.select { |s| s[:box][k] < u && s[:box][k + 3] > u }.min_by(&near)
        end
        ends = stand.flat_map { |s| [s[:box][k], s[:box][k + 3]] }.uniq.sort
        depth = ends.each_cons(2).map { |a, b| front.((a + b) / 2.0)&.then(&near) }
        steps = ends.each_with_index.select do |_, i|
          a = i.zero? ? nil : depth[i - 1]
          b = depth[i]
          a.nil? != b.nil? || (a && b && (a - b).abs >= STEP)
        end.map(&:first)
        holes = stand.select { |s| s[:type] == 'wall' }.flat_map do |w|
          next [] unless w[:box][k + 3] - w[:box][k] >= w[:box][4 - k] - w[:box][1 - k]

          w[:openings].filter_map do |from, to, sill, head|
            low = w[:box][2]
            [w[:box][k] + from, w[:box][k] + to] if low + sill < at && low + head > at && front.(w[:box][k] + (from + to) / 2.0).equal?(w)
          end.flatten
        end
        tidy(steps + holes)
      end

      private

      def check(plan, grids, sides)
        known!(plan, KEYS, 'the plan')
        raise ArgumentError, "sides must be a list of #{SIDES.keys.join(', ')}." unless sides.is_a?(Array) && sides.uniq.size == sides.size && (sides - SIDES.keys).empty?

        good = grids.is_a?(Array) && grids.size <= MAX_GRIDS && grids.all? { |g| known!(g, GRID_KEYS, 'grids') && text?(g['id'], 6) && %w[x y].include?(g['axis']) && number?(g['at']) }
        raise ArgumentError, 'a grid line needs id (up to 6 letters), axis "x" (a line at that x) or "y", and at in plan mm.' unless good

        twice = grids.map { |g| g['id'] }.tally.select { |_, n| n > 1 }.keys
        raise ArgumentError, "two grid lines are called #{twice.first}." if twice.any?

        rooms = plan['rooms'] || []
        good = rooms.is_a?(Array) && rooms.size <= MAX_ROOMS && rooms.all? { |r| known!(r, ROOM_KEYS, 'a room') && text?(r['name'], 40) && point?(r['at_mm']) && (r['note'].nil? || text?(r['note'], 40)) }
        raise ArgumentError, "a room needs name (up to 40 letters) and at_mm, the point [x, y] where its name goes; at most #{MAX_ROOMS} rooms." unless good

        dims = plan['dims'] || []
        good = dims.is_a?(Array) && dims.size <= MAX_DIMS && dims.all? do |d|
          known!(d, DIM_KEYS, 'dims') && %w[x y].include?(d['axis']) && number?(d['at_mm']) && d['points_mm'].is_a?(Array) && (2..MAX_POINTS).cover?(d['points_mm'].size) && d['points_mm'].all? { |v| number?(v) }
        end
        raise ArgumentError, 'dims needs axis ("x" measures along x), at_mm (where the line lies on the other axis) and points_mm, 2 to 40 positions along the axis.' unless good

        [rooms, dims]
      end

      def known!(hash, keys, name)
        raise ArgumentError, "#{name} must be an object." unless hash.is_a?(Hash)
        raise ArgumentError, "unknown key #{(hash.keys - keys).first} in #{name}." if (hash.keys - keys).any?

        true
      end

      def number?(value) = value.is_a?(Numeric) && value.finite? && value.abs <= 1_000_000
      def point?(value) = value.is_a?(Array) && value.size == 2 && value.all? { |v| number?(v) }
      def text?(value, long) = value.is_a?(String) && (1..long).cover?(value.strip.size) && !value.match?(/[\x00-\x1f]/)

      def around(solids)
        boxes = solids.map { |s| s[:box] }
        [boxes.map { |b| b[0] }.min, boxes.map { |b| b[1] }.min, boxes.map { |b| b[3] }.max, boxes.map { |b| b[4] }.max]
      end

      # In order, without what lies closer together than a number could tell.
      def tidy(values) = values.sort.each_with_object([]) { |v, out| out << v if out.empty? || v - out.last > 1 }

      # Openings, grid lines and the whole, from the house outwards. Returns where the last one lies.
      def chains(out, side, stand, grids, box, level, at, scale)
        k, way = SIDES[side]
        edge = box[way.negative? ? 1 - k : 3 - k]
        found = marks(side, stand, level, at)
        blind = stand.select { |s| s[:type] == 'wall' && s[:openings].any? { |_, _, sill, _| s[:box][2] + sill >= at } }.map { |s| s[:id] }
        out[:notes] |= ["openings above the cut are not shown and have no numbers: #{blind.first(10).join(', ')}."] if blind.any?
        found = beyond(found, box.values_at(k, k + 2))
        whole = [found.first, found.last]
        lines = tidy(grids.select { |g| g['axis'] == %w[x y][k] }.map { |g| g['at'].to_f })
        rows = [found, lines, whole].select { |r| r.size > 1 }.each_with_object([]) { |r, kept| kept << r unless kept.any? { |o| same?(o, r) } }
        rows.each_with_index.map do |points, i|
          line = edge + way * (FIRST + NEXT_ROW * i) * scale
          chain(out, k, line, points, scale, i.zero? ? edge + way * 2 * scale : nil)
          line
        end.last || edge
      end

      # A slab that reaches past the walls, such as a terrace, belongs to the whole.
      def beyond(found, (low, high))
        found = [low] + found if low < found.first - STEP
        found += [high] if high > found.last + STEP
        found
      end

      def same?(one, two) = one.size == two.size && one.zip(two).all? { |a, b| (a - b).abs <= 1 }

      # One line of dimensions along axis k, lying at line on the other one. from: where the lines that lead to it start.
      def chain(out, k, line, points, scale, from = nil)
        points = tidy(points)
        spot = ->(u, v) { k.zero? ? [u, v] : [v, u] }
        over = 1.5 * scale
        out[:lines] << [spot.(points.first - over, line), spot.(points.last + over, line), 'ANNO-DIMS']
        points.each do |u|
          out[:lines] << [spot.(u, from || line - over), spot.(u, line + (from && from > line ? -over : over)), 'ANNO-DIMS']
          out[:lines] << [[-1, -1], [1, 1]].map { |x, y| spot.(u, line).zip([x, y]).map { |a, b| a + b * scale } }.push('ANNO-DIMS')
        end
        height = TEXT_MM * scale
        # The number stands over its line, seen from the front or from the right; where it is wider than its piece, every other one a row higher.
        up = k.zero? ? 1 : -1
        high = false
        points.each_cons(2) do |a, b|
          s = (b - a).round.to_s
          high = s.size * 0.8 * height > b - a - 0.5 * scale && !high
          off = (GAP_MM * scale) + height / 2 + (high ? height * 1.5 : 0)
          out[:texts] << { s: s, at: spot.((a + b) / 2.0, line + up * off), h: height, turn: k.zero? ? 0 : 90, tag: 'ANNO-DIMS' }
        end
      end

      def axes(out, grids, sides, far, box, scale)
        radius = BUBBLE * scale
        grids.each do |g|
          k = g['axis'] == 'x' ? 0 : 1
          own = SIDES.select { |s, (axis, _)| axis == k && sides.include?(s) }
          own = SIDES.slice(k.zero? ? 'front' : 'left') if own.empty?
          ends = [box[1 - k] - 3 * scale, box[3 - k] + 3 * scale]
          own.each do |side, (_, way)|
            tip = (far[side] || box[way.negative? ? 1 - k : 3 - k]) + way * NEXT_ROW * scale
            ends[way.negative? ? 0 : 1] = tip
            middle = [g['at'].to_f, tip + way * radius]
            middle.reverse! if k == 1
            out[:circles] << [middle, radius]
            out[:texts] << { s: g['id'].strip, at: middle, h: (g['id'].strip.size > 2 ? 1.8 : NAME_MM) * scale, turn: 0, bold: true, tag: 'ANNO-GRID' }
          end
          a, b = ends.map { |v| k.zero? ? [g['at'].to_f, v] : [v, g['at'].to_f] }
          out[:lines] << [a, b, 'ANNO-GRID']
        end
      end

      # Rooms that no wall parts would all get the area of the whole space: they get none.
      def areas(out, rooms, solids, level)
        found = rooms.map do |r|
          FinishPlan.room_area(r.slice('at_mm', 'points_mm'), solids, level)
        rescue ArgumentError => e
          out[:notes] << "#{r['name'].strip}: no area, #{e.message}"
          nil
        end
        rooms.each_index.group_by { |i| found[i]&.last }.each do |corners, list|
          next if corners.nil? || list.size < 2

          out[:notes] << "#{list.map { |i| rooms[i]['name'].strip }.join(', ')}: no area, no wall parts these rooms. Give points_mm, the outline of each."
          list.each { |i| found[i] = nil }
        end
        found.map { |f| f&.first }
      end

      # Grid lines and lines that lead to a chain stop before a text and go on behind it.
      def clear_of_texts(lines, texts, scale)
        gap = 0.6 * scale
        boxes = texts.map do |t|
          half = [t[:s].size * 0.4 * t[:h] + gap, t[:h] / 2 + gap]
          half.reverse! if t[:turn] == 90
          [t[:at][0] - half[0], t[:at][1] - half[1], t[:at][0] + half[0], t[:at][1] + half[1]]
        end
        lines.flat_map do |a, b, tag|
          k = [0, 1].find { |i| (a[1 - i] - b[1 - i]).abs < 0.01 } or next [[a, b, tag]]
          met = boxes.select { |x| a[1 - k] > x[1 - k] && a[1 - k] < x[3 - k] }
          low, high = [a[k], b[k]].minmax
          runs = met.reduce([[low, high]]) { |held, x| held.flat_map { |u, v| [[u, [v, x[k]].min], [[u, x[k + 2]].max, v]].select { |p, q| q - p > gap } } }
          runs.map { |u, v| [u, v].map { |w| k.zero? ? [w, a[1]] : [a[0], w] }.push(tag) }
        end
      end

      def room(out, spec, area, scale)
        name = spec['name'].strip
        rows = [[name, NAME_MM, true], area && [format('%.2f m²', area).tr('.', ','), TEXT_MM, false], spec['note'] && [spec['note'].strip, TEXT_MM, false]].compact
        tall = rows.sum { |r| r[1] } + (rows.size - 1) * 1.6
        y = spec['at_mm'][1] + tall / 2 * scale
        rows.each do |s, h, bold|
          out[:texts] << { s: s, at: [spec['at_mm'][0].to_f, y - h / 2 * scale], h: h * scale, turn: 0, bold: bold, tag: 'ANNO-TEXT' }
          y -= (h + 1.6) * scale
        end
        out[:rooms] << { 'name' => name, 'area_m2' => area }.compact
      end

      def cover(out, box)
        points = out[:lines].flat_map { |a, b, _| [a, b] } + out[:circles].flat_map { |(x, y), r| [[x - r, y - r], [x + r, y + r]] } + out[:texts].map { |t| t[:at] } + [box[0, 2], box[2, 2]]
        xs, ys = points.transpose
        [xs.min, ys.min, xs.max, ys.max]
      end
    end
  end

  # ---------------------------------------------------------------- in SketchUp
  def self.note_tags(model) = model.layers.select { |l| l.name.start_with?(PlanNotes::PREFIX) }

  # The notes of a storey show in its flat plan and nowhere else.
  def self.show_own_notes(model, page)
    note_tags(model).each { |l| page.set_visibility(l, page.name == "MB #{l.name.delete_prefix(PlanNotes::PREFIX)}"[0, 50]) }
  end

  def self.notes_group(model, house, storey)
    held = house ? model.entities.grep(Sketchup::Group).find { |g| g.name == house }&.definition&.entities : model.entities
    held&.grep(Sketchup::Group)&.find { |g| g.get_attribute(SECTION_DICT, 'plan_notes') == storey }
  end

  # How much of the paper the notes of a storey cover, in plan mm: [x0, y0, x1, y1], or nil without notes.
  def self.notes_cover(model, house, storey)
    raw = notes_group(model, house, storey)&.get_attribute(SECTION_DICT, 'notes_cover')
    raw && JSON.parse(raw)
  end

  def self.annotate_plans(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    ensure_root_editing_context(model)
    house, rows = finish_house(model, request['house'])
    solids, floors, = finish_frame(model, rows)
    raise ArgumentError, "#{house} was turned. Make the notes before turning it." unless path_transform(model, [house].compact).then { |t| t.xaxis.samedirection?(X_AXIS) && t.zaxis.samedirection?(Z_AXIS) }

    scale = request['scale'] || 100
    raise ArgumentError, 'scale must be between 10 and 1000.' unless scale.is_a?(Numeric) && scale.between?(10, 1000)

    cut = request['cut_height_mm'] || 1200
    raise ArgumentError, 'cut_height_mm must be between 100 and 10000.' unless cut.is_a?(Numeric) && cut.between?(100, 10_000)

    plans = request['plans'] || floors.keys.sort_by { |n| floors[n] }.map { |n| { 'storey' => n } }
    raise ArgumentError, 'plans must list 1 to 20 storeys.' unless plans.is_a?(Array) && (1..20).cover?(plans.size) && plans.all?(Hash)

    plans = plans.map { |p| p['storey'] || floors.size > 1 ? p : p.merge('storey' => floors.keys.first) }
    lost = plans.map { |p| p['storey'] }.reject { |n| floors.key?(n) }
    raise ArgumentError, "Every plan needs storey, one of #{floors.keys.join(', ')}." if lost.any?
    raise ArgumentError, 'A storey is listed twice.' if plans.map { |p| p['storey'] }.uniq.size < plans.size

    problems = []
    made = plans.filter_map do |p|
      storey = p['storey']
      old = notes_group(model, house, storey)
      # What was said before stays, so that a call after a change in the house needs only the storey.
      kept = old ? JSON.parse(old.get_attribute(SECTION_DICT, 'notes_spec')) : {}
      plan = kept.fetch('plan', {}).merge(p)
      grids = request['grids'] || kept['grids'] || (house == Plan2d::HOUSE ? (Plan2d.stored(model, Plan2d::KEY) || {})['grids'] : nil) || []
      sides = request['sides'] || kept['sides'] || %w[front left]
      drawn = PlanNotes.draw(plan, grids, sides, solids, floors[storey], cut, scale)
      { storey: storey, drawn: drawn, old: old, spec: { 'plan' => plan, 'grids' => grids, 'sides' => sides } }
    rescue ArgumentError => e
      problems << "#{storey}: #{e.message}"
      nil
    end
    raise ArgumentError, "Nothing was drawn. Correct these first: #{problems.first(20).join(' ')}" if problems.any?

    raise 'User declined in SketchUp.' unless confirm_edit("Draw grid lines, dimensions and room names on #{made.size} plans of #{house || 'this model'}?\n\n#{made.map { |m| m[:storey] }.join("\n")}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    shift = rows.first['origin'] || [0, 0]
    framed = []
    model.start_operation('Annotate Plans', true)
    begin
      target = house ? resolve_parent_path_entities(model, [house]) : model.entities
      ink = model.materials['ANNO_INK'] || model.materials.add('ANNO_INK').tap { |m| m.color = Sketchup::Color.new(20, 20, 20) }
      made.each do |m|
        m[:old]&.erase!
        # Just under the cut, over everything the plan shows.
        m[:group] = draw_notes(model, target, m, [shift[0], shift[1], floors[m[:storey]] + cut - 0.25], ink)
      end
      model.pages.each { |page| show_own_notes(model, page) }
      framed = made.select { |m| widen_plan(model, house, m[:storey], shift) }.map { |m| m[:storey] }
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    waiting = made.map { |m| m[:storey] } - framed
    { 'created' => made.map { |m| m[:group].persistent_id.to_s }, 'plans' => made.map { |m| { 'storey' => m[:storey], 'rooms' => m[:drawn][:rooms], 'numbers' => m[:drawn][:texts].count { |t| t[:tag] == 'ANNO-DIMS' }, 'grid_lines' => m[:spec]['grids'].size } },
      'to_look_at' => made.flat_map { |m| m[:drawn][:notes].map { |n| "#{m[:storey]}: #{n}" } }, 'scenes_framed_again' => framed,
      'next_step' => "#{waiting.any? ? "Call create_scene_set to make the plans of #{waiting.join(', ')}: only a scene named MB <storey> shows the notes. " : ''}Show the user a picture of each plan. The notes are in the right size at 1:#{scale.round}. After the house changed, call this again with the storeys only: rooms, dims and grids are remembered.#{framed.any? ? ' One Undo removes the notes, but SketchUp keeps the wider view of the plan scenes.' : ''}" }
  end

  def self.draw_notes(model, target, made, place, ink)
    group = target.add_group
    name = "#{PlanNotes::PREFIX}#{made[:storey]}"
    group.name = name
    drawn = made[:drawn]
    used = drawn[:lines].map(&:last) | drawn[:texts].map { |t| t[:tag] } | (drawn[:circles].any? ? ['ANNO-DIMS'] : [])
    parts = used.to_h do |tag|
      layer = model.layers[tag] || model.layers.add(tag).tap do |l|
        dash = tag == 'ANNO-GRID' && find_line_style(model, 'Long-dash dash')
        l.line_style = dash if dash && l.respond_to?(:line_style=)
      end
      part = group.entities.add_group
      part.name = tag
      part.layer = layer
      [tag, part]
    end
    point = ->((x, y)) { Geom::Point3d.new(x.mm, y.mm, 0) }
    drawn[:lines].each { |a, b, tag| parts[tag].entities.add_line(point.(a), point.(b)) }
    # On the tag of the numbers: a dashed bubble would look broken.
    drawn[:circles].each { |middle, radius| parts['ANNO-DIMS'].entities.add_circle(point.(middle), Z_AXIS, radius.mm, 48) }
    drawn[:texts].each { |t| draw_note_text(parts[t[:tag]].entities, t, point.(t[:at]), ink) }
    group.transform!(Geom::Transformation.translation(place.map(&:mm)))
    group.layer = model.layers[name] || model.layers.add(name)
    group.set_attribute(SECTION_DICT, 'plan_notes', made[:storey])
    group.set_attribute(SECTION_DICT, 'notes_spec', JSON.generate(made[:spec]))
    group.set_attribute(SECTION_DICT, 'notes_cover', JSON.generate(made[:drawn][:box]))
    group
  end

  def self.draw_note_text(entities, text, middle, ink)
    label = entities.add_group
    label.name = text[:s]
    label.entities.add_3d_text(text[:s], TextAlignLeft, 'Arial', text[:bold] ? true : false, false, text[:h].mm, (text[:h] * 0.01).mm, 0.0, true, 0.0)
    # Only the letters themselves, without a pen line around each.
    label.entities.each do |e|
      if e.is_a?(Sketchup::Edge) then e.hidden = true
      elsif e.is_a?(Sketchup::Face) then e.material = e.back_material = ink
      end
    end
    box = label.definition.bounds
    # Capitals and digits decide where the middle of a line of text is, not the marks above and below.
    back = Geom::Transformation.translation([-box.center.x, -text[:h].mm / 2, 0])
    label.transformation = Geom::Transformation.translation(middle.to_a) * Geom::Transformation.rotation(ORIGIN, Z_AXIS, text[:turn].degrees) * back
  end

  # A plan that has its scene already: its paper grows with the notes.
  def self.widen_plan(model, house, storey, shift)
    name = "MB #{storey}"[0, 50]
    page = model.pages[name]
    plane = model.entities.grep(Sketchup::SectionPlane).find { |s| s.name == name }
    crop = plane && stored_crop(plane)
    return false unless page && crop

    place = path_transform(model, [house].compact)
    x0, y0, x1, y1 = notes_cover(model, house, storey)
    low, high = [[x0 - 500, y0 - 500], [x1 + 500, y1 + 500]].map { |x, y| Geom::Point3d.new((x + shift[0]).mm, (y + shift[1]).mm, 0).transform(place) }
    ends = [low, high].map { |p| [p.x.to_mm, p.y.to_mm] }
    crop['min'] = crop['min'].zip(ends[0]).map(&:min)
    crop['max'] = crop['max'].zip(ends[1]).map(&:max)
    store_crop(plane, crop)
    origin, normal = plane_of(plane)
    view = model.active_view
    camera = crop_camera(crop, origin, normal, view.vpwidth.to_f / [view.vpheight, 1].max)
    page.camera.set(camera.eye, camera.target, camera.up)
    page.camera.height = camera.height
    true
  end
end
