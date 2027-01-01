# frozen_string_literal: true

# Finds walls, doors, windows, columns and room names in the linework of a floor plan (DXF).
#
# Pure Ruby, read-only. The result is a draft: everything assumed or not understood is listed in
# "check", so the user can approve or correct it before anything is built.
#
# How it works: the plan is turned square, then a line is swept along each wall direction. Wherever two
# faces of the wall layers run side by side at a wall's distance there is a wall. Breaks in a wall are
# explained by a crossing wall, a column, a door or a window; what is left over is reported.
module AISketchBridge
  module PlanReader
    %i[MIN_THICK MAX_THICK MIN_OPENING MAX_OPENING SNAP TOUCH PLAN_GAP MAX_SEGMENTS MAX_WALLS MAX_PARTS MAX_COLUMN SEAT DIMS FAR WORDS DASHED_TYPE DASHED_LAYER NO_NAME ROLES Seg Arc Mark Wall Opening].each { |c| remove_const(c) if const_defined?(c, false) }
    MIN_THICK = 60.0
    MAX_THICK = 500.0
    MIN_OPENING = 400.0
    MAX_OPENING = 8000.0
    SNAP = 2.0          # mm, lines this close are one line
    TOUCH = 30.0        # mm, drafting slack where parts meet
    PLAN_GAP = 2500.0   # mm, wall groups further apart are separate drawings
    MAX_SEGMENTS = 120_000
    MAX_WALLS = 1500    # more than this is a sheet of many plans or hatching
    MAX_PARTS = 200     # in an answer to an AI client
    MAX_COLUMN = 3000.0 # mm, on a layer for columns; elsewhere a long outline is a piece of wall
    SEAT = 100.0        # mm a window frame may reach into the wall beside it
    DIMS = 4000.0       # mm, the outer chains of dimensions stand this far outside a region drawn around the walls
    FAR = 10_000.0      # mm, an origin further outside the walls belongs to another plan

    # Words in layer and block names, without accents. Longer words are tried first.
    WORDS = {
      ignore: %w[DIM KICHTHUOC KT TRUC GRID AXIS HATCH TEXT CHU GHICHU NOTE ANNO KHUNGTEN TITLE VIEWPORT DEFPOINTS NOITHAT NT
                 FURN FURNITURE THIETBI TB SANITARY WC CAY TREE CANH SAN FLOOR GACH THANG STAIR MAI ROOF TRAN CEILING DIEN NUOC],
      window: %w[CUASO CS WINDOW WIND WIN GLAZ GLASS KINH VENTANA],
      door: %w[CUADI CD DOOR PUERTA],
      opening: %w[CUA OPENING],
      column: %w[COT COLUMN COLS COL PILLAR],
      wall: %w[TUONG WALL WALLS VACH XAY MURO PARED]
    }.freeze
    # Dashed lines show what is above or hidden (beams, eaves, axes), never a wall, a door or glass.
    DASHED_TYPE = /HIDDEN|DASH|KHUAT|CENTER|PHANTOM|DOT|DIVIDE|ACAD_ISO(?!01)/
    DASHED_LAYER = /KHUAT|HIDDEN|HIDE|DASH/
    # Blocks AutoCAD names itself: A$C and hexadecimal digits, *U and a number. CD or CS in there means nothing.
    NO_NAME = /\A(?:.*[$|])?(?:A\$C\h+|\*[A-Z]\d+)(?:_\d+)*\z/i
    ROLES = %w[wall door window column ignore].freeze

    Seg = Struct.new(:a, :b, :role, :layer, :dashed, :mark)
    Arc = Struct.new(:c, :r, :p, :q, :m, :role, :mark, :layer)
    # One door or window symbol (a block or a closed outline): its box on the squared plan.
    Mark = Struct.new(:box, :role, :radius) do
      def span(axis)
        axis == :x ? [box[0], box[2]] : [box[1], box[3]]
      end

      def band(axis)
        span(axis == :x ? :y : :x)
      end
    end
    # A straight wall along the sweep: across = [lo, hi], along = [s, e].
    Wall = Struct.new(:axis, :lo, :hi, :s, :e, :openings, :id) do
      def thick
        hi - lo
      end

      def length
        e - s
      end

      def rect
        axis == :x ? [s, lo, e, hi] : [lo, s, hi, e]
      end
    end
    Opening = Struct.new(:kind, :s, :e, :hinge, :swing, :leaves, :sure)

    class << self
      def read(request)
        recognise(Drawing.open_file(request['path']), request)
      end

      def recognise(doc, request = {})
        mapping = layer_mapping(request['layer_roles'])
        region = Drawing.validate_region(request['region'])&.map { |v| v / doc[:scale] }
        raw = collect(doc, region, mapping)
        thin_out(raw, doc[:scale])
        notes = []
        wall_layers = choose_wall_layers(raw, doc[:scale], notes)
        scale = choose_scale(raw, wall_layers, doc, notes)
        turn = main_angle(raw[:segs].select { |s| wall_layers[s.layer] })
        flat = square(raw, scale, turn)
        walls = find_walls(wall_lines(flat, wall_layers))
        if walls.empty?
          return { 'status' => 'no_walls', 'layers' => layer_report(raw, wall_layers), 'check' => notes,
                   'next_step' => 'No pairs of parallel lines at a wall distance were found. Ask the user which layers are walls and pass them in layer_roles, or give a region around the floor plan.' }
        end

        raise ArgumentError, "More than #{MAX_WALLS} wall pieces here. Give a region around one floor plan, or name the wall layers in layer_roles." if walls.size > MAX_WALLS && request['region']

        groups = plan_groups(walls)
        if groups.size > 1 && !request['region']
          # A DWG that SketchUp reads comes without its texts. The order on the sheet would name floors that are not there, and pieces of a
          # car park that only its title ties together are missing.
          if flat[:texts].empty?
            plans = SheetPlans.of_sheet(walls, flat, doc[:scale] / scale, turn).map { |p| { 'title' => nil, 'size_mm' => [p.box[2] - p.box[0], p.box[3] - p.box[1]].map(&:round), 'region_mm' => p.region, 'columns' => p.columns.size } }
            return { 'status' => 'choose_region', 'plans' => plans, 'storeys_from' => 'nothing: the file came without texts',
                     'next_step' => 'The file came without any text (a DWG loses them where there is no AutoCAD), so nothing says which plan is which floor, and plans may be missing. Do not go by their order. Ask the user to save the whole drawing as DXF (AutoCAD: SAVEAS, DXF) and read that; or to name the floor of each plan here.' }
          end
          plans, named = SheetPlans.entries(SheetPlans.of_sheet(walls, flat, doc[:scale] / scale, turn), doc[:scale] / scale, turn)
          return { 'status' => 'choose_region', 'plans' => plans, 'storeys_from' => named ? 'titles' : 'the order on the sheet',
                   'next_step' => 'The file holds several plans. storeys says which floor each one seems to be, origin_mm lays them over one another by shared columns and walls. Tell the user what you take each plan for; ask when storeys_from is the order on the sheet or lines_up is a guess. A plan without storeys has a title that names no floor (a section, wiring) or no title at all: say so to the user instead of leaving it out silently. Then either put them under the 2D plan panel with underlays of edit_plan2d, or call again once per floor with its region_mm as region, its storey number and its origin_mm.' }
        end

        raise ArgumentError, "More than #{MAX_WALLS} wall pieces here. Name the wall layers in layer_roles." if walls.size > MAX_WALLS

        symbols = find_symbols(flat)
        flat[:frames], flat[:symbols] = symbols.partition { |_, m| elevation?(m) }.map(&:to_h)
        drawn = flat[:segs].reject { |g| g.dashed || flat[:frames].key?(g.mark) }
        flat[:marks] = drawn.select { |g| %i[door window opening].include?(g.role) }
        # Glass runs along an axis from jamb to jamb; the short strokes of furniture would only cost time.
        flat[:other] = drawn.reject do |g|
          dx, dy = (g.b[0] - g.a[0]).abs, (g.b[1] - g.a[1]).abs
          [dx, dy].min >= 1 || [dx, dy].max < MIN_OPENING - 2 * TOUCH || (wall_layers[g.layer] && walls.size > 300)
        end
        columns = find_columns(flat)
        walls, loose = explain_breaks(walls, flat, columns, notes)
        symbols_in_solid_walls(walls, flat)
        walls = windows_in_solid_walls(walls, flat)
        doors_by_elevation(walls, flat, notes)
        walls = join(walls, loose)
        result(doc, flat, walls, columns, loose, notes, scale, turn, raw, wall_layers, request)
      end

      # ------------------------------------------------------------------ reading

      def layer_mapping(value)
        return {} if value.nil?
        unless value.is_a?(Hash) && value.keys.all? { |k| ROLES.include?(k) } && value.values.all? { |v| v.is_a?(Array) && v.size <= 64 && v.all?(String) }
          raise ArgumentError, "layer_roles maps #{ROLES.join(', ')} to lists of layer names."
        end

        value.each_with_object({}) { |(role, names), out| names.each { |n| out[n.downcase] = role.to_sym } }
      end

      def plain(name)
        name.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').tr('đĐ', 'dD').upcase
      rescue StandardError
        name.to_s.upcase
      end

      # Role of a layer or block name: whole words first, then words written together (TUONG200, CUA SO).
      def role_of(name)
        return nil if name.to_s.match?(NO_NAME)

        text = plain(name.to_s.split(/[$|]/).last)
        words = text.split(/[^A-Z]+/).reject(&:empty?)
        joined = words.each_cons(2).map(&:join)
        WORDS.each { |role, list| return role if (list & joined).any? }
        %i[wall column window door opening ignore].each { |role| return role if (WORDS[role] & words).any? }
        packed = words.join
        %i[wall window door opening column ignore].each { |role| return role if WORDS[role].any? { |w| w.size > 4 && packed.include?(w) } }
        nil
      end

      def collect(doc, region, mapping)
        out = { segs: [], arcs: [], texts: [], dims: [], shapes: [], curved: Hash.new(0), hidden: Hash.new(0) }
        roles = Hash.new { |h, n| h[n] = mapping.key?(n.downcase) ? mapping[n.downcase] : role_of(n) }
        block_roles = Hash.new { |h, n| h[n] = (role_of(n) unless role_of(n) == :wall) } # a wall cabinet is no wall
        hidden = Hash.new { |h, n| l = doc[:layers][n]; h[n] = !l.nil? && (l[:color].to_i.negative? || l[:flags].to_i.anybits?(1)) }
        within = ->(pts, r) { r.nil? || pts.any? { |x, y| x.between?(r[0], r[2]) && y.between?(r[1], r[3]) } }
        inside = ->(pts) { within.(pts, region) }
        wide = region && [-1, -1, 1, 1].each_with_index.map { |way, i| region[i] + way * DIMS / doc[:scale] }
        near = ->(pts) { within.(pts, wide) }

        dashed = Hash.new { |h, n| h[n] = plain(n).match?(DASHED_LAYER) || plain(doc[:layers][n]&.dig(:ltype)).match?(DASHED_TYPE) }
        marks = 0

        walk = lambda do |ents, depth, move, parent_layer, parent_role, mark|
          tp = Drawing.mover(move)
          ents.each do |ent|
            layer = ent[:layer] == '0' && parent_layer ? parent_layer : ent[:layer]
            if hidden[layer]
              out[:hidden][layer] += 1
              next
            end
            role = mapping.key?(layer.downcase) ? mapping[layer.downcase] : (parent_role || roles[layer])
            dash = ent[:ltype] ? plain(ent[:ltype]).match?(DASHED_TYPE) || plain(layer).match?(DASHED_LAYER) : dashed[layer]
            case ent[:type]
            when 'INSERT'
              kind = parent_role || block_roles[ent[:name]] || (%i[door window opening column ignore].include?(role) ? role : nil)
              # Attributes stand in the drawing, not in the block. Those of doors and columns are marks, no names.
              walk.call(ent[:texts], depth, move, layer, nil, nil) if ent[:texts] && !%i[door window opening column].include?(kind)
              block = doc[:blocks][ent[:name]]
              next if block.nil? || depth >= Drawing::MAX_BLOCK_DEPTH

              box = Drawing.world_bbox(doc, ent)
              corners = [[box[0], box[1]], [box[2], box[1]], [box[2], box[3]], [box[0], box[3]]].map(&tp)
              out[:shapes] << [corners, kind] if kind == :column && inside.(corners)
              inner = mark || (%i[door window opening].include?(kind) ? marks += 1 : nil)
              walk.call(block[:entities], depth + 1, Drawing.moving(move, ent, block[:base]), layer, kind, inner)
            when 'LINE'
              add_seg(out, tp.(ent[:p][0, 2]), tp.(ent[:p][2, 2]), role, layer, inside, dash, mark)
            when 'POLYLINE'
              pts = ent[:pts].map(&tp)
              pts += [pts.first] if ent[:closed] && pts.size > 2
              own = mark || (ent[:closed] && %i[door window opening].include?(role) ? marks += 1 : nil)
              pts.each_cons(2).with_index do |(a, b), i|
                if ent[:bulges][i].to_f.abs > 0.01
                  add_bulge(out, ent[:pts][i], ent[:pts][(i + 1) % ent[:pts].size], ent[:bulges][i], tp, role, layer, inside, own)
                else
                  add_seg(out, a, b, role, layer, inside, dash, own)
                end
              end
              closed = pts.size > 3 && Math.hypot(pts[0][0] - pts[-1][0], pts[0][1] - pts[-1][1]) < 1e-6
              # COT_VACH holds columns and walls: there the closed outlines are the columns.
              shape = role == :wall && !mapping.key?(layer.downcase) && (plain(layer).split(/[^A-Z]+/) & WORDS[:column]).any? ? :column : role
              out[:shapes] << [pts, shape] if closed && %i[column wall].include?(shape) && inside.(pts)
            when 'ARC'
              c, r = ent[:c], ent[:r]
              sweep = (ent[:a1] - ent[:a0]) % 360.0
              on = ->(deg) { tp.([c[0] + r * Math.cos(deg * Math::PI / 180), c[1] + r * Math.sin(deg * Math::PI / 180)]) }
              add_arc(out, tp.(c), on.(ent[:a0]), on.(ent[:a0] + sweep), on.(ent[:a0] + sweep / 2), role, layer, inside, mark)
            when 'CIRCLE'
              c, r = ent[:c], ent[:r]
              pts = [[c[0] - r, c[1] - r], [c[0] + r, c[1] - r], [c[0] + r, c[1] + r], [c[0] - r, c[1] + r]].map(&tp)
              out[:shapes] << [pts, :column] if role == :column && inside.(pts)
            when 'TEXT'
              at = tp.(ent[:p])
              out[:texts] << [ent[:text], at, ent[:h], layer] if inside.([at])
            when 'DIMENSION'
              pts = ent.values_at(:p1, :p2, :line).map(&tp)
              out[:dims] << [*pts, ent[:text]] if ent[:kind] < 2 && near.(pts)
            end
          end
        end
        walk.call(doc[:entities], 0, nil, nil, nil, nil)
        seen_from_above(out, doc[:scale], dashed)
        out
      end

      # Some offices draw everything below the cut on a layer called KHUAT, doors and glass included. A layer with door
      # swings is no layer of hidden lines.
      def seen_from_above(raw, scale, dashed)
        swings = raw[:arcs].select do |a|
          next unless dashed[a.layer] && (a.r * scale).between?(550, 1300)

          chord = Math.hypot(a.p[0] - a.q[0], a.p[1] - a.q[1])
          chord.between?(a.r * 1.2, a.r * 1.6) && Math.hypot(a.m[0] - a.p[0], a.m[1] - a.p[1]) < a.r
        end
        solid = swings.group_by(&:layer).select { |_, list| list.size >= 3 }
        raw[:segs].each { |g| g.dashed = false if g.dashed && solid.key?(g.layer) } if solid.any?
      end

      # Furniture, fittings and equipment are most of the lines of a large drawing. Where layers say which lines are
      # walls, the short strokes that no name explains are left out before the drawing counts as too large.
      def thin_out(raw, scale)
        return if raw[:segs].size <= MAX_SEGMENTS

        if raw[:segs].any? { |g| g.role == :wall }
          raw[:segs].select! { |g| g.role || Math.hypot(g.b[0] - g.a[0], g.b[1] - g.a[1]) * scale >= MIN_OPENING - 2 * TOUCH }
        end
        raise ArgumentError, "More than #{MAX_SEGMENTS} lines here. Give a region around one floor plan." if raw[:segs].size > MAX_SEGMENTS
      end

      def add_seg(out, a, b, role, layer, inside, dashed, mark)
        out[:segs] << Seg.new(a, b, role, layer, dashed, mark) if role != :ignore && inside.([a, b]) && (a[0] != b[0] || a[1] != b[1])
      end

      def add_arc(out, c, p, q, m, role, layer, inside, mark)
        return if role == :ignore || !inside.([c, p, q])

        out[:arcs] << Arc.new(c, Math.hypot(p[0] - c[0], p[1] - c[1]), p, q, m, role, mark, layer)
        out[:curved][layer] += 1 if role == :wall
      end

      # A bulged polyline edge as an arc: bulge = tan(angle / 4).
      def add_bulge(out, a, b, bulge, tp, role, layer, inside, mark)
        dx, dy = b[0] - a[0], b[1] - a[1]
        k = (1.0 / bulge - bulge) / 4.0
        c = [(a[0] + b[0]) / 2 - dy * k, (a[1] + b[1]) / 2 + dx * k]
        m = [(a[0] + b[0]) / 2 + dy * bulge / 2, (a[1] + b[1]) / 2 - dx * bulge / 2]
        add_arc(out, tp.(c), tp.(a), tp.(b), tp.(m), role, layer, inside, mark)
      end

      # ------------------------------------------------- layers, unit, direction

      def pair_length(segs, scale)
        turn = main_angle(segs)
        walls = find_walls(square({ segs: segs, arcs: [], texts: [], shapes: [] }, scale, turn)[:segs])
        walls.sum(&:length) / scale
      end

      def choose_wall_layers(raw, scale, notes)
        named = raw[:segs].select { |s| s.role == :wall }.map(&:layer).uniq
        return named.to_h { |l| [l, true] } if named.any?

        scores = raw[:segs].select { |s| s.role.nil? && !s.dashed }.group_by(&:layer).transform_values { |list| pair_length(list, scale) }
        best = scores.values.max.to_f
        return {} unless best.positive?

        picked = scores.select { |_, v| v >= best * 0.25 }.keys
        notes << "No layer name says wall. These layers hold the most wall-like line pairs and were used: #{picked.join(', ')}. Confirm with the user."
        picked.to_h { |l| [l, true] }
      end

      def choose_scale(raw, wall_layers, doc, notes)
        segs = raw[:segs].select { |s| wall_layers[s.layer] }
        own = pair_length(segs, doc[:scale])
        best, length = [1.0, 10.0, 1000.0, 25.4].map { |s| [s, pair_length(segs, s)] }.max_by(&:last)
        return doc[:scale] if length <= 0 || own >= length * 0.5

        notes << "The file says its unit is #{doc[:unit_name]}, but the walls only make sense with 1 unit = #{best} mm. That was used. Check one known dimension with the user."
        best
      end

      # Direction shared by most line length, folded into -45..45 degrees.
      def main_angle(segs)
        bins = Hash.new { |h, k| h[k] = [0.0, 0.0] }
        segs.each do |s|
          dx, dy = s.b[0] - s.a[0], s.b[1] - s.a[1]
          deg = (Math.atan2(dy, dx) * 180 / Math::PI) % 90.0
          len = Math.hypot(dx, dy)
          key = (deg * 2).round % 180
          deg -= 90.0 if deg > 89.7
          bins[key][0] += len
          bins[key][1] += len * deg
        end
        return 0.0 if bins.empty?

        len, sum = bins.values.max_by(&:first)
        deg = sum / len
        deg -= 90.0 if deg > 45.0
        deg.abs < 0.02 ? 0.0 : deg
      end

      def square(raw, scale, turn)
        a = -turn * Math::PI / 180
        co, si = Math.cos(a) * scale, Math.sin(a) * scale
        f = ->(p) { [p[0] * co - p[1] * si, p[0] * si + p[1] * co] }
        { segs: raw[:segs].map { |s| Seg.new(f.(s.a), f.(s.b), s.role, s.layer, s.dashed, s.mark) },
          arcs: raw[:arcs].map { |r| Arc.new(f.(r.c), r.r * scale, f.(r.p), f.(r.q), f.(r.m), r.role, r.mark, r.layer) },
          texts: raw[:texts].map { |t, p, h, l| [t, f.(p), h * scale, l] },
          dims: (raw[:dims] || []).map { |a, b, l, t| [f.(a), f.(b), f.(l), t] },
          shapes: raw[:shapes].map { |pts, role| [pts.map(&f), role] } }
      end

      # -------------------------------------------------------------------- walls

      # Wall lines without the dashed ones, unless the whole layer is drawn dashed.
      # The lines that may be faces of walls. An open leaf stands as far from the wall beside it as a wall is thick, so
      # lines from the centre of a door swing to one of its ends are left out.
      def wall_lines(flat, layers)
        swings = Hash.new { |h, k| h[k] = [] }
        flat[:arcs].each { |a| swings[a.c.map { |v| (v / 100).floor }] << a if a.r.between?(450, 1800) }
        close = ->(p, q) { (p[0] - q[0]).abs <= 30 && (p[1] - q[1]).abs <= 30 }
        leaf = lambda do |from, to|
          x, y = from.map { |v| (v / 100).floor }
          (x - 1..x + 1).any? { |i| (y - 1..y + 1).any? { |j| swings.key?([i, j]) && swings[[i, j]].any? { |a| close.(from, a.c) && (close.(to, a.p) || close.(to, a.q)) } } }
        end
        solid_lines(flat[:segs].select { |s| layers[s.layer] && !(swings.any? && (leaf.(s.a, s.b) || leaf.(s.b, s.a))) })
      end

      # Pieces of wall drawn dashed on a wall layer: walls of a floor above, or an office that dashes its concrete.
      # They are not read as walls, but they are said.
      def dashed_walls(flat, layers, walls)
        lines = flat[:segs].select { |s| layers[s.layer] }
        dashed = lines.select(&:dashed)
        return [] if dashed.empty? || solid_lines(lines).size == lines.size

        found = join(find_walls(dashed), []).select { |w| w.length >= 400 }.sort_by { |w| -w.length }.map(&:rect)
        found.reject do |r|
          walls.any? { |w| (o = w.rect) && [r[2], o[2]].min - [r[0], o[0]].max > 0 && [r[3], o[3]].min - [r[1], o[1]].max > 0 && [r[2], o[2]].min - [r[0], o[0]].max >= (r[2] - r[0]) * 0.8 && [r[3], o[3]].min - [r[1], o[1]].max >= (r[3] - r[1]) * 0.8 }
        end
      end

      # Windows that stand in no wall: a narrow frame with its glass, in front of the facade or between two bays. Which
      # wall holds them is for the user to say. Boxes on the squared plan, the widest first.
      def lone_windows(flat, layers, walls)
        lines = flat[:segs].filter_map do |g|
          next if g.dashed || layers[g.layer] || %i[door column].include?(g.role)

          axis = (g.a[1] - g.b[1]).abs < 1 ? :x : (g.a[0] - g.b[0]).abs < 1 ? :y : next
          i, j = axis == :x ? [0, 1] : [1, 0]
          s, e = [g.a[i], g.b[i]].minmax
          [axis, s, e, g.a[j]] if (e - s).between?(600, 6000)
        end.uniq
        glass = lines.group_by { |axis, s, e, _| [axis, ((s + e) / 1000).round] }
        lines.group_by { |axis, s, e, _| [axis, s.round, e.round] }.values.flat_map do |list|
          list.sort_by(&:last).each_cons(2).to_a.concat(list.sort_by(&:last).each_cons(3).map { |a, _, c| [a, c] }).filter_map do |a, b|
            axis, s, e, lo = a
            hi = b[3]
            next unless (hi - lo).between?(80, 260)

            at = ((s + e) / 1000).round
            near = [at - 1, at, at + 1].flat_map { |k| glass[[axis, k]] || [] }.select { |_, p, q, v| p.between?(s - 1, s + 80) && q.between?(e - 80, e + 1) && v.between?(lo - 260, hi + 260) }.map(&:last).uniq
            inside = near.count { |v| v.between?(lo + 5, hi - 5) }
            # More strokes beside it: steps, louvres, shelves.
            next unless inside.between?(1, 2) && near.size == inside + 2

            axis == :x ? [s, lo, e, hi] : [lo, s, hi, e]
          end
        end.uniq.reject { |r| walls.any? { |w| (o = w.rect) && [r[2], o[2]].min - [r[0], o[0]].max > 20 && [r[3], o[3]].min - [r[1], o[1]].max > 20 } }.sort_by { |r| -[r[2] - r[0], r[3] - r[1]].max }
      end

      def solid_lines(segs)
        solid = segs.reject(&:dashed)
        solid.size * 2 >= segs.size ? solid : segs
      end

      # Lines along one axis as { offset => [[from, to], ...] }, joined where they touch.
      def face_lines(segs, axis)
        i, j = axis == :x ? [0, 1] : [1, 0]
        list = segs.filter_map do |s|
          run = (s.b[i] - s.a[i]).abs
          next if run < 5.0 || (s.b[j] - s.a[j]).abs > [run * 0.003, 0.5].max

          [(s.a[j] + s.b[j]) / 2, [s.a[i], s.b[i]].min, [s.a[i], s.b[i]].max]
        end
        list.sort_by!(&:first)
        faces = []
        list.each do |c, s, e|
          faces << [c, []] if faces.empty? || c - faces[-1][0] > SNAP
          faces[-1][1] << [s, e]
        end
        faces.map { |c, spans| [c, merge(spans, 1.0)] }
      end

      def merge(spans, gap)
        spans.sort.each_with_object([]) do |(s, e), out|
          if out.any? && s - out[-1][1] <= gap
            out[-1][1] = [out[-1][1], e].max
          else
            out << [s, e]
          end
        end
      end

      def find_walls(segs)
        faces = { x: face_lines(segs, :x), y: face_lines(segs, :y) }
        faces.flat_map { |axis, lines| sweep(lines, axis) }
      end

      def sweep(lines, axis)
        events = lines.flat_map { |c, spans| spans.flat_map { |s, e| [[s, 1, c], [e, 0, c]] } }.sort
        active = []
        strips = []
        last = nil
        events.each do |t, open, c|
          strips << [last, t, active.dup] if last && t - last > 0.5 && active.size > 1
          last = t if last.nil? || t - last > 0.5
          if open == 1
            active.insert(active.bsearch_index { |v| v >= c } || active.size, c)
          else
            active.delete_at(active.index(c))
          end
        end

        sure = Hash.new(0.0)
        strips.each { |s, e, act| bundles(act).each { |b| sure[thickness(b[-1] - b[0])] += e - s if b.size == 2 && b[1] - b[0] >= MIN_THICK } }
        usual = sure.select { |_, len| len >= sure.values.max.to_f * 0.05 }.keys

        bands = Hash.new { |h, k| h[k] = [] }
        strips.each { |s, e, act| bundles(act).each { |b| pairs(b, usual).each { |lo, hi| bands[[lo, hi]] << [s, e] } } }
        same_faces(bands).flat_map do |(lo, hi), spans|
          merge(spans, 1.0).select { |s, e| e - s >= [hi - lo, 100.0].max - 1.0 }.map { |s, e| Wall.new(axis, lo, hi, s, e, []) }
        end
      end

      # Pieces of one wall drawn a few millimetres apart get the faces of the longest piece.
      def same_faces(bands)
        bands.sort_by { |_, spans| -spans.sum { |s, e| e - s } }.each_with_object({}) do |((lo, hi), spans), out|
          key = out.keys.find { |a, b| (a - lo).abs <= 5 && (b - hi).abs <= 5 } || [lo, hi]
          (out[key] ||= []).concat(spans)
        end
      end

      def thickness(value)
        near = (value / 5.0).round * 5.0
        (value - near).abs <= 1.0 ? near : value.round(1)
      end

      # Neighbouring faces that are never further apart than a wall is thick.
      def bundles(offsets)
        offsets.slice_when { |a, b| b - a > MAX_THICK }.select { |b| b.size > 1 }
      end

      def pairs(bundle, usual)
        total = bundle[-1] - bundle[0]
        return total >= MIN_THICK ? [[bundle[0], bundle[1]]] : [] if bundle.size == 2
        return [[bundle[0], bundle[-1]]] if total.between?(MIN_THICK, MAX_THICK) && (usual.include?(thickness(total)) || bundle.each_cons(2).none? { |a, b| usual.include?(thickness(b - a)) })

        return [] if bundle.size > 12 # hatching or a very dense drawing

        taken = {}
        fits = bundle.combination(2).select { |a, b| usual.include?(thickness(b - a)) }.sort_by { |a, b| b - a }
        found = fits.each_with_object([]) do |(a, b), out|
          inner = bundle.select { |v| v.between?(a, b) }
          next if inner.any? { |v| taken[v] }

          inner.each { |v| taken[v] = true }
          out << [a, b]
        end
        # Two walls back to back share a face.
        fits.each do |a, b|
          next if taken[a].nil? == taken[b].nil? || bundle.any? { |v| v > a && v < b }

          taken[a] = taken[b] = true
          found << [a, b]
        end
        found
      end

      # ----------------------------------------------------- drawings on one sheet

      def plan_groups(walls)
        boxes = islands(walls)
        big = boxes.map { |b| (b[2] - b[0]) * (b[3] - b[1]) }.max
        boxes.select { |b| (b[2] - b[0]) * (b[3] - b[1]) >= big * 0.15 && [b[2] - b[0], b[3] - b[1]].min > 1500 }.sort_by { |b| [b[0], b[1]] }
      end

      # The boxes of walls that stand together.
      def islands(walls)
        boxes = walls.map(&:rect)
        loop do
          merged = []
          boxes.each do |b|
            hit = merged.find { |m| m[0] - PLAN_GAP < b[2] && b[0] - PLAN_GAP < m[2] && m[1] - PLAN_GAP < b[3] && b[1] - PLAN_GAP < m[3] }
            hit ? hit.replace(Drawing.merge_bbox(hit, b)) : merged << b.dup
          end
          done = merged.size == boxes.size
          boxes = merged
          break if done
        end
        boxes
      end

      # file_mm: region_mm uses the unit written in the file, like mode summary does, even when that unit is wrong.
      def plan_entry(box, flat, file_mm, turn)
        title = flat[:texts].select { |t, p, _, _| t =~ /\p{L}{3}/ && p[0].between?(box[0] - 1000, box[2] + 1000) && p[1].between?(box[1] - 6000, box[3] + 6000) && !(p[0].between?(box[0], box[2]) && p[1].between?(box[1], box[3])) }.max_by { |t| t[2] }
        corners = [[box[0], box[1]], [box[2], box[1]], [box[2], box[3]], [box[0], box[3]]].map { |p| unturn(p, turn) }
        xs, ys = corners.map(&:first), corners.map(&:last)
        { 'title' => title && title[0][0, 80], 'size_mm' => [(box[2] - box[0]).round, (box[3] - box[1]).round],
          'region_mm' => { 'min_mm' => [xs.min - 1200, ys.min - 1200].map { |v| (v * file_mm).round(1) }, 'max_mm' => [xs.max + 1200, ys.max + 1200].map { |v| (v * file_mm).round(1) } } }
      end

      def unturn(p, turn)
        a = turn * Math::PI / 180
        [p[0] * Math.cos(a) - p[1] * Math.sin(a), p[0] * Math.sin(a) + p[1] * Math.cos(a)]
      end

      def find_columns(flat)
        # With a layer for columns, a small closed outline on a wall layer is a piece of wall.
        own = flat[:shapes].any? { |_, role| role == :column }
        flat[:shapes].filter_map do |pts, role|
          box = Drawing.bbox_of(pts)
          w, d = box[2] - box[0], box[3] - box[1]
          most = role == :column ? MAX_COLUMN : 1500
          next unless w.between?(80, most) && d.between?(80, most)
          next if role == :wall && (own || [w, d].max > [w, d].min * 2.5)

          box
        end.uniq { |b| b.map { |v| (v / 20).round } }
      end

      # --------------------------------------------------- door and window symbols

      def find_symbols(flat)
        points = Hash.new { |h, k| h[k] = [] }
        role = {}
        radius = Hash.new(0.0)
        flat[:segs].each do |g|
          next if g.mark.nil? || g.dashed

          points[g.mark].push(g.a, g.b)
          role[g.mark] ||= g.role
        end
        flat[:arcs].each do |a|
          next if a.mark.nil?

          points[a.mark].push(a.p, a.q, a.m)
          role[a.mark] ||= a.role
          radius[a.mark] = [radius[a.mark], a.r].max
        end
        points.to_h { |id, pts| [id, Mark.new(Drawing.bbox_of(pts), role[id], radius[id])] }
      end

      # The front view of a door or window, laid flat on the plan beside its opening. A plain door
      # symbol is as large, but there the swing is about as wide as the symbol.
      def elevation?(mark)
        w, d = mark.box[2] - mark.box[0], mark.box[3] - mark.box[1]
        [w, d].min > MAX_THICK + 100 && mark.radius < [w, d].max * 0.4
      end

      # How deep the front view beside this opening is, nil if there is none as wide as the opening.
      def elevation_depth(wall, opening, flat)
        width = opening.e - opening.s
        flat[:frames].values.filter_map do |m|
          s, e = m.span(wall.axis)
          lo, hi = m.band(wall.axis)
          next unless lo <= wall.hi + TOUCH && hi >= wall.lo - TOUCH
          next unless [e, opening.e].min - [s, opening.s].max >= width * 0.9 && e - s <= width * 1.25

          hi - lo
        end.max
      end

      # Openings with the same symbol, told apart by the front view laid beside them: a door is taller
      # than the windows, or has no front view while the windows have one.
      def doors_by_elevation(walls, flat, notes)
        list = walls.flat_map { |w| w.openings.map { |o| [o, elevation_depth(w, o, flat)] } }
        depths = list.filter_map(&:last)
        return if depths.size < 3

        low = depths.select { |d| d <= 1900 }
        usual = depths.group_by { |d| (d / 50).round }.values.max_by(&:size)
        return if low.size < 2 && usual.size < 3

        limit = low.size >= 2 ? 1900 : usual.max + 150
        changed = false
        list.each do |o, depth|
          next if o.sure

          o.kind = depth && depth <= limit ? 'window' : 'door'
          o.sure = changed = true
        end
        notes << 'Doors and windows share one symbol here. They were told apart by the front views laid beside the openings: no front view, or a taller one, was read as a door. Show the user the list of doors and windows to confirm.' if changed
      end

      # Openings drawn as a symbol over a wall whose faces run through: the symbol that fills the wall
      # from face to face gives the true width, sliding leaves and tracks beside it do not.
      def symbols_in_solid_walls(walls, flat)
        walls.each do |w|
          flat[:symbols].each_value do |m|
            s, e = m.span(w.axis)
            lo, hi = m.band(w.axis)
            next unless (e - s).between?(MIN_OPENING, MAX_OPENING) && s >= w.s - 1 && e <= w.e + 1
            next unless lo.between?(w.lo - 40, w.lo + 10) && hi.between?(w.hi - 10, w.hi + 40)
            next if w.openings.any? { |o| o.s < e - 1 && o.e > s + 1 }

            w.openings << (evidence(s, e, w, flat) || Opening.new('window', s, e, nil, nil, nil, false))
          end
          w.openings.sort_by!(&:s)
        end
      end

      # ------------------------------------------------------ breaks and openings

      def explain_breaks(walls, flat, columns, notes)
        loose = []
        out = []
        walls.group_by { |w| [w.axis, w.lo.round, w.hi.round] }.each_value do |row|
          row.sort_by!(&:s)
          cross = walls.select { |w| w.axis != row[0].axis }
          posts = columns.map { |b| row[0].axis == :x ? [b[1], b[3], b[0], b[2]] : [b[0], b[2], b[1], b[3]] }
          current = row.shift
          reach_back(current, cross, posts, flat, walls)
          row.each do |nxt|
            found = explain(current.e, nxt.s, current, cross, posts, flat) unless thinner_wall?(current, current.e, nxt.s, walls)
            if found
              current.openings.concat(found, nxt.openings)
              current.e = nxt.e
            else
              gap = nxt.s - current.e
              loose << [current.axis, current.lo, current.hi, current.e, nxt.s] if gap <= 4000
              reach_on(current, cross, posts, flat, walls)
              out << current
              current = nxt
              reach_back(current, cross, posts, flat, walls)
            end
          end
          reach_on(current, cross, posts, flat, walls)
          out << current
        end
        notes << 'Some door swings were not found; hinge side and swing are missing there.' if out.any? { |w| w.openings.any? { |o| o.kind == 'door' && o.hinge.nil? } }
        [out, loose]
      end

      # Openings that fill the break [s, e], [] if walls or columns fill it, nil if it stays unexplained.
      def explain(s, e, wall, cross, posts, flat)
        return [] if e - s <= TOUCH

        rest = [[s, e]]
        fill = cross.select { |c| c.s - TOUCH <= wall.hi && c.e + TOUCH >= wall.lo }.map { |c| [c.lo, c.hi] }
        fill += posts.select { |p| p[0] - TOUCH <= wall.hi && p[1] + TOUCH >= wall.lo }.map { |p| p[2, 2] }
        fill.each { |a, b| rest = rest.flat_map { |x, y| b <= x || a >= y ? [[x, y]] : [[x, [a, x].max], [[b, y].min, y]] } }
        rest = rest.select { |x, y| y - x > TOUCH }
        found = rest.map { |x, y| (y - x).between?(MIN_OPENING, MAX_OPENING) ? evidence(x, y, wall, flat) : nil }
        found.all? ? found : nil
      end

      def evidence(s, e, wall, flat)
        width = e - s
        i, j = wall.axis == :x ? [0, 1] : [1, 0]
        slack = wall.thick / 2 + 80
        swings = flat[:arcs].select do |a|
          a.role != :wall && a.c[j].between?(wall.lo - slack, wall.hi + slack) && [(a.c[i] - s).abs, (a.c[i] - e).abs].min <= 90 &&
            (a.r.between?(width * 0.75, width * 1.15) || a.r.between?(width * 0.2, width * 0.62))
        end
        if swings.any? && fills?(swings, s, e, wall, flat)
          big = swings.max_by(&:r)
          double = big.r < width * 0.7
          side = big.m[j] > (wall.lo + wall.hi) / 2 ? 'plus' : 'minus'
          return Opening.new('door', s, e, double ? 'both' : ((big.c[i] - s).abs < (big.c[i] - e).abs ? 'start' : 'end'), side, double ? 2 : 1, true)
        end

        # Leaves hung inside the opening, with fixed glass or a side leaf next to them.
        inner = flat[:arcs].select do |a|
          %i[door opening].include?(a.role) && a.r.between?(450, 1300) && a.c[j].between?(wall.lo - slack, wall.hi + slack) && a.c[i].between?(s + 90, e - 90)
        end
        # They belong here only when their symbol is as wide as the opening, or the leaves fill half of it.
        inner = inner.select do |a|
          mark = a.mark && (flat[:frames][a.mark] || flat[:symbols][a.mark])
          from, to = mark ? mark.span(wall.axis) : [s, e]
          mark ? [to, e].min - [from, s].max >= width * 0.9 : inner.sum(&:r) >= width * 0.5
        end
        if inner.any?
          side = inner[0].m[j] > (wall.lo + wall.hi) / 2 ? 'plus' : 'minus'
          return Opening.new('door', s, e, nil, side, [inner.map { |a| a.c[i].round }.uniq.size, 2].min, true)
        end

        # Lines of a door or window: along the wall, or a leaf as long as the opening that starts at a jamb.
        near = flat[:marks].select do |g|
          [g.a[j], g.b[j]].max >= wall.lo - TOUCH && [g.a[j], g.b[j]].min <= wall.hi + TOUCH &&
            [g.a[i], g.b[i]].max > s + 1 && [g.a[i], g.b[i]].min < e - 1
        end
        along = near.select { |g| (g.a[j] - g.b[j]).abs < 1 && [g.a[j], g.b[j]].all? { |v| v.between?(wall.lo - TOUCH, wall.hi + TOUCH) } }
        covered = merge(along.map { |g| [[g.a[i], g.b[i]].min.clamp(s, e), [g.a[i], g.b[i]].max.clamp(s, e)] }, 60).sum { |a, b| b - a }
        # Glass lies inside the wall or on both of its faces; a line on one face only belongs to something beside it.
        at = along.map { |g| (g.a[j] + g.b[j]) / 2 }
        glass = covered >= width * 0.6 && (at.any? { |v| v.between?(wall.lo + 5, wall.hi - 5) } || (at.any? { |v| v < wall.lo + 5 } && at.any? { |v| v > wall.hi - 5 }))
        near = near.select do |g|
          run = Math.hypot(g.b[0] - g.a[0], g.b[1] - g.a[1])
          run.between?(width * 0.45, width * 1.15) && [g.a, g.b].any? { |p| p[j].between?(wall.lo - 80, wall.hi + 80) && [(p[i] - s).abs, (p[i] - e).abs].min <= 90 }
        end unless glass
        return Opening.new('window', s, e, nil, nil, nil, true) if near.any? { |g| g.role == :window } && glass
        return Opening.new('door', s, e, nil, nil, nil, true) if near.any? { |g| g.role == :door }
        return Opening.new(glass ? 'window' : 'door', s, e, nil, nil, nil, false) if near.any?

        # Thin lines of an unnamed layer inside the wall, from side to side: glass. Lines on the faces
        # only are a floor edge or a beam. The frame may sit a little in the wall.
        pane = flat[:other].select { |g| (g.a[j] - g.b[j]).abs < 1 && g.a[j].between?(wall.lo + 5, wall.hi - 5) && [g.a[i], g.b[i]].min.between?(s - SEAT, s + TOUCH) && [g.a[i], g.b[i]].max.between?(e - TOUCH, e + SEAT) }
        pane.size >= 1 ? Opening.new('window', s, e, nil, nil, nil, false) : nil
      end

      # A leaf much narrower than the break belongs to it only with a second leaf at the other jamb, or with fixed glass
      # beside it. Else it is a door in the wall around the corner, seen from its end.
      def fills?(swings, s, e, wall, flat)
        i, j = wall.axis == :x ? [0, 1] : [1, 0]
        width = e - s
        at = swings.group_by { |a| (a.c[i] - s).abs < (a.c[i] - e).abs }.values.sum { |list| list.map(&:r).max }
        return true if at >= width * 0.7 || swings.any? { |a| a.r >= width * 0.45 }

        beside = flat[:marks].select { |g| (g.a[j] - g.b[j]).abs < 1 && g.a[j].between?(wall.lo - TOUCH, wall.hi + TOUCH) }
        merge(beside.map { |g| [[g.a[i], g.b[i]].min.clamp(s, e), [g.a[i], g.b[i]].max.clamp(s, e)] }, 60).sum { |a, b| b - a } >= width * 0.3
      end

      # Another wall already stands somewhere in [s, e] on the same line.
      def built_there?(wall, s, e, all)
        all.any? { |w| w != wall && w.axis == wall.axis && w.lo < wall.hi && w.hi > wall.lo && w.s < e - TOUCH && w.e > s + TOUCH }
      end

      # The break is no opening: a thinner wall runs on there.
      def thinner_wall?(wall, s, e, all)
        spans = all.select { |w| w != wall && w.axis == wall.axis && w.lo >= wall.lo - 1 && w.hi <= wall.hi + 1 && w.thick < wall.thick - 5 }
        spans.map { |w| [w.s.clamp(s, e), w.e.clamp(s, e)] }.then { |list| merge(list, 1.0) }.sum { |a, b| b - a } > (e - s) * 0.6
      end

      # A door hard against a crossing wall leaves no wall piece on that side.
      def reach_on(wall, cross, posts, flat, all)
        stop = (cross.select { |c| c.s - TOUCH <= wall.lo && c.e + TOUCH >= wall.hi || c.s.between?(wall.lo - TOUCH, wall.hi + TOUCH) || c.e.between?(wall.lo - TOUCH, wall.hi + TOUCH) }.map(&:lo) +
          posts.select { |p| p[0] <= wall.hi && p[1] >= wall.lo }.map { |p| p[2] }).select { |v| v > wall.e + MIN_OPENING }.min
        return unless stop && stop - wall.e <= MAX_OPENING && !built_there?(wall, wall.e, stop, all) && (hit = evidence(wall.e, stop, wall, flat))

        wall.openings << hit
        wall.e = stop
      end

      def reach_back(wall, cross, posts, flat, all)
        stop = (cross.select { |c| c.s - TOUCH <= wall.lo && c.e + TOUCH >= wall.hi || c.s.between?(wall.lo - TOUCH, wall.hi + TOUCH) || c.e.between?(wall.lo - TOUCH, wall.hi + TOUCH) }.map(&:hi) +
          posts.select { |p| p[0] <= wall.hi && p[1] >= wall.lo }.map { |p| p[3] }).select { |v| v < wall.s - MIN_OPENING }.max
        return unless stop && wall.s - stop <= MAX_OPENING && !built_there?(wall, stop, wall.s, all) && (hit = evidence(stop, wall.s, wall, flat))

        wall.openings.unshift(hit)
        wall.s = stop
      end

      # Windows drawn with the wall faces running through.
      def windows_in_solid_walls(walls, flat)
        glass = flat[:marks].reject { |g| g.role == :door }
        walls.each do |w|
          i, j = w.axis == :x ? [0, 1] : [1, 0]
          lines = glass.select { |g| (g.a[j] - g.b[j]).abs < 1 && g.a[j].between?(w.lo - 1, w.hi + 1) }
          spans = lines.map { |g| [[g.a[i], g.b[i]].min, [g.a[i], g.b[i]].max] }
          merge(spans, 60).each do |s, e|
            # An open door leaf resting on this wall is no window.
            next if flat[:arcs].any? { |a| a.c[j].between?(w.lo - 80, w.hi + 80) && [(a.c[i] - s).abs, (a.c[i] - e).abs].min <= 60 && (a.r - (e - s)).abs <= 60 }
            next if lines.none? { |g| g.role == :window } && lines.select { |g| [g.a[i], g.b[i]].max > s && [g.a[i], g.b[i]].min < e }.map { |g| g.a[j].round }.uniq.size < 2
            # Pockets or leaves of a sliding door, drawn right beside the opening.
            next if lines.none? { |g| g.role == :window } && w.openings.any? { |o| (o.e - s).abs <= TOUCH || (o.s - e).abs <= TOUCH }
            next if s < w.s - TOUCH || e > w.e + TOUCH || e - s < MIN_OPENING || w.openings.any? { |o| o.s < e - 1 && o.e > s + 1 }

            w.openings << Opening.new('window', s, e, nil, nil, nil, true)
          end
          w.openings.sort_by!(&:s)
        end
      end

      # ------------------------------------------------------------------- joints

      # Walls meet face to face: at a corner the longer wall runs through, a wall that ends on another
      # stops at its face, and of two crossing walls the shorter one is cut in two. Nothing overlaps.
      def join(walls, loose)
        flat, tall = walls.partition { |w| w.axis == :x }
        near = ->(v, w) { v.between?(w.lo - TOUCH, w.hi + TOUCH) }
        flat.each do |h|
          tall.each do |v|
            ends_h = near.(h.s, v) ? :s : near.(h.e, v) ? :e : nil
            ends_v = near.(v.s, h) ? :s : near.(v.e, h) ? :e : nil
            next unless ends_h && ends_v

            long, other, le, oe = h.length >= v.length ? [h, v, ends_h, ends_v] : [v, h, ends_v, ends_h]
            long[le] = le == :s ? other.lo : other.hi
            other[oe] = oe == :s ? long.hi : long.lo
          end
        end
        [[flat, tall], [tall, flat]].each do |mine, theirs|
          mine.each do |w|
            theirs.each do |t|
              next unless t.s < w.lo + 1 && t.e > w.hi - 1

              w.s = t.hi if near.(w.s, t) && t.s <= w.lo + 1 && !corner?(w, t)
              w.e = t.lo if near.(w.e, t) && !corner?(w, t)
            end
          end
        end
        cut = []
        flat.each do |h|
          tall.each do |v|
            next unless h.s < v.lo - 1 && h.e > v.hi + 1 && v.s < h.lo - 1 && v.e > h.hi + 1

            cut << (h.length < v.length ? [h, v.lo, v.hi] : [v, h.lo, h.hi])
          end
        end
        cut.group_by(&:first).each do |w, cuts|
          rest = [w]
          spans = cuts.map { |c| c[1, 2] }
          # An opening cannot run through a crossing wall: leave that stretch open and ask.
          w.openings.select { |o| spans.any? { |a, b| o.s < a - 1 && o.e > a + 1 || o.s < b - 1 && o.e > b + 1 } }.each do |o|
            spans << [o.s, o.e]
            loose << [w.axis, w.lo, w.hi, o.s, o.e]
          end
          merge(spans, 1.0).each do |a, b|
            last = rest.last
            tail = Wall.new(w.axis, w.lo, w.hi, b, last.e, last.openings.select { |o| o.s >= b - 1 })
            last.openings = last.openings.select { |o| o.e <= a + 1 }
            last.e = a
            rest << tail
          end
          walls.concat(rest.drop(1))
        end
        walls.select { |w| w.length > 1 }
      end

      # True when w already runs through the corner with t.
      def corner?(w, t)
        ((w.s - t.lo).abs < 1 || (w.e - t.hi).abs < 1) && ((t.s - w.hi).abs < 1 || (t.e - w.lo).abs < 1)
      end

      # ------------------------------------------------------------------- result

      def layer_report(raw, wall_layers)
        raw[:segs].group_by(&:layer).map { |l, list| { 'name' => l, 'lines' => list.size, 'read_as' => wall_layers[l] ? 'wall' : (list[0].role || 'not used').to_s } }.sort_by { |l| -l['lines'] }.first(60)
      end

      def result(doc, flat, walls, columns, loose, notes, scale, turn, raw, wall_layers, request)
        box = walls.map(&:rect).reduce { |a, b| Drawing.merge_bbox(a, b) }
        columns = columns.select { |c| c[0] < box[2] + PLAN_GAP && c[2] > box[0] - PLAN_GAP && c[1] < box[3] + PLAN_GAP && c[3] > box[1] - PLAN_GAP }
        box = columns.select { |c| touch?(c, box) }.reduce(box) { |a, b| Drawing.merge_bbox(a, b) }
        given = request['origin_mm'] && Drawing.validate_point(request['origin_mm'], 'origin_mm')
        ox, oy = given ? unturn(given, -turn) : box
        storey = request['storey'] || 1
        raise ArgumentError, 'storey must be 1 to 60.' unless storey.is_a?(Integer) && storey.between?(1, 60)

        place = ->(r) { { 'x_from' => (r[0] - ox).round, 'x_to' => (r[2] - ox).round, 'y_from' => (r[1] - oy).round, 'y_to' => (r[3] - oy).round } }
        walls.sort_by! { |w| [-w.length.round, w.lo] }
        prefix = storey == 1 ? '' : "F#{storey}_"
        parts = []
        doors = windows = 0
        walls.each_with_index do |w, n|
          w.id = "#{prefix}W#{n + 1}"
          parts << { 'id' => w.id, 'type' => 'wall', 'storey' => storey, 'from' => 'measured' }.merge(place.(w.rect))
        end
        details = []
        walls.each do |w|
          w.openings.each do |o|
            id = o.kind == 'door' ? "#{prefix}D#{doors += 1}" : "#{prefix}S#{windows += 1}"
            # create_walls refuses an opening that reaches the end of its wall. The panel sees to that itself.
            s, e = request['all'] ? [o.s, o.e] : [[o.s, w.s + 2].max, [o.e, w.e - 2].min]
            rect = w.axis == :x ? [s, w.lo, e, w.hi] : [w.lo, s, w.hi, e]
            parts << { 'id' => id, 'type' => o.kind, 'storey' => storey, 'in' => w.id, 'from' => 'measured' }.merge(place.(rect))
            detail = { 'id' => id, 'width_mm' => (o.e - o.s).round }
            detail['hinge'] = { 'start' => w.axis == :x ? 'left' : 'front', 'end' => w.axis == :x ? 'right' : 'back', 'both' => 'both sides' }[o.hinge] if o.hinge
            detail['opens_to'] = w.axis == :x ? (o.swing == 'plus' ? 'back' : 'front') : (o.swing == 'plus' ? 'right' : 'left') if o.swing
            detail['leaves'] = o.leaves if o.leaves
            detail['guess'] = true unless o.sure
            details << detail
          end
        end
        columns.each_with_index { |b, n| parts << { 'id' => "#{prefix}C#{n + 1}", 'type' => 'column', 'storey' => storey, 'from' => 'measured' }.merge(place.(b)) }

        above = dashed_walls(flat, wall_layers, walls).map(&place)
        if above.any?
          where = above.first(100).map { |p| "x #{p['x_from']}..#{p['x_to']} y #{p['y_from']}..#{p['y_to']}" }.join('; ')
          notes << "#{above.size} pieces of wall are drawn dashed and were not read: #{where}. Ask the user whether they stand on this floor or only above it, and add those that do."
        end
        reach = [box[0] - 1500, box[1] - 1500, box[2] + 1500, box[3] + 1500] # bays stand out from the facade
        lone = lone_windows(flat, wall_layers, walls).select { |r| touch?(r, reach) }.map(&place)
        if lone.any?
          where = lone.first(100).map { |p| "x #{p['x_from']}..#{p['x_to']} y #{p['y_from']}..#{p['y_to']}" }.join('; ')
          notes << "#{lone.size} window frames stand in no wall and were not read: #{where}. Show them to the user and ask which wall holds each; then add that wall and the window."
        end
        curved = raw[:curved].values.sum
        notes << "#{curved} curved wall lines were found. Curved walls are not read yet: ask the user or draw them by hand." if curved.positive?
        slanted = slanted_length(flat[:segs].select { |s| wall_layers[s.layer] })
        notes << "About #{(slanted / 1000).round(1)} m of wall lines run at another angle and were not read as walls." if slanted > 500
        notes << "Lines on hidden or frozen layers were skipped: #{raw[:hidden].keys.first(12).join(', ')}." if raw[:hidden].any?
        loose.each do |axis, lo, hi, s, e|
          next if walls.any? { |w| w.axis == axis && w.lo < hi && w.hi > lo && w.s <= s + TOUCH && w.e >= e - TOUCH }

          r = axis == :x ? [s, lo, e, hi] : [lo, s, hi, e]
          p = place.(r)
          ask = beam_over?(axis, lo, hi, s, e, flat) ? 'Only dashed lines cross it, so it was left open as a passage under a beam. Confirm with the user.' : 'Ask: open passage, door or window?'
          notes << "Break of #{(e - s).round} mm in a wall at x #{p['x_from']}..#{p['x_to']}, y #{p['y_from']}..#{p['y_to']} with no door or window drawn. #{ask}"
        end
        alone = walls.select { |w| walls.none? { |o| o != w && touch?(o.rect, w.rect) } && columns.none? { |c| touch?(c, w.rect) } }
        notes << "Walls that touch nothing, possibly furniture or a fence: #{alone.map(&:id).first(20).join(', ')}." if alone.any?
        guessed = details.select { |d| d['guess'] }.map { |d| d['id'] }
        notes << "Openings read from unclear lines: #{guessed.first(30).join(', ')}." if guessed.any?
        listed = request['all'] ? parts : parts.first(MAX_PARTS)
        notes << "Only the first #{MAX_PARTS} of #{parts.size} parts are listed. To draw the whole floor without copying it, put the file under the 2D plan with underlays of edit_plan2d and give read there; else give a smaller region." if listed.size < parts.size
        origin = unturn([ox, oy], turn).map { |v| v.round(1) }
        if given && (ox < box[0] - FAR || ox > box[2] + FAR || oy < box[1] - FAR || oy > box[3] + FAR)
          notes << "origin_mm #{origin} is far from this plan, whose own corner is #{unturn(box[0, 2], turn).map { |v| v.round(1) }}. Every plan of a sheet has its own origin_mm: give the point of this plan that lies above the origin of storey 1."
        elsif storey > 1 && !given
          notes << "x and y start at the front-left corner of the walls of this storey, #{origin} in the drawing. If storey 1 starts at another corner of the house (a storey that is set back or smaller), call again with origin_mm: the point of this plan that lies above the origin of storey 1. Find it from a wall, stair or grid axis that both plans share. Otherwise the storeys do not line up."
        end
        notes << 'Heights, sills and head heights are not in a floor plan. Take them from a section, an elevation or the user.'

        {
          'status' => 'draft', 'file' => doc[:file], 'mm_per_unit' => scale, 'origin_mm' => origin,
          'turned_deg' => turn.round(3), 'front_mm' => (box[2] - box[0]).round, 'depth_mm' => (box[3] - box[1]).round,
          'wall_mm' => walls.group_by { |w| thickness(w.thick) }.sort_by { |_, l| -l.sum(&:length) }.first(6).map(&:first),
          'counts' => %w[wall door window column].to_h { |t| [t, parts.count { |p| p['type'] == t }] },
          'plan_project' => { 'sources' => ['dxf'], 'front_mm' => (box[2] - box[0]).round, 'front_from' => 'measured', 'depth_mm' => (box[3] - box[1]).round, 'depth_from' => 'measured',
                              'dimension_rows' => chains = dimension_rows(flat, box), 'no_dimension_rows' => chains.empty?, 'counts' => %w[door window column].map { |t| { 'storey' => storey, 'type' => t, 'count' => parts.count { |p| p['type'] == t } } } },
          'parts' => listed, 'openings' => details, 'rooms' => rooms(flat, box, ox, oy),
          'layers' => layer_report(raw, wall_layers), 'check' => notes,
          'next_step' => 'Show the user the counts, sizes and every line of check, and correct the draft with the answers. x runs from the left, y from the bottom of the drawing, both from origin_mm. If remote tool plan_project is available call it with the fields of plan_project plus parts, wall_mm and the levels the user gives; build only after the user agrees, then pass all walls, doors, windows and columns to create_walls in one call.'
        }
      end

      # Chains of dimensions that run from one outer face to the other, as plan_project takes them. A number written by hand
      # over the measured one is kept: the plan may be wrong there, and plan_project tells the user.
      def dimension_rows(flat, box)
        [0, 1].flat_map do |k|
          lines = flat[:dims].filter_map do |a, b, line, text|
            s, e = [a[k], b[k]].minmax
            # The dimension line runs along this direction when it passes the second point sideways.
            next if e - s < 1 || (line[k] - b[k]).abs > 1 || (line[1 - k] - b[1 - k]).abs < 1

            own = text.to_s.delete(' ')[/\A\d+(?:[.,]\d+)?\z/]
            [line[1 - k], s, e, own ? own.tr(',', '.').to_f : e - s]
          end
          rows = lines.sort_by(&:first).slice_when { |p, q| q[0] - p[0] > 20 }.filter_map do |row|
            chain = row.uniq { |r| r[1, 2].map(&:round) }.sort_by { |r| r[1] }
            next if (chain[0][1] - box[k]).abs > 10 || (chain[-1][2] - box[k + 2]).abs > 10 || chain.size > 40
            next if chain.each_cons(2).any? { |p, q| (q[1] - p[2]).abs > 2 } || chain.any? { |r| r[3] <= 0 }

            at = (row[0][0] - box[1 - k]).round
            { 'along' => k.zero? ? 'front' : 'depth', 'place' => "#{k.zero? ? 'y' : 'x'} #{at} from the corner of the plan", 'parts_mm' => chain.map { |r| r[3].round }, 'read_twice' => true }
          end
          rows.uniq { |r| r['parts_mm'] }.first(8)
        end
      end

      def beam_over?(axis, lo, hi, s, e, flat)
        i, j = axis == :x ? [0, 1] : [1, 0]
        lines = flat[:segs].select { |g| g.dashed && (g.a[j] - g.b[j]).abs < 1 && g.a[j].between?(lo - TOUCH, hi + TOUCH) }
        merge(lines.map { |g| [g.a[i], g.b[i]].minmax.map { |v| v.clamp(s, e) } }, 60).sum { |a, b| b - a } >= (e - s) * 0.6
      end

      def touch?(a, b)
        a[0] - TOUCH <= b[2] && b[0] - TOUCH <= a[2] && a[1] - TOUCH <= b[3] && b[1] - TOUCH <= a[3]
      end

      def slanted_length(segs)
        segs.sum do |s|
          dx, dy = (s.b[0] - s.a[0]).abs, (s.b[1] - s.a[1]).abs
          [dx, dy].min > [[dx, dy].max * 0.003, 0.5].max && Math.hypot(dx, dy) > 300 ? Math.hypot(dx, dy) : 0.0
        end
      end

      def rooms(flat, box, ox, oy)
        texts = flat[:texts].select { |_, p, _, _| p[0].between?(box[0], box[2]) && p[1].between?(box[1], box[3]) }
        areas = texts.filter_map { |t, p, h, _| (m = t.match(/(\d+(?:[.,]\d+)?)\s*(?:m2|m²|M2)/)) && [m[1].tr(',', '.').to_f, p, h] }
        texts.filter_map do |t, p, h, layer|
          name = t.gsub(/(?:S|DT)?\s*[:=]?\s*\d+(?:[.,]\d+)?\s*(?:m2|m²|M2)/, '').strip
          next unless name =~ /\p{L}{2}/ && role_of(layer) != :window

          room = { 'name' => name[0, 60], 'at_mm' => [(p[0] - ox).round, (p[1] - oy).round] }
          own = t[/(\d+(?:[.,]\d+)?)\s*(?:m2|m²|M2)/, 1]
          near = areas.min_by { |_, q, _| Math.hypot(q[0] - p[0], q[1] - p[1]) }
          area = own ? own.tr(',', '.').to_f : (near && Math.hypot(near[1][0] - p[0], near[1][1] - p[1]) < h * 5 ? near[0] : nil)
          room['area_m2'] = area if area
          room
        end.first(80)
      end
    end
  end
end
