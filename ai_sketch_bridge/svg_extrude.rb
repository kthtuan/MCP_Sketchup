module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[SVG_MAX_PATHS SVG_MAX_POINTS SVG_CURVE_STEPS].each { |c| remove_const(c) if const_defined?(c, false) }
  # extrude_svg: the AI traces an elevation or a plan as SVG path data (one closed path per part,
  # at a known scale), the user checks the trace against the reference, and each path becomes a
  # solid: elevation paths are pushed into the building by depth_mm, plan paths are pushed up by
  # height_mm. Lines, arcs and curves keep their shape, so folded, angled and curved parts come
  # out as drawn instead of as boxes.
  SVG_MAX_PATHS = 40
  SVG_MAX_POINTS = 4000
  SVG_CURVE_STEPS = 12

  # Path data -> list of closed loops of [x, y] in SVG units (y down).
  def self.svg_loops(d)
    raise ArgumentError, 'd must be SVG path data.' unless d.is_a?(String) && (1..60_000).cover?(d.size)

    tokens = d.scan(/[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/)
    raise ArgumentError, 'SVG path has unsupported characters.' if d.gsub(/[MmLlHhVvCcSsQqTtAaZz\d\s,.eE+-]/, '') != ''

    loops = []
    cur = []
    x = y = 0.0
    sx = sy = 0.0
    cmd = nil
    last_ctrl = nil
    i = 0
    num = lambda do
      v = tokens[i]
      raise ArgumentError, 'SVG path ends early.' if v.nil? || v =~ /[A-Za-z]/

      i += 1
      v.to_f
    end
    close = lambda do
      cur.pop if cur.size > 1 && cur.first == cur.last
      loops << cur if cur.size >= 3
      cur = []
    end
    while i < tokens.size
      if tokens[i] =~ /\A[A-Za-z]\z/
        cmd = tokens[i]
        i += 1
      elsif cmd.nil?
        raise ArgumentError, 'SVG path must start with M.'
      end
      rel = cmd == cmd.downcase
      case cmd.upcase
      when 'M'
        close.call unless cur.empty?
        nx = num.call; ny = num.call
        x, y = rel ? [x + nx, y + ny] : [nx, ny]
        sx, sy = x, y
        cur << [x, y]
        cmd = rel ? 'l' : 'L'
        last_ctrl = nil
      when 'L'
        nx = num.call; ny = num.call
        x, y = rel ? [x + nx, y + ny] : [nx, ny]
        cur << [x, y]; last_ctrl = nil
      when 'H'
        n = num.call
        x = rel ? x + n : n
        cur << [x, y]; last_ctrl = nil
      when 'V'
        n = num.call
        y = rel ? y + n : n
        cur << [x, y]; last_ctrl = nil
      when 'C', 'S', 'Q', 'T'
        up = cmd.upcase
        if up == 'C'
          c1 = [num.call, num.call]; c2 = [num.call, num.call]; e = [num.call, num.call]
          c1, c2, e = [c1, c2, e].map { |p| rel ? [x + p[0], y + p[1]] : p }
        elsif up == 'S'
          c2 = [num.call, num.call]; e = [num.call, num.call]
          c2, e = [c2, e].map { |p| rel ? [x + p[0], y + p[1]] : p }
          c1 = last_ctrl ? [2 * x - last_ctrl[0], 2 * y - last_ctrl[1]] : [x, y]
        elsif up == 'Q'
          q = [num.call, num.call]; e = [num.call, num.call]
          q, e = [q, e].map { |p| rel ? [x + p[0], y + p[1]] : p }
          c1 = [x + 2.0 / 3 * (q[0] - x), y + 2.0 / 3 * (q[1] - y)]
          c2 = [e[0] + 2.0 / 3 * (q[0] - e[0]), e[1] + 2.0 / 3 * (q[1] - e[1])]
        else
          e = [num.call, num.call]
          e = [x + e[0], y + e[1]] if rel
          q = last_ctrl ? [2 * x - last_ctrl[0], 2 * y - last_ctrl[1]] : [x, y]
          c1 = [x + 2.0 / 3 * (q[0] - x), y + 2.0 / 3 * (q[1] - y)]
          c2 = [e[0] + 2.0 / 3 * (q[0] - e[0]), e[1] + 2.0 / 3 * (q[1] - e[1])]
        end
        p0 = [x, y]
        (1..SVG_CURVE_STEPS).each do |k|
          t = k.to_f / SVG_CURVE_STEPS
          a = (1 - t)**3; b = 3 * (1 - t)**2 * t; c = 3 * (1 - t) * t**2; dd = t**3
          cur << [a * p0[0] + b * c1[0] + c * c2[0] + dd * e[0], a * p0[1] + b * c1[1] + c * c2[1] + dd * e[1]]
        end
        last_ctrl = %w[Q T].include?(up) ? q : c2
        x, y = e
      when 'A'
        rx = num.call.abs; ry = num.call.abs; rot = num.call; large = num.call != 0; sweep = num.call != 0
        ex = num.call; ey = num.call
        ex, ey = rel ? [x + ex, y + ey] : [ex, ey]
        cur.concat(svg_arc_points(x, y, rx, ry, rot, large, sweep, ex, ey))
        x, y = ex, ey
        last_ctrl = nil
      when 'Z'
        x, y = sx, sy
        close.call
        cmd = nil
      else
        raise ArgumentError, "Unsupported SVG command #{cmd}."
      end
      raise ArgumentError, "SVG path is too detailed (over #{SVG_MAX_POINTS} points)." if loops.sum(&:size) + cur.size > SVG_MAX_POINTS
    end
    close.call unless cur.empty?
    raise ArgumentError, 'SVG path has no closed shape (at least 3 points).' if loops.empty?

    loops
  end

  # Endpoint arc (SVG spec F.6) sampled into points, end point included.
  def self.svg_arc_points(x1, y1, rx, ry, rot_deg, large, sweep, x2, y2)
    return [[x2, y2]] if rx.zero? || ry.zero? || (x1 == x2 && y1 == y2)

    phi = rot_deg * Math::PI / 180
    cp = Math.cos(phi); sp = Math.sin(phi)
    dx = (x1 - x2) / 2.0; dy = (y1 - y2) / 2.0
    x1p = cp * dx + sp * dy; y1p = -sp * dx + cp * dy
    lam = (x1p**2) / (rx**2) + (y1p**2) / (ry**2)
    if lam > 1
      rx *= Math.sqrt(lam); ry *= Math.sqrt(lam)
    end
    num = rx**2 * ry**2 - rx**2 * y1p**2 - ry**2 * x1p**2
    den = rx**2 * y1p**2 + ry**2 * x1p**2
    co = Math.sqrt([num / den, 0].max) * (large == sweep ? -1 : 1)
    cxp = co * rx * y1p / ry; cyp = -co * ry * x1p / rx
    cx = cp * cxp - sp * cyp + (x1 + x2) / 2.0
    cy = sp * cxp + cp * cyp + (y1 + y2) / 2.0
    ang = lambda { |ux, uy, vx, vy| Math.atan2(ux * vy - uy * vx, ux * vx + uy * vy) }
    t1 = ang.call(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    dt = ang.call((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    dt -= 2 * Math::PI if !sweep && dt > 0
    dt += 2 * Math::PI if sweep && dt < 0
    steps = [[(dt.abs / (Math::PI / 18)).ceil, 2].max, 72].min
    (1..steps).map do |k|
      t = t1 + dt * k / steps
      [cx + rx * Math.cos(t) * cp - ry * Math.sin(t) * sp, cy + rx * Math.cos(t) * sp + ry * Math.sin(t) * cp]
    end
  end

  def self.svg_area(loop)
    a = 0.0
    loop.each_with_index { |p, k| q = loop[(k + 1) % loop.size]; a += p[0] * q[1] - q[0] * p[1] }
    a / 2.0
  end

  def self.svg_point_in?(pt, loop)
    inside = false
    j = loop.size - 1
    loop.each_with_index do |p, k|
      q = loop[j]
      inside = !inside if ((p[1] > pt[1]) != (q[1] > pt[1])) && (pt[0] < (q[0] - p[0]) * (pt[1] - p[1]) / (q[1] - p[1]) + p[0])
      j = k
    end
    inside
  end

  def self.extrude_svg(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    view = request['view'] || 'elevation'
    raise ArgumentError, 'view must be elevation or plan.' unless %w[elevation plan].include?(view)

    scale = request['mm_per_unit'] || 1.0
    raise ArgumentError, 'mm_per_unit must be 0.01–1000.' unless scale.is_a?(Numeric) && scale.between?(0.01, 1000)

    origin = triple(request['origin_mm'] || [0, 0, 0], positive: false)
    rot = (request['rotate_z_deg'] || 0).to_f
    paths = request.fetch('paths')
    raise ArgumentError, 'baseline_y must be a number.' if request.key?('baseline_y') && !request['baseline_y'].is_a?(Numeric)
    raise ArgumentError, "Send 1–#{SVG_MAX_PATHS} paths." unless paths.is_a?(Array) && (1..SVG_MAX_PATHS).cover?(paths.size)

    group_name = request['group'] ? validate_visible_name(request['group'], label: 'group') : nil
    specs = paths.map do |p|
      raise ArgumentError, 'Each path must be an object.' unless p.is_a?(Hash)

      name = validate_visible_name(p.fetch('name'), label: 'Path name')
      depth = p.fetch(view == 'plan' ? 'height_mm' : 'depth_mm') { raise ArgumentError, "#{name}: give #{view == 'plan' ? 'height_mm' : 'depth_mm'}." }
      raise ArgumentError, "#{name}: depth/height must be 1–100000 mm." unless depth.is_a?(Numeric) && depth.between?(1, 100_000)

      offset = p['offset_mm'] || 0
      raise ArgumentError, "#{name}: offset_mm must be a number." unless offset.is_a?(Numeric) && offset.abs <= 100_000

      loops = svg_loops(p.fetch('d'))
      outer = loops.max_by { |l| svg_area(l).abs }
      holes = (loops - [outer]).select { |l| svg_point_in?(l.first, outer) }
      tag = p['tag'] ? validate_visible_name(p['tag'], label: 'tag') : nil
      mat = p['material'] ? validate_visible_name(p['material'], label: 'material') : nil
      { name: name, depth: depth.to_f, offset: offset.to_f, outer: outer, holes: holes, tag: tag, material: mat, loops: loops.size }
    end

    preview = specs.map { |s| "#{s[:name]}: #{s[:outer].size} pts#{s[:holes].empty? ? '' : ", #{s[:holes].size} hole(s)"}, #{view == 'plan' ? 'height' : 'depth'} #{s[:depth].round} mm" }.first(20).join("\n")
    raise 'User declined in SketchUp.' unless confirm_edit("Extrude #{specs.size} SVG #{view} shapes in #{model.title.empty? ? 'Untitled' : model.title}?\n\n#{preview}")

    check_deadline(request)
    created = []
    model.start_operation('Extrude SVG', true)
    begin
      target = model.active_entities
      holder = nil
      if group_name
        holder = target.add_group
        holder.name = group_name
        target = holder.entities
      end
      # SVG y points down. The lowest point of the drawing (largest y, or baseline_y) sits on
      # origin_mm: the ground line of an elevation, the street edge of a plan.
      base = request['baseline_y'].is_a?(Numeric) ? request['baseline_y'].to_f : specs.flat_map { |sp| sp[:outer].map(&:last) }.max
      to_world = lambda do |u, v, w|
        if view == 'plan'
          Geom::Point3d.new(u * scale, (base - v) * scale, w)
        else
          Geom::Point3d.new(u * scale, w, (base - v) * scale)
        end
      end
      place = Geom::Transformation.translation(Geom::Vector3d.new(*origin.map(&:mm))) * Geom::Transformation.rotation(ORIGIN, Z_AXIS, rot.degrees)
      specs.each do |s|
        g = target.add_group
        g.name = s[:name]
        ents = g.entities
        pts = s[:outer].map { |u, v| Geom::Point3d.new(*to_world.call(u, v, s[:offset]).to_a.map(&:mm)) }
        face = ents.add_face(pts)
        raise "#{s[:name]}: the outline could not form a face (self-crossing or too small)." unless face

        s[:holes].each do |h|
          hp = h.map { |u, v| Geom::Point3d.new(*to_world.call(u, v, s[:offset]).to_a.map(&:mm)) }
          inner = ents.add_face(hp)
          inner.erase! if inner && inner.valid?
        end
        face = ents.grep(Sketchup::Face).max_by(&:area)
        raise "#{s[:name]}: the outline could not form a face." unless face

        normal = view == 'plan' ? Z_AXIS : Y_AXIS
        face.reverse! if face.normal.dot(normal).negative?
        face.pushpull(s[:depth].mm)
        # Facets of arcs and curves (sampled at 10° or finer) read as one surface; folds and
        # chamfers drawn at a sharper angle stay hard.
        finish_surface(ents, 11.degrees)
        g.transform!(place)
        g.layer = model.layers[s[:tag]] || model.layers.add(s[:tag]) if s[:tag]
        if s[:material]
          m = model.materials[s[:material]] || model.materials.add(s[:material])
          g.material = m
        end
        created << { 'name' => s[:name], 'id' => g.persistent_id.to_s, 'solid' => g.manifold?,
                     'size_mm' => [g.bounds.width, g.bounds.height, g.bounds.depth].map { |l| l.to_mm.round } }
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'ok' => true, 'view' => view, 'created' => created, 'group_id' => holder&.persistent_id&.to_s,
      'note' => view == 'plan' ? 'SVG x → model X, SVG y down → model -Y with the drawing\'s lowest edge on origin_mm; extruded up from origin z + offset_mm.' :
                                 'SVG x → model X, SVG y down → model -Z with the drawing\'s lowest point on origin_mm (ground line); pushed back into +Y from origin y + offset_mm.' }
  end
end
