# frozen_string_literal: true

module AISketchBridge
  # A drawing file often holds the plans of all floors side by side. This tells which plan is which floor by its title,
  # and moves the plans over one another by the columns and walls they share. Pure Ruby on what PlanReader finds:
  # tests/test_sheet_plans.rb. Everything here is a suggestion the user or the AI client can change.
  module SheetPlans
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[NOT_FLOORS EXTRA FALSE_FRIENDS NUMBER TITLE_REACH BIN NEAR ENOUGH CLEAR SCATTER SLAB HIGH MANY AXIS Plan].each { |c| remove_const(c) if const_defined?(c, false) }
    # Words of titles, without accents. A drawing of these is no floor plan.
    NOT_FLOORS = /MAT (DUNG|CAT|BEN)|CHI TIET|TRICH DOAN|PHOI CANH|SO DO|ELEVATION|SECTION|DETAIL/
    # A plan of a floor, but not the one that shows its walls and doors best.
    EXTRA = /DIEN|NUOC|CHIEU SANG|DIEU HOA|KET CAU|DINH VI|MONG|\bCOT\b|\bDAM\b|\bTRAN\b|LAT (SAN|GACH)|NOI THAT|CEILING|ELECTRIC|PLUMBING|LIGHTING|FURNITURE|STRUCT|FOUNDATION/
    # Words that turn into one of the above when their accents go: MẠI and MÁI, DIỆN and ĐIỆN, CỐT (a level) and CỘT.
    FALSE_FRIENDS = /(?<!\p{L})(MẠI|DIỆN|CỐTE?|MÔNG|MỎNG|HÀM|TRÀN|ĐẠM|ĐẬM)(?!\p{L})/
    NUMBER = { 'MOT' => 1, 'HAI' => 2, 'BA' => 3, 'BON' => 4, 'TU' => 4, 'NAM' => 5, 'SAU' => 6, 'BAY' => 7, 'TAM' => 8, 'CHIN' => 9,
               'FIRST' => 1, 'SECOND' => 2, 'THIRD' => 3, 'FOURTH' => 4 }.freeze
    TITLE_REACH = 6000.0 # mm around a plan; the name of a floor may stand further off, by the size of the plan
    BIN = 20.0           # mm, moves this close are the same move
    NEAR = 30.0          # mm, walls and columns this close lie over one another
    ENOUGH = 0.4         # share of the smaller plan that has to fit
    SCATTER = 100_000.0  # mm, the pieces of a floor that holds little more than columns lie this near its title
    SLAB = 120.0         # mm between the walls of two storeys
    HIGH = 3480.0        # mm, walls of a storey nobody gave a height
    MANY = 4             # floors in a row on one plan that are drawn once
    CLEAR = 0.9          # a second place that fits nearly as well makes the first a guess

    # box, walls and columns in mm of the sheet, title as written, floors: ranks from the title (0 = ground floor).
    AXIS = /\A(?:([A-Z])'?|(\d{1,2})'?|([XY])\d{1,2})\z/ # the name in the bubble of a grid axis
    # axes: { letters or numbers => [0 for x or 1 for y, { name => [where its bubbles stand] }] }
    Plan = Struct.new(:box, :walls, :columns, :title, :floors, :extra, :region, :axes)

    class << self
      # { plans: [Plan], ratio: millimetres of the sheet for one of the file }, the plans in reading order.
      def find(doc)
        raw = PlanReader.collect(doc, nil, {})
        PlanReader.thin_out(raw, doc[:scale])
        notes = []
        layers = PlanReader.choose_wall_layers(raw, doc[:scale], notes)
        scale = PlanReader.choose_scale(raw, layers, doc, notes)
        turn = PlanReader.main_angle(raw[:segs].select { |s| layers[s.layer] })
        flat = PlanReader.square(raw, scale, turn)
        walls = PlanReader.find_walls(PlanReader.wall_lines(flat, layers))
        { plans: walls.empty? ? [] : of_sheet(walls, flat, doc[:scale] / scale, turn), ratio: scale / doc[:scale], turn: turn,
          walls: walls.map(&:rect), columns: PlanReader.find_columns(flat) }
      end

      # The plans among walls that PlanReader has found already.
      def of_sheet(walls, flat, file_mm, turn)
        columns = PlanReader.find_columns(flat)
        boxes = PlanReader.plan_groups(walls)
        titles = titles_of(boxes, flat[:texts])
        open_floors(PlanReader.islands(walls), boxes, titles, flat[:texts])
        grids = axes_of(boxes, flat[:texts])
        list = boxes.each_with_index.map do |box, i|
          title = titles[i]
          words = plain(title)
          Plan.new(box, walls.map(&:rect).select { |r| inside?(r, box) }, columns.select { |r| inside?(r, box) }, title,
                   words.match?(NOT_FLOORS) ? [] : floors(words), words.match?(NOT_FLOORS) || words.match?(EXTRA),
                   PlanReader.plan_entry(box, flat, file_mm, turn)['region_mm'], grids[i])
        end
        reading_order(list)
      end

      # What an AI client is told about the plans of a sheet: one entry per plan, with the storeys its title names and
      # the origin_mm that lays it over the others.
      def entries(plans, file_mm, turn)
        floors, named = storeys(plans)
        spots = place(floors.flat_map { |p, list| list.map { |s| [s, p] } })
        list = plans.map do |p|
          size = [p.box[2] - p.box[0], p.box[3] - p.box[1]].map(&:round)
          out = { 'title' => p.title, 'size_mm' => size, 'region_mm' => p.region, 'columns' => p.columns.size }
          next out unless spots[p]

          move, sure = spots[p]
          out.merge('storeys' => floors[p], 'origin_mm' => PlanReader.unturn(move.map(&:-@), turn).map { |v| v.round(1) }, 'lines_up' => sure ? 'yes' : 'guess').merge((file_mm - 1).abs > 1e-6 ? { 'scaled_by' => (1 / file_mm).round(6) } : {})
        end
        [list, named]
      end

      # Which storey each plan goes to: { plan => [storeys] }, and whether the titles said so.
      # A plan with a title of two floors ("tầng 2-4") serves them all.
      def storeys(plans)
        named = plans.reject(&:extra).select { |p| p.floors.any? }
        named = plans.select { |p| p.floors.any? } if named.empty?
        if named.empty?
          plain = plans.reject(&:extra)
          return [plain.each_with_index.to_h { |p, i| [p, [i + 1]] }.compare_by_identity, plain.size < 2]
        end

        # "Tầng 1" is the ground floor, unless the file has a ground floor of its own.
        ground = named.any? { |p| p.floors.include?(0) }
        ranks = named.to_h { |p| [p, p.floors.map { |f| !ground && f == 1 ? 0 : f }] }.compare_by_identity
        order = numbers(ranks.values.flatten.uniq.sort, ground)
        taken = {}
        out = {}.compare_by_identity
        named.each do |p|
          free = ranks[p].map { |f| order[f] }.reject { |s| taken[s] || s > 60 }
          free.each { |s| taken[s] = true }
          out[p] = free if free.any?
        end
        [out, true]
      end

      # The storey number of each rank, from the lowest basement up. Floors the file does not show keep their number free,
      # so a title "tầng 4-18" on its own stays 4 to 18. Roofs come after the last floor.
      def numbers(ranks, ground)
        below = -[ranks.first.floor, 0].min
        half = ranks.include?(0.5) ? 1 : 0
        out = ranks.select { |f| f < 90 }.to_h do |f|
          up = ground || f <= 0.5 ? f : f - 1
          [f, below + (f == 0.5 ? 2 : up + 1 + (up.positive? ? half : 0))]
        end
        ranks.select { |f| f >= 90 }.each { |f| out[f] = (out.values.max || 0) + 1 }
        out
      end

      # What each plan is called in the list of the panel: { plan => "Tầng 5-33" }. floors: as storeys gives them.
      def labels(plans, floors)
        told = []
        guess = floors.keys.none? { |p| p.floors.any? }
        floors.to_h do |p, numbers|
          own = guess ? numbers : p.floors - told
          told += own
          [p, label(own)]
        end.compare_by_identity
      end

      def label(floors)
        up, other = floors.sort.partition { |f| f.is_a?(Integer) && f.between?(1, 89) }
        runs = up.slice_when { |a, b| b != a + 1 }.map { |r| r.size > 1 ? "#{r[0]}-#{r[-1]}" : r[0].to_s }
        (other.map { |f| floor_name(f) } + (runs.any? ? ["Tầng #{runs.join(', ')}"] : [])).join(', ')
      end

      def floor_name(floor)
        { 0 => 'Trệt', 0.5 => 'Lửng', 90 => 'Sân thượng', 99 => 'Mái' }[floor] || (floor.negative? ? "Hầm B#{-floor}" : "Tầng #{floor}")
      end

      # What the user wrote as floors, ranks as in floors: "Hầm B2", "B1", "Tầng 4", "4", "5-33", "2, 4". [] for a plan that is not
      # used, nil for what is no floor.
      def read_floors(text)
        words = plain(text).strip
        return [] if words.empty? || words.match?(/\ABO( QUA)?\z|\A-\z/)

        words.split(/[,;]/).map(&:strip).reject(&:empty?).reduce([[], nil]) do |(out, name), part|
          name = 'HAM' if part.match?(/\bHAM\b|BASEMENT|\AB\s*\d/)
          name = 'TANG' if part.match?(/\b(TANG|LAU)\b|\A[TL]\s*\d/)
          low, high = part.match(/\A(?:(?:TANG|LAU|HAM|BASEMENT|LEVEL|FLOOR)\s*)?(?:[BTFL]\s*)?(\d{1,2})(?:\s*(?:-|DEN|TO)\s*(?:TANG|LAU|HAM)?\s*[BTFL]?\s*(\d{1,2}))?\z/)&.captures
          if low
            numbers = [low, high || low].map(&:to_i).minmax
            return nil unless numbers[0] >= 1 && numbers[1] <= 60

            found = (numbers[0]..numbers[1]).map { |n| name == 'HAM' ? -n : n }
          else
            # A word that stands for one floor. "Tầng ABC" and "Phòng 2" are none.
            found = part.match?(/\d/) ? [] : floors(part)
          end
          return nil if found.empty?

          [out | found, name]
        end.first
      end

      # The storeys the panel needs for these floors, from the lowest up, and which number each floor has there:
      # [storeys, { floor => storey }]. fresh: nothing is drawn, so numbers start again at the lowest. Else what is there
      # keeps its number and level, and only what is missing comes in.
      def stack(floors, storeys, fresh)
        known = {}
        storeys.each { |s| f = read_floors(s['name']) and (f.size == 1 || s['floors']) and f.each { |n| known[n] ||= s } }
        fresh &&= known.size == storeys.size && storeys.none? { |s| s['floors'] }
        known = {} if fresh && floors.include?(0) && !known.key?(0)
        all = floors | known.keys
        ground = all.include?(0)
        rank = ->(f) { f == 0.5 && !ground ? 1.5 : f }
        whole = all.select { |f| f.is_a?(Integer) && f < 90 }
        whole << (ground ? 0 : 1) if whole.any? { |f| f > (ground ? 0 : 1) } || whole.any?(&:negative?)
        all |= (whole.min..whole.max).to_a - (ground ? [] : [0]) if fresh && whole.any?
        order = all.sort_by(&rank)
        return renumbered(order, known) if fresh

        list = storeys.map(&:dup)
        order.each { |f| known[f] ||= between(list, order.select { |q| known[q] }, known, f, rank) }
        [list.sort_by { |s| s['base_mm'] }, floors.to_h { |f| [f, known[f]['storey']] }]
      end

      # Floors 5 to 33 on one plan are one storey of the panel, drawn once and copied in SketchUp: 29 tabs with the same
      # walls would only be slow. in_use: storeys that hold something already. Changes storeys and at.
      def join_typical(storeys, at, run, in_use)
        ids = run.map { |f| at[f] }
        return if run.size < MANY || run != (run[0]..run[-1]).to_a || run[0] < 1 || ids.uniq.size < run.size || (ids & in_use).any?

        first, last = ids.values_at(0, -1).map { |n| storeys.find { |s| s['storey'] == n } }
        first.update('name' => label(run), 'floors' => run.size, 'pitch_mm' => ((last['base_mm'] - first['base_mm']) / (run.size - 1).to_f).round(1))
        storeys.reject! { |s| ids.drop(1).include?(s['storey']) }
        run.each { |f| at[f] = ids[0] }
      end

      # Where the walls of the highest floor of a storey end.
      def top_of(storey)
        storey['top_mm'] + (storey['floors'].to_i > 1 ? (storey['floors'] - 1) * storey['pitch_mm'] : 0)
      end

      # A part of the sheet the user marked by hand, as a plan.
      def marked(found, clip)
        box = clip.map { |v| v * found[:ratio] }
        Plan.new(box, *%i[walls columns].map { |k| found[k].select { |r| inside?(r, box) } }, nil, [], false, { 'min_mm' => clip[0, 2], 'max_mm' => clip[2, 2] })
      end

      # How far plan has to move to lie over base, and how sure that is: [[dx, dy], sure].
      def shift(base, plan)
        corner = [base.box[0] - plan.box[0], base.box[1] - plan.box[1]]
        # Axes that carry the same names on both plans settle it. Walls of a small floor can fit in a wrong place as well.
        grid = grid_move(base, plan)
        return [grid.map { |v| v.round(1) }, true] if grid.all?

        corner = corner.zip(grid).map { |c, g| g || c }
        moves = (column_moves(base, plan) + wall_moves(base, plan)).map { |m| m.zip(grid).map { |v, g| g || v } }
        rated = (moves << corner).uniq { |m| m.map { |v| (v / BIN).round } }.map { |m| [m, fit(base, plan, m)] }
        # Of two places that fit alike the one with outer faces together wins: a floor that is set back at the front
        # still shares its back.
        off = ->(m) { [0, 1].sum { |k| [k, k + 2].map { |i| (base.box[i] - plan.box[i] - m[k]).abs }.min } }
        best = rated.max_by { |m, f| [f.round(1), -off.(m).round(-1), f] }
        other = rated.reject { |m, _| (m[0] - best[0][0]).abs < 200 && (m[1] - best[0][1]).abs < 200 }.map(&:last).max || 0
        return [corner, false] if best[1] < ENOUGH / 2

        [best[0].map { |v| v.round(1) }, best[1] >= ENOUGH && other < best[1] * CLEAR]
      end

      # Where every plan lies on the panel: { plan => [[x, y], sure] }; x and y are where the zero of the file comes to lie.
      # chosen: [[storey, plan], ...]. below: what stands on the panel already as { storey => Plan }.
      def place(chosen, below = {})
        done = below.dup
        chosen.sort_by(&:first).each_with_object({}.compare_by_identity) do |(storey, plan), out|
          next if out[plan]

          near = done.keys.min_by { |s| [(s - storey).abs, s] }
          move, sure = near ? shift(done[near], plan) : [[-plan.box[0], -plan.box[1]], true]
          out[plan] = [move, sure]
          done[storey] = moved(plan, move)
        end
      end

      # Parts of the panel as a plan to lay others over; nil when there are no walls or columns.
      def of_parts(parts)
        rect = ->(p) { p.values_at('x_from', 'y_from', 'x_to', 'y_to').map(&:to_f) }
        walls, columns = %w[wall column].map { |t| parts.select { |p| p['type'] == t }.map(&rect) }
        box = (walls + columns).reduce { |a, b| Drawing.merge_bbox(a, b) }
        box && Plan.new(box, walls, columns)
      end

      # A title without accents, levels (+3.600) and words that only look like others without them.
      def plain(title)
        text = PlanReader.plain(title.to_s.unicode_normalize(:nfc).upcase.gsub(FALSE_FRIENDS, ' '))
        text.gsub(/THUONG MAI|DIEN TICH|\bDIEN HINH\b|\bTYPICAL\b/, ' ').gsub(/(?:\bCOTE?\b\s*)?[+\-±]?\s*\d+[.,]\d{3}\b|\bCOTE?\s*[+\-±]\s*\d+/, ' ')
      end

      # Ranks named in a title without accents: 0 ground floor, 1 the one above, -1 and down basements, 90 and up the roof.
      def floors(words)
        words = words.gsub(/\b[BTFL](?=\d{1,2}\b)/, '') # HAM B2, TANG T5-T19
        return [0.5] if words.match?(/\bLUNG\b|MEZZANINE/)
        return [90] if words.match?(/SAN THUONG|\bTUM\b|TERRACE/)
        return [99] if words.match?(/\bMAI\b|ROOF/)

        n = "(\\d{1,2}|#{NUMBER.keys.join('|')})"
        if words.match?(/\bHAM\b|BASEMENT/)
          list = listed(words, 'HAM|BASEMENT', n)
          return list.empty? ? [-1] : list.map(&:-@)
        end

        found = words.match?(/\bTRET\b|GROUND/) ? [0] : []
        list = listed(words, 'TANG|LAU|LEVEL|FLOOR', n)
        if list.any?
          found += list
        elsif (m = words.match(/\b(\d{1,2})(?:ST|ND|RD|TH)\s+FLOOR|\b(FIRST|SECOND|THIRD|FOURTH) FLOOR/))
          found << value(m[1] || m[2])
        end
        found.uniq.first(40)
      end

      private

      # Storeys 1, 2, 3 from the lowest. The first floor above ground keeps its level, basements go down from it.
      def renumbered(order, known)
        raise ArgumentError, 'Bảng 2D giữ tối đa 60 tầng, kể cả hầm.' if order.size > 60

        zero = order.index { |f| f >= 0 } || order.size
        high = ->(f) { known[f] ? known[f]['top_mm'] - known[f]['base_mm'] : HIGH }
        list = Array.new(order.size)
        top = nil
        (zero...order.size).each do |i|
          base = known[order[i]]&.fetch('base_mm')
          base = top ? top + SLAB : 0.0 if base.nil? || (top && base < top)
          list[i] = [base, top = base + high.(order[i])]
        end
        over = list[zero]&.first || 0.0
        (zero - 1).downto(0) { |i| t = over - SLAB; list[i] = [over = t - high.(order[i]), t] }
        out = order.each_with_index.map { |f, i| { 'storey' => i + 1, 'name' => known[f] ? known[f]['name'] : floor_name(f), 'base_mm' => list[i][0], 'top_mm' => list[i][1] } }
        [out, order.each_with_index.to_h { |f, i| [f, i + 1] }]
      end

      # A storey for a floor the panel does not have, put into list next to its neighbours.
      def between(list, there, known, floor, rank)
        under = there.select { |f| rank.(f) < rank.(floor) }.max_by(&rank)
        over = there.select { |f| rank.(f) > rank.(floor) }.min_by(&rank)
        under = known[under] if under
        over = known[over] if over
        under ||= list.max_by { |s| s['base_mm'] } unless over
        base = under ? top_of(under) + SLAB : over['base_mm'] - SLAB - HIGH
        top = over ? [over['base_mm'] - SLAB, base + HIGH].min : base + HIGH
        raise ArgumentError, "Giữa #{under['name']} và #{over['name']} không còn chỗ cho #{floor_name(floor)}. Sửa cao độ hai tầng này trước." if top - base < 300

        used = list.map { |s| s['storey'] }
        number = ((used.max + 1)..60).first || (1..60).find { |n| !used.include?(n) }
        raise ArgumentError, 'Bảng 2D giữ tối đa 60 tầng, kể cả hầm.' unless number

        list << (made = { 'storey' => number, 'name' => floor_name(floor), 'base_mm' => base, 'top_mm' => top })
        made
      end

      # A car park or a shop floor has cores and columns far apart and no wall that ties them together. Its pieces are
      # brought together under the title that no plan has taken: each goes to the nearest title below it (or above it,
      # on a sheet that writes them there). Changes boxes and titles.
      def open_floors(islands, boxes, titles, texts)
        told = []
        names = texts.sort_by { |_, _, h, _| -h }.filter_map do |t, p, _, _|
          words = plain(t)
          next if !words.match?(/MAT BANG|\bMB\b|FLOOR PLAN/) || words.match?(NOT_FLOORS)

          # The title block of a sheet repeats the names of its plans in smaller letters.
          more = floors(words) - told
          told.concat(more)
          [t[0, 80], p] if more.any?
        end
        free = names.reject { |t, _| titles.include?(t) }
        return if free.empty?

        named = boxes.zip(titles).select(&:last).map(&:first)
        under = named.empty? || named.count { |b| names.any? { |t, p| titles[boxes.index(b)] == t && p[1] < b[1] } } * 2 >= named.size
        loose = islands.reject { |b| named.any? { |n| inside?(b, n) } }
        found = loose.group_by do |b|
          mid = [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2]
          near = names.select { |_, p| (under ? b[1] - p[1] : p[1] - b[3]) >= 0 && (mid[0] - p[0]).abs <= SCATTER && (mid[1] - p[1]).abs <= SCATTER }
          near.min_by { |_, p| (mid[1] - p[1]).abs + (mid[0] - p[0]).abs * 0.2 }
        end
        found.each do |name, pieces|
          next unless name && free.include?(name) && pieces.size > 1

          box = pieces.reduce { |a, b| Drawing.merge_bbox(a, b) }
          next if named.any? { |n| Drawing.intersects?(n, box) } || !name[1][0].between?(box[0], box[2])

          boxes.each_index.select { |i| inside?(boxes[i], box) }.reverse_each { |i| [boxes, titles].each { |list| list.delete_at(i) } }
          # Columns stand outside the outermost core as well.
          room = [box[2] - box[0], box[3] - box[1]].max * 0.1
          boxes << [box[0] - room, [box[1] - room, name[1][1]].max, box[2] + room, box[3] + room]
          titles << name[0]
        end
      end

      # The numbers after a word for a floor: "2", "2-4", "2, 3 VA 5".
      def listed(words, names, n)
        join = '(-|,|&|\\+|DEN|VA|TO|AND)'
        m = words.match(/\b(?:#{names})\s*#{n}\b((?:\s*#{join}\s*(?:#{names})?\s*#{n}\b)*)/)
        return [] unless m

        list = [value(m[1])]
        m[2].to_s.scan(/#{join}\s*(?:#{names})?\s*#{n}\b/) { |by, v| by.match?(/-|DEN|TO/) ? list.concat((list[-1] + 1..value(v)).to_a) : list << value(v) }
        list
      end

      def value(text)
        NUMBER[text] || text.to_i
      end

      # The title of each plan. Titles stand under a plan more often than over it, and are written larger than anything
      # in it. A floor that is set back stands far from a title written in one line with the others, so the name of a
      # drawing goes to the plan it is nearest to; other words count only close by.
      def titles_of(boxes, texts)
        found = boxes.map { [] }
        texts.each do |t, p, h, _|
          next if !t.match?(/\p{L}{3}/) || boxes.any? { |b| p[0].between?(b[0], b[2]) && p[1].between?(b[1], b[3]) }

          words = plain(t)
          plan = words.match?(/MAT BANG|\bMB\b|FLOOR PLAN/)
          named = plan || words.match?(NOT_FLOORS) || floors(words).any?
          near = boxes.each_with_index.filter_map do |b, i|
            under = p[1] < b[1]
            away = [b[1] - p[1], p[1] - b[3], 0].max
            aside = [b[0] - p[0], p[0] - b[2], 0].max
            size = [b[2] - b[0], b[3] - b[1]].max
            # A name may start beside its plan, but then under or over it: names next to a section are its levels.
            # The symbol with the name of a floor plan often stands by the corner of the sheet, a whole plan to the left.
            reach, wide = named ? [[TITLE_REACH, size * 1.5].max, away.positive? ? [1000, size * (plan ? 1.5 : 0.5)].max : 1000] : [TITLE_REACH, 1000]
            [away * (under ? 1 : 3) + aside, i, under, away + aside] if aside <= wide && away <= reach
          end
          _, i, under, away = near.min_by(&:first)
          found[i] << [[plan ? 2 : named ? 1 : 0, under ? 1 : 0, h, -away], t] if i
        end
        found.map { |list| list.max_by(&:first)&.last&.slice(0, 80) }
      end

      def inside?(r, box)
        r[0] >= box[0] - 1 && r[1] >= box[1] - 1 && r[2] <= box[2] + 1 && r[3] <= box[3] + 1
      end

      # Rows from the top of the sheet, each from left to right.
      def reading_order(plans)
        rows = []
        plans.sort_by { |p| -p.box[3] }.each do |p|
          row = rows.find { |r| [r[0].box[3], p.box[3]].min - [r[0].box[1], p.box[1]].max > [r[0].box[3] - r[0].box[1], p.box[3] - p.box[1]].min * 0.5 }
          row ? row << p : rows << [p]
        end
        rows.flat_map { |r| r.sort_by { |p| p.box[0] } }
      end

      def moved(plan, move)
        put = ->(r) { [r[0] + move[0], r[1] + move[1], r[2] + move[0], r[3] + move[1]] }
        axes = plan.axes&.transform_values { |k, names| [k, names.transform_values { |list| list.map { |v| v + move[k] } }] }
        Plan.new(put.(plan.box), plan.walls.map(&put), plan.columns.map(&put), nil, nil, nil, nil, axes)
      end

      # The names of the grid axes around each plan, and which way each family of names counts.
      def axes_of(boxes, texts)
        # A floor that is set back stands far from the bubbles, which keep their place under the whole house.
        reach = [TITLE_REACH, *boxes.map { |b| [b[2] - b[0], b[3] - b[1]].max * 1.5 }].max
        found = boxes.map { Hash.new { |h, family| h[family] = Hash.new { |g, name| g[name] = [] } } }
        texts.each do |t, p, _, _|
          next unless (m = t.to_s.strip.match(AXIS))

          away, i = boxes.each_with_index.map { |b, n| [Math.hypot([b[0] - p[0], p[0] - b[2], 0].max, [b[1] - p[1], p[1] - b[3], 0].max), n] }.min
          found[i][m[1] ? :letters : m[2] ? :numbers : m[3]][t.strip] << p if away.positive? && away <= reach
        end
        found.map do |families|
          families.to_h do |family, names|
            # Names that count along x stand at other x each, and all at the same y or two.
            apart = [0, 1].map { |k| names.values.combination(2).count { |a, b| a.none? { |p| b.any? { |q| (p[k] - q[k]).abs < NEAR } } } }
            k = apart[0] > apart[1] ? 0 : 1
            [family, apart[0] == apart[1] ? nil : [k, names.transform_values { |list| list.map { |p| p[k] } }]]
          end.compact
        end
      end

      # [dx, dy] that brings axes of the same name together; nil in a direction that fewer than two names agree on.
      def grid_move(base, plan)
        [0, 1].map do |k|
          votes = Hash.new { |h, at| h[at] = {} }
          (plan.axes || {}).each do |family, (way, names)|
            other = base.axes&.dig(family)
            next unless way == k && other && other[0] == k

            names.each { |name, list| (other[1][name] || []).product(list) { |a, b| votes[((a - b) / BIN).round][name] = a - b } }
          end
          best, second = votes.values.max_by(2, &:size)
          best.values.sort[best.size / 2] if best && best.size > 1 && (second.nil? || second.size < best.size)
        end
      end

      # The moves that bring the most columns together.
      def column_moves(base, plan)
        return [] if base.columns.empty? || plan.columns.empty?

        votes = Hash.new { |h, k| h[k] = [] }
        base.columns.first(150).each do |b|
          plan.columns.first(150).each { |c| move = [b[0] + b[2] - c[0] - c[2], b[1] + b[3] - c[1] - c[3]].map { |v| v / 2 } and votes[move.map { |v| (v / BIN).round }] << move }
        end
        votes.values.max_by(12, &:size).map { |list| list.transpose.map { |v| v.sort[v.size / 2] } }
      end

      # Walls say one direction each; the best few of both are tried together.
      def wall_moves(base, plan)
        xs, ys = [0, 1].map do |k|
          lines = [base, plan].map { |p| p.walls.select { |r| r[k + 2] - r[k] < r[3 - k] - r[1 - k] }.map { |r| [(r[k] + r[k + 2]) / 2, r[3 - k] - r[1 - k]] }.max_by(80, &:last) }
          votes = Hash.new(0.0)
          sums = Hash.new(0.0)
          lines[0].each { |at, long| lines[1].each { |a, l| key = ((at - a) / BIN).round; w = [long, l].min; votes[key] += w; sums[key] += w * (at - a) } }
          votes.max_by(10, &:last).map { |key, w| sums[key] / w }
        end
        xs.product(ys)
      end

      # Share of the smaller plan that lies on something of the other one. A column counts as a metre of wall.
      def fit(base, plan, move)
        walls = plan.walls.map { |r| [r[0] + move[0], r[1] + move[1], r[2] + move[0], r[3] + move[1]] }
        long = ->(r) { [r[2] - r[0], r[3] - r[1]].max }
        on = walls.sum do |r|
          k = r[2] - r[0] >= r[3] - r[1] ? 0 : 1
          covered = base.walls.filter_map do |b|
            next if ((r[1 - k] + r[3 - k]) - (b[1 - k] + b[3 - k])).abs > NEAR * 2 || (b[2] - b[0] >= b[3] - b[1] ? 0 : 1) != k

            s, e = [r[k], b[k]].max, [r[k + 2], b[k + 2]].min
            [s, e] if e > s
          end
          PlanReader.merge(covered, 1.0).sum { |s, e| e - s }
        end
        posts = plan.columns.count { |c| base.columns.any? { |b| [0, 1].all? { |k| (b[k] + b[k + 2] - c[k] - c[k + 2] - 2 * move[k]).abs <= NEAR * 2 } } }
        whole = [base, plan].map { |p| p.walls.sum(&long) + (base.columns.any? && plan.columns.any? ? p.columns.size * 1000 : 0) }.min
        whole.positive? ? (on + posts * 1000) / whole : 0
      end
    end
  end
end
