require 'json'
require 'securerandom'
require 'tmpdir'

module AISketchBridge
  # A drawing under the sheet of the 2D plan panel: DXF, DWG, PDF, PNG or JPG. DXF and DWG come in as lines, which the
  # pencil snaps to and PlanReader can read walls and doors from; a PDF page and an image come in as a picture.
  # Only the path, the place and the scale are kept in the .skp. tests/test_underlay.rb.
  module Underlay
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[LINES PICTURES MAX_SEGMENTS DETAILS MAX_TEXTS MAX_PICTURE ARC_STEP END_GAP CHUNK PDF_PIXELS CONSOLE_SECONDS MAX_DXF CHECKS].each { |c| remove_const(c) if const_defined?(c, false) }
    END_GAP = 10 # mm of wall beside a door at the end of its wall
    LINES = %w[.dxf .dwg].freeze
    PICTURES = { '.png' => 'image/png', '.jpg' => 'image/jpeg', '.jpeg' => 'image/jpeg' }.freeze
    MAX_SEGMENTS = 300_000
    DETAILS = [30, 60, 120, 250, 500].freeze # mm
    MAX_TEXTS = 5000
    MAX_PICTURE = 40 * 1024 * 1024
    ARC_STEP = 10.0 # degrees
    CHUNK = 60_000  # numbers of one message to the panel
    PDF_PIXELS = 6000
    CONSOLE_SECONDS = 75 # an AI client waits two minutes for the whole answer
    MAX_DXF = 200 * 1024 * 1024
    # What PlanReader could not settle, as the panel says it. Other lines of its check are for AI clients.
    CHECKS = {
      /\ABreak of (\d+) mm in a wall at x (-?\d+)\.\.(-?\d+), y (-?\d+)\.\.(-?\d+).*/m => 'Tường hở \1 mm ở X \2 đến \3, Y \4 đến \5, chưa thấy cửa.',
      /\AOpenings read from unclear lines: (.+)\.\z/ => 'Cửa đọc từ nét chưa rõ: \1.',
      /\AWalls that touch nothing, possibly furniture or a fence: (.+)\.\z/ => 'Tường không nối với đâu, có thể là đồ đạc: \1.',
      /\A(\d+) curved wall lines.*/m => 'Có \1 nét tường cong chưa đọc được.',
      /\AAbout ([\d.]+) m of wall lines run at another angle.*/m => 'Khoảng \1 m nét tường xiên chưa đọc được.',
      /\A(\d+) pieces of wall are drawn dashed and were not read: ([^;.]+(?:\.\.[^;.]+)*).*/m => '\1 đoạn tường, vách vẽ nét đứt chưa đọc, đoạn dài nhất ở \2. Có thể là vách của tầng trên.',
      /\A(\d+) window frames stand in no wall and were not read: ([^;.]+(?:\.\.[^;.]+)*).*/m => '\1 cửa sổ nằm ngoài tường nên chưa đọc, cái đầu ở \2. Cần vẽ đoạn tường chứa nó.',
      /\ANo layer name says wall\..*were used: (.+)\. Confirm.*/m => 'Không lớp nào mang tên tường, đã lấy lớp \1.',
      /\AOnly the first (\d+) parts.*/m => 'Chỉ đọc \1 cấu kiện đầu. Phóng to vào một mặt bằng rồi đọc lại.'
    }.freeze

    class << self
      def path_of(value)
        raise ArgumentError, 'Chưa có đường dẫn file lót.' unless value.is_a?(String) && value.size.between?(1, 1024) && !value.match?(/[\x00-\x1f]/)

        full = File.expand_path(value)
        raise ArgumentError, 'Bản lót nhận file DXF, DWG, PDF, PNG hoặc JPG.' unless (LINES + PICTURES.keys + ['.pdf']).include?(File.extname(full).downcase)
        raise ArgumentError, "Không thấy file #{File.basename(full)}." unless File.file?(full)

        full
      end

      # A path that came with the .skp may name a computer elsewhere: Windows would sign in there just to look.
      def elsewhere?(path)
        path.to_s.tr('\\', '/').start_with?('//')
      end

      # { kind: 'lines', base:, box:, layers:, texts: } or { kind: 'picture', data:, paper: mm of paper per pixel, pages: }
      def open(model, path, page = 1)
        path = path_of(path)
        type = File.extname(path).downcase
        return read_once(model, path, 'lines') { |doc| lines(doc) } if LINES.include?(type)
        return pdf(path, page) if type == '.pdf'

        picture(path, PICTURES[type])
      end

      # What the block makes of a drawing, kept beside the drawing itself when that took long to read. A panel that is
      # opened again then needs neither. What SketchUp read of a DWG is not kept: AutoCAD may do better next time.
      def read_once(model, path, part)
        stat = File.stat(path)
        found = Drawing.recall(path, stat, part)
        return found if found

        found = yield(drawing(model, path))
        Drawing.keep(path, stat, part, found) if File.size?(Drawing.kept_at(path, stat, 'drawing'))
        found
      end

      # The file as Drawing reads a DXF, so everything that works on a DXF works on a DWG.
      def drawing(model, path)
        return Drawing.load(Drawing.validate_path(path)) if File.extname(path).casecmp('.dxf').zero?

        stat = File.stat(path)
        key = [path, stat.size, stat.mtime.to_f]
        return @dwg[:doc] if @dwg && @dwg[:key] == key

        doc = (autocad && Drawing.stored(path, stat) { by_autocad(path) }) || import(model, path)
        doc[:file] = { 'name' => File.basename(path), 'bytes' => stat.size }
        @dwg = { key: key, doc: doc }
        doc
      end

      # SketchUp drops every text of a DWG, and with them the names of the plans. AutoCAD on the same computer keeps
      # them, so it writes a DXF first. nil without AutoCAD, or when that fails: SketchUp reads the file then.
      def by_autocad(path)
        console = autocad
        return unless console

        Dir.mktmpdir('asb-') do |work|
          to_dxf(console, path, work)
          made = File.join(work, 'sheet.dxf')
          Drawing.parse(File.binread(made)) if File.size?(made)&.<=(MAX_DXF)
        end
      rescue ArgumentError, SystemCallError
        nil
      end

      # The newest AutoCAD with a console, wherever it is installed: Windows knows the folder.
      def autocad
        return unless Gem.win_platform?

        @autocad ||= (registered + Dir.glob("#{ENV['ProgramW6432'].to_s.tr('\\', '/')}/Autodesk/AutoCAD*").map { |f| [f[/\d{4}\z/].to_f, f] })
                     .sort_by { |v, _| -v }.map { |_, f| File.join(f, 'accoreconsole.exe') }.find { |f| File.file?(f) }
      end

      # [[2026.0, folder], ...] of HKLM\SOFTWARE\Autodesk\AutoCAD\R25.1\ACAD-9101:409
      def registered
        require 'win32/registry'
        out = []
        ::Win32::Registry::HKEY_LOCAL_MACHINE.open('SOFTWARE\\Autodesk\\AutoCAD', ::Win32::Registry::KEY_READ | 0x100) do |all|
          all.each_key do |version, _|
            all.open(version) do |one|
              one.each_key do |product, _|
                folder = one.open(product) { |k| k['AcadLocation'] }
                # R25.1 is 2026, R24.3 is 2024; only the order counts.
                out << [version[/[\d.]+/].to_f + 2000, folder.tr('\\', '/')] if folder.is_a?(String) && !folder.empty?
              rescue ::Win32::Registry::Error
                next
              end
            end
          end
        end
        out
      rescue LoadError, ::StandardError
        []
      end

      def to_dxf(console, path, work)
        run_hidden({ 'ASB_CONSOLE' => console, 'ASB_DWG' => path, 'ASB_WORK' => work, 'ASB_SECONDS' => CONSOLE_SECONDS.to_s }, script('dwg_to_dxf.ps1'))
      end

      # SketchUp reads the DWG into a definition of its own; taking the step back leaves the model as it was.
      def import(model, path)
        model.start_operation('Read DWG', true)
        begin
          found = model.definitions.import(path)
          raise ArgumentError, "SketchUp không đọc được #{File.basename(path)}. Lưu thành DXF rồi chọn lại." unless found

          # SketchUp takes a DWG for millimetres. A house of a few millimetres was drawn in metres, and its points
          # have run together, so it is read again.
          metres = [found.bounds.width, found.bounds.height].max.to_f * 25.4 < 1000 && model.definitions.import(path, units: 'm')
          from_definition(model, metres || found).merge(metres: metres ? true : false)
        ensure
          model.abort_operation
        end
      end

      def from_definition(model, top)
        doc = { header: {}, layers: {}, blocks: {}, entities: [], block_bbox: {}, scale: 1.0, unit_name: 'mm' }
        model.layers.each { |l| doc[:layers][l.name] = { color: l.visible? ? 7 : -7, flags: 0 } }
        todo = [[top, doc[:entities]]]
        until todo.empty?
          definition, out = todo.pop
          seen = {}
          edges = []
          definition.entities.each do |e|
            case e
            when Sketchup::Edge
              curve = e.curve
              if curve.is_a?(Sketchup::ArcCurve) && round?(curve)
                out << arc(curve, layer_name(e)) unless seen[curve.entityID]
                seen[curve.entityID] = true
              else
                edges << [layer_name(e), *[e.start, e.end].map { |v| [v.entityID, flat(v.position)] }]
              end
            when Sketchup::Group, Sketchup::ComponentInstance
              name = e.definition.name
              unless doc[:blocks].key?(name)
                doc[:blocks][name] = { name: name, base: [0.0, 0.0], entities: [] }
                todo << [e.definition, doc[:blocks][name][:entities]]
              end
              out << insert(name, layer_name(e), e.transformation.to_a)
            end
          end
          out.concat(outlines(edges))
        end
        doc
      end

      # A polyline arrives as loose edges. Edges of one layer that go round, two at every corner, are one outline
      # again: columns are found by it. edges: [layer, [id, point], [id, point]].
      def outlines(edges)
        edges.group_by(&:first).flat_map do |layer, list|
          at = Hash.new { |h, k| h[k] = [] }
          list.each { |e| e[1..].each { |id, _| at[id] << e } }
          used = {}.compare_by_identity
          list.filter_map do |e|
            next if used[e]

            ring = ring_from(e, at)
            next { type: 'LINE', layer: layer, p: e[1][1] + e[2][1] } unless ring

            ring.each { |_, edge| used[edge] = true }
            { type: 'POLYLINE', layer: layer, pts: ring.map(&:first), bulges: [], closed: true }
          end
        end
      end

      # [point, edge] around the outline that edge belongs to, or nil.
      def ring_from(edge, at)
        first = edge[1]
        here = edge[2]
        ring = [[first[1], edge]]
        until here[0] == first[0]
          return nil unless at[here[0]].size == 2

          edge = at[here[0]].find { |e| !e.equal?(ring[-1][1]) }
          return nil if edge.nil?

          ring << [here[1], edge]
          here = edge[1][0] == here[0] ? edge[2] : edge[1]
        end
        at[first[0]].size == 2 && ring.size > 2 ? ring : nil
      end

      # Column-major 4x4 matrix, lengths in inches.
      def insert(name, layer, m)
        w = m[15].zero? ? 1.0 : m[15]
        sx = Math.hypot(m[0], m[1]) / w
        sy = Math.hypot(m[4], m[5]) / w
        sy = -sy if m[0] * m[5] - m[1] * m[4] < 0
        { type: 'INSERT', layer: layer, name: name, p: [m[12] / w * 25.4, m[13] / w * 25.4], sx: sx, sy: sy,
          rot: Math.atan2(m[1], m[0]) * 180 / Math::PI, has_attribs: false, attribs: {} }
      end

      def lines(doc)
        strokes = []
        texts = []
        each_line(doc) do |layer, pts, text|
          if text
            texts << [text[0], *pts[0], *text[1..]] if texts.size < MAX_TEXTS
            next
          end
          strokes << [layer, pts, Drawing.bbox_of(pts)]
        end
        raise ArgumentError, 'File này không có nét nào đọc được.' if strokes.empty?

        strokes, left_out = without_details(strokes, doc[:scale])
        layers = strokes.group_by(&:first).transform_values { |list| list.map { |s| s[1] } }
        box = strokes.map(&:last).reduce { |a, b| Drawing.merge_bbox(a, b) }

        # Measured from the corner of the drawing: far from zero the picture would lose its millimetres.
        s = doc[:scale]
        x, y = box[0, 2]
        put = ->(p) { [((p[0] - x) * s).round(1), ((p[1] - y) * s).round(1)] }
        { 'kind' => 'lines', 'left_out_mm' => left_out, 'metres' => doc[:metres] == true, 'base' => [x * s, y * s].map { |v| v.round(1) }, 'size' => put.(box[2, 2]),
          'layers' => layers.sort_by { |n, _| n.downcase }.map do |name, all|
            { 'name' => name, 'off' => hidden?(doc, name), 'segs' => all.flat_map { |pts| pts.map(&put).each_cons(2).flat_map { |a, b| a + b } } }
          end,
          'texts' => texts.map { |t, px, py, h, rot, mid, layer| [t, *put.([px, py]), (h * s).round(1), rot.round(1), mid, layer] } }
      end

      # A drawing too large to show loses its smallest strokes, taps and hinges first: [strokes, size in mm below which they went].
      def without_details(strokes, scale)
        count = ->(list) { list.sum { |s| s[1].size - 1 } }
        return [strokes, nil] if count.(strokes) <= MAX_SEGMENTS

        DETAILS.each do |size|
          strokes = strokes.select { |_, _, b| [b[2] - b[0], b[3] - b[1]].max * scale >= size }
          return [strokes, size] if strokes.any? && count.(strokes) <= MAX_SEGMENTS
        end
        raise ArgumentError, "Bản vẽ có hơn #{MAX_SEGMENTS} nét. Tách riêng mặt bằng cần lót ra một file rồi chọn lại."
      end

      # The same drawing in pieces a message to the panel can carry.
      def pieces(sheet)
        return [sheet] unless sheet['kind'] == 'lines'

        head = sheet.merge('layers' => sheet['layers'].map { |l| l.merge('segs' => []) })
        [head] + sheet['layers'].each_with_index.flat_map { |l, i| l['segs'].each_slice(CHUNK).map { |part| { 'layer' => i, 'segs' => part } } }
      end

      # The floor plans of a file, kept until another file is looked at.
      def plans(model, path)
        path = path_of(path)
        stat = File.stat(path)
        key = [path, stat.size, stat.mtime.to_f]
        return @plans[:found] if @plans && @plans[:key] == key

        begin
          found = read_once(model, path, 'plans') { |doc| SheetPlans.find(doc).merge(texts: text?(doc)) }
        rescue ArgumentError => e
          raise unless e.message.start_with?('More than')

          raise ArgumentError, 'Bản vẽ quá nhiều nét nên chưa tách được các mặt bằng. Xóa các bản vẽ không cần trong file CAD rồi chọn lại.'
        end
        @plans = { key: key, found: found }
        found
      end

      def text?(doc)
        (doc[:entities] + doc[:blocks].values.flat_map { |b| b[:entities] }).any? { |e| e[:type] == 'TEXT' }
      end

      # What the panel shows of them, with the floors the titles name.
      def plan_list(model, path)
        found = plans(model, path)
        # Without a single text the order on the sheet is no ground for a guess.
        blind = found[:plans].size > 1 && !found[:texts]
        floors, named = blind ? [{}, false] : SheetPlans.storeys(found[:plans])
        labels = SheetPlans.labels(found[:plans], floors)
        { 'named' => named, 'blind' => blind, 'plans' => found[:plans].map { |p| { 'title' => p.title, 'size' => [p.box[2] - p.box[0], p.box[3] - p.box[1]].map(&:round), 'floors' => labels[p] || '', 'clip' => p.region.values_at('min_mm', 'max_mm').flatten } } }
      end

      # rows: [{ 'floors' => what the user wrote ("Hầm B2", "5-33"), 'clip' => the part of the file }, ...], doc: the panel as it is.
      # Returns the storeys the panel needs and one underlay per storey, or the row that is wrong and why.
      def lay_out(model, path, rows, doc)
        found = plans(model, path)
        raise ArgumentError, "Bản vẽ xoay nghiêng #{found[:turn].abs.round(1)} độ. Xoay thẳng trong file gốc rồi chọn lại." if found[:turn].abs > 0.05

        taken = {}
        rows.each_with_index do |row, i|
          floors = SheetPlans.read_floors(row['floors'])
          return { 'row' => i, 'why' => "Không hiểu \"#{row['floors']}\". Ghi như Hầm B1, Trệt, Tầng 2, 5-33, Mái, hoặc để trống." } unless floors

          floors.each do |f|
            return { 'row' => i, 'why' => "#{SheetPlans.floor_name(f)} đang có hai mặt bằng (số #{taken[f] + 1} và #{i + 1})." } if taken[f]

            taken[f] = i
          end
        end
        raise ArgumentError, 'Ghi tầng cho ít nhất một mặt bằng.' if taken.empty?

        storeys, at = SheetPlans.stack(taken.keys, doc['storeys'], fresh?(doc, path))
        drawn = rows.map { |row| found[:plans].find { |p| p.region.values_at('min_mm', 'max_mm').flatten == row['clip'] } || SheetPlans.marked(found, row['clip']) }
        in_use = %w[parts frames].flat_map { |k| (doc[k] || []).map { |p| p['storey'] } }.uniq
        taken.keys.group_by { |f| taken[f] }.each_value { |run| SheetPlans.join_typical(storeys, at, run.sort, in_use) }
        chosen = taken.map { |f, i| [at[f], drawn[i]] }.uniq(&:first).sort_by(&:first)
        below = doc['parts'].group_by { |p| p['storey'] }.transform_values { |list| SheetPlans.of_parts(list) }.compact
        spots = SheetPlans.place(chosen, below)
        list = chosen.map do |storey, plan|
          (x, y), sure = spots[plan]
          { 'storey' => storey, 'x' => x.round(1), 'y' => y.round(1), 'mm' => found[:ratio], 'clip' => plan.region.values_at('min_mm', 'max_mm').flatten, 'title' => plan.title, 'sure' => sure }
        end
        { 'storeys' => storeys, 'list' => list }
      end

      # Nothing hangs on the storeys of the panel yet, so they may be numbered anew.
      def fresh?(doc, path)
        doc['parts'].empty? && (doc['frames'] || []).empty? && (doc['under'] || []).all? { |u| u['path'] == path && !u['clip'] }
      end

      # A door that reaches the end of its wall would be refused, and the whole floor with it: it gives up the last
      # centimetre. One that is left without room goes, and is said.
      def keep_ends(parts)
        walls = parts.select { |p| p['type'] == 'wall' }.to_h { |w| [w['id'], w] }
        notes = []
        kept = parts.filter_map do |p|
          w = p['in'] && walls[p['in']]
          next p unless w

          k = w['x_to'] - w['x_from'] >= w['y_to'] - w['y_from'] ? 'x' : 'y'
          from, to = ["#{k}_from", "#{k}_to"]
          s = p[from] < w[from] + 1 ? w[from] + END_GAP : p[from]
          e = p[to] > w[to] - 1 ? w[to] - END_GAP : p[to]
          next p if s == p[from] && e == p[to]

          whole = s != p[from] && e != p[to]
          notes << (e - s < 400 ? "Bỏ cửa #{p['id']}: tường #{w['id']} không đủ chỗ." : "Cửa #{p['id']} dài hết tường #{w['id']}, xem lại.") if whole || e - s < 400
          e - s < 400 ? nil : p.merge(from => s, to => e)
        end
        [kept, notes]
      end

      # What PlanReader finds, as changes for PlanEdit, with what to check as the panel says it and in full for AI clients. sizes: heights of doors and windows, which no plan shows.
      def walls(model, item, plan, region, sizes, roles = nil)
        doc = drawing(model, path_of(item['path']))
        x, y, mm = item.values_at('x', 'y', 'mm').map(&:to_f)
        low, high = item['clip'] ? [item['clip'][0, 2], item['clip'][2, 2]] : region && [region[0, 2], region[2, 2]].map { |p| [(p[0] - x) / mm, (p[1] - y) / mm] }
        found = PlanReader.recognise(doc, 'region' => low && { 'min_mm' => low, 'max_mm' => high }, 'origin_mm' => [-x, -y], 'storey' => item['storey'], 'layer_roles' => roles, 'all' => true)
        raise ArgumentError, 'File có nhiều mặt bằng: gửi region_mm của mặt bằng cần đọc.' if found['status'] == 'choose_region'
        raise ArgumentError, 'Không thấy cặp nét tường nào trong phần đang nhìn. Kéo bản vẽ cho mặt bằng nằm gọn trong khung rồi đọc lại.' if found['parts'].nil?

        ratio = found['mm_per_unit'] / doc[:scale]
        raise ArgumentError, "Theo bề dày tường thì bản lót phải phóng #{(ratio / mm).round(3)} lần. Bấm Chỉnh tỷ lệ rồi đọc lại." if (ratio / mm - 1).abs > 0.01
        raise ArgumentError, "Bản lót xoay nghiêng #{found['turned_deg'].abs.round(1)} độ. Xoay thẳng trong file gốc rồi chọn lại." if found['turned_deg'].abs > 0.05

        ids = {}
        add = fresh(found['parts'], plan, item['storey'], ids).map do |p|
          p = p.slice(*PlanEdit::PART_KEYS)
          p['type'] = 'door' if p['type'] == 'opening'
          p['type'] == 'wall' || p['type'] == 'column' ? p : sizes.fetch(p['type']).merge(p)
        end
        raise ArgumentError, 'Phần đang nhìn không có tường hay cửa nào mới.' if add.empty?

        add, tight = keep_ends(add)
        [add, tight + found['check'].filter_map { |t| said(t, ids) }, tight + found['check'].map { |t| renamed(t, ids) }]
      end

      # Only what is not on the sheet yet, under ids that are free.
      def fresh(parts, plan, storey, ids)
        here = plan['parts'].select { |p| p['storey'] == storey }
        used = (plan['parts'] + plan['grids']).to_h { |p| [p['id'], true] }
        gone = {}
        parts.filter_map do |p|
          if gone[p['in']] || here.any? { |q| q['type'] == p['type'] && covers?(q, p) }
            gone[p['id']] = true
            next
          end
          id = p['id']
          stem = id[/\A.*?(?=\d+\z)/] || id
          n = id[/\d+\z/].to_i
          n += 1 while used["#{stem}#{n}"]
          used["#{stem}#{n}"] = true
          ids[id] = "#{stem}#{n}"
          p.merge('id' => ids[id]).merge(p['in'] ? { 'in' => ids[p['in']] } : {})
        end
      end

      def covers?(a, b)
        wide = [a['x_to'], b['x_to']].min - [a['x_from'], b['x_from']].max
        deep = [a['y_to'], b['y_to']].min - [a['y_from'], b['y_from']].max
        wide.positive? && deep.positive? && wide * deep > (b['x_to'] - b['x_from']) * (b['y_to'] - b['y_from']) * 0.5
      end

      def said(text, ids = {})
        rule = CHECKS.find { |from, _| text.match?(from) }
        rule && renamed(text.sub(*rule), ids)
      end

      def renamed(text, ids)
        text.gsub(/\b(?:F\d+_)?[WDSC]\d+\b/) { |id| ids[id] || id }
      end

      private

      def layer_name(entity)
        # SketchUp's own name for layer 0; what lies on it in a block takes the layer of the block.
        %w[Layer0 Untagged].include?(entity.layer.name) ? '0' : entity.layer.name
      end

      # ArcCurve#circular? is about closed circles; an ellipse has two axes of its own.
      def round?(curve)
        (curve.xaxis.length - curve.yaxis.length).abs < 0.001
      end

      def flat(point)
        [point.x.to_f * 25.4, point.y.to_f * 25.4]
      end

      def arc(curve, layer)
        c = flat(curve.center)
        first = Math.atan2(curve.xaxis.y, curve.xaxis.x) * 180 / Math::PI
        a0, a1 = curve.start_angle * 180 / Math::PI, curve.end_angle * 180 / Math::PI
        r = curve.radius.to_f * 25.4
        return { type: 'CIRCLE', layer: layer, c: c, r: r } if (a1 - a0).abs > 359.9

        # Seen from below, the angles run the other way.
        a0, a1 = curve.normal.z < 0 ? [first - a1, first - a0] : [first + a0, first + a1]
        { type: 'ARC', layer: layer, c: c, r: r, a0: a0, a1: a1 }
      end

      def hidden?(doc, name)
        l = doc[:layers][name]
        !l.nil? && (l[:color].to_i.negative? || l[:flags].to_i.anybits?(1))
      end

      # Yields the layer and the points of every line, block contents included, and texts as [text, height, turn, middle, layer].
      def each_line(doc, &out)
        walk = lambda do |ents, chain, move, parent|
          tp = Drawing.mover(move)
          ents.each do |e|
            layer = e[:layer] == '0' && parent ? parent : e[:layer]
            case e[:type]
            when 'LINE' then out.call(layer, [e[:p][0, 2], e[:p][2, 2]].map(&tp), nil)
            when 'POLYLINE' then out.call(layer, polyline(e).map(&tp), nil) if e[:pts].size > 1
            when 'CIRCLE' then out.call(layer, turn(e, 0.0, 360.0).map(&tp), nil)
            when 'ARC' then out.call(layer, turn(e, e[:a0], e[:a0] + (e[:a1] - e[:a0]) % 360.0).map(&tp), nil)
            when 'TEXT'
              size = chain.reduce(1.0) { |k, ins| k * ins[:sy].abs }
              next if e[:text].to_s.empty? || !e[:h].to_f.positive?

              out.call(layer, [tp.(e[:p])], [e[:text][0, 120], e[:h] * size, e[:rot].to_f + chain.sum { |ins| ins[:rot] }, e[:middle] ? 1 : 0, layer])
            when 'INSERT', 'DIMENSION'
              walk.call(e[:texts], chain, move, layer) if e[:texts]
              block = doc[:blocks][e[:type] == 'INSERT' ? e[:name] : e[:block]]
              next if block.nil? || chain.size >= Drawing::MAX_BLOCK_DEPTH

              # The picture of a dimension is a block drawn in place.
              here = e[:type] == 'DIMENSION'
              walk.call(block[:entities], chain + [here ? { sy: 1.0, rot: 0.0 } : e], here ? move : Drawing.moving(move, e, block[:base]), layer)
            end
          end
        end
        walk.call(doc[:entities], [], nil, nil)
      end

      def turn(e, from, to)
        n = [((to - from).abs / ARC_STEP).ceil, 1].max
        (0..n).map { |i| a = (from + (to - from) * i / n) * Math::PI / 180; [e[:c][0] + e[:r] * Math.cos(a), e[:c][1] + e[:r] * Math.sin(a)] }
      end

      def polyline(e)
        pts = e[:pts]
        return pts if pts.size < 2

        ends = e[:closed] && pts.size > 2 ? pts + [pts[0]] : pts
        ends.each_cons(2).with_index.reduce([ends[0]]) do |out, ((a, b), i)|
          bulge = e[:bulges][i].to_f
          next out << b if bulge.abs < 0.01

          k = (1.0 / bulge - bulge) / 4.0
          c = [(a[0] + b[0]) / 2 - (b[1] - a[1]) * k, (a[1] + b[1]) / 2 + (b[0] - a[0]) * k]
          from = Math.atan2(a[1] - c[1], a[0] - c[0]) * 180 / Math::PI
          out + turn({ c: c, r: Math.hypot(a[0] - c[0], a[1] - c[1]) }, from, from + Math.atan(bulge) * 720 / Math::PI)[1..]
        end
      end

      def picture(path, mime, more = {})
        raise ArgumentError, 'Ảnh lót nặng quá 40 MB.' if File.size(path) > MAX_PICTURE

        { 'kind' => 'picture', 'data' => "data:#{mime};base64,#{[File.binread(path)].pack('m0')}" }.merge(more)
      end

      # Started by Ruby itself, a console window would flash up. What went wrong shows in the missing answer.
      def run_hidden(env, command)
        require 'win32ole'
        shell = WIN32OLE.new('WScript.Shell')
        around = shell.Environment('Process')
        env.each { |k, v| around.setproperty('Item', k, v) }
        shell.Run(command, 0, true)
        env.each_key { |k| around.Remove(k) }
      rescue WIN32OLERuntimeError
        nil
      end

      def script(name)
        "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"#{File.join(EXTENSION_ROOT, 'ui', name).tr('/', '\\')}\""
      end

      # One page as a picture, drawn by Windows itself.
      def pdf(path, page)
        raise ArgumentError, 'Trên Mac, xuất trang PDF ra PNG rồi chọn ảnh đó.' unless Gem.win_platform?

        stem = File.join(Dir.tmpdir, "asb_#{SecureRandom.hex(12)}")
        run_hidden({ 'ASB_PDF' => path, 'ASB_PAGE' => page.to_i.to_s, 'ASB_PIXELS' => PDF_PIXELS.to_s, 'ASB_OUT' => stem },
                   script('pdf_page.ps1'))
        told = File.file?("#{stem}.json") ? JSON.parse(File.read("#{stem}.json", encoding: 'UTF-8')) : {}
        unless told['width'] && File.size?("#{stem}.png")
          raise ArgumentError, told['error'] == 'password' ? 'PDF này có mật khẩu.' : 'Windows không mở được PDF này. Xuất trang cần lót ra PNG rồi chọn ảnh.'
        end

        picture("#{stem}.png", 'image/png', 'paper' => told['paper_mm'].to_f / told['width'], 'pages' => told['pages'], 'page' => told['page'])
      ensure
        %w[png json].each { |e| File.delete("#{stem}.#{e}") if stem && File.file?("#{stem}.#{e}") }
      end
    end
  end
end
