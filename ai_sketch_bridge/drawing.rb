# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'

# Read-only DXF reader for the read_drawing tool.
#
# Pure Ruby (no SketchUp API), so it can be tested outside SketchUp. It reads
# ASCII DXF files and returns compact, unit-normalised (mm) data for an AI
# client: a summary of layers, blocks and titles, or the entities of a region.
# It never writes to the drawing and never interprets what a layer means;
# mapping layers to walls, doors and so on is left to the caller.
module AISketchBridge
  module Drawing
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[MAX_FILE_BYTES MAX_ENTITIES DEFAULT_LIMIT MAX_POLY_POINTS MAX_TEXTS MAX_BLOCK_DEPTH ENTITY_TYPES UNIT_SCALE CODEPAGES CP1258_HIGH CP1258_HIGH_CHARS SWEEP_EVERY STORE STORED].each { |c| remove_const(c) if const_defined?(c, false) }
    MAX_FILE_BYTES = 64 * 1024 * 1024
    SWEEP_EVERY = 150_000 # entities
    STORE = 'asb-drawings' # folder for drawings that took long to read, under the temporary files of the user
    STORED = 12 # files, up to three of one drawing: what was read, its lines for the panel, its plans
    MAX_ENTITIES = 2000
    DEFAULT_LIMIT = 500
    MAX_POLY_POINTS = 512
    MAX_TEXTS = 300
    MAX_BLOCK_DEPTH = 4
    ENTITY_TYPES = %w[line polyline circle arc text dimension insert hatch].freeze

    # $INSUNITS code => millimetres per drawing unit.
    UNIT_SCALE = {
      0 => [1.0, 'unitless (read as mm)'], 1 => [25.4, 'inch'], 2 => [304.8, 'foot'],
      4 => [1.0, 'mm'], 5 => [10.0, 'cm'], 6 => [1000.0, 'm'], 8 => [0.0000254, 'microinch'],
      9 => [0.0254, 'mil'], 10 => [914.4, 'yard'], 14 => [100.0, 'dm']
    }.freeze

    CODEPAGES = {
      'ANSI_1250' => 'Windows-1250', 'ANSI_1251' => 'Windows-1251', 'ANSI_1252' => 'Windows-1252',
      'ANSI_1253' => 'Windows-1253', 'ANSI_1254' => 'Windows-1254', 'ANSI_1255' => 'Windows-1255',
      'ANSI_1256' => 'Windows-1256', 'ANSI_1257' => 'Windows-1257', 'ANSI_1258' => 'Windows-1258',
      'ANSI_874' => 'Windows-874', 'ANSI_932' => 'Windows-31J', 'ANSI_936' => 'GBK',
      'ANSI_949' => 'CP949', 'ANSI_950' => 'Big5'
    }.freeze

    # Windows-1258 (Vietnamese) bytes 0x80–0xFF; Ruby ships no converter for it.
    CP1258_HIGH = '€?‚ƒ„…†‡ˆ‰?‹Œ????‘’“”•–—˜™?›œ??Ÿ?¡¢£¤¥¦§¨©ª«¬?®¯°±²³´µ¶·¸¹º»¼½¾¿ÀÁÂĂÄÅÆÇÈÉÊË̀ÍÎÏĐÑ̉ÓÔƠÖ×ØÙÚÛÜỮßàáâăäåæçèéêë́íîïđṇ̃óôơö÷øùúûüư₫ÿ'
    CP1258_HIGH_CHARS = CP1258_HIGH.chars.freeze

    @cache = nil

    class << self
      # Entry point used by the bridge dispatcher.
      def read(request)
        mode = request['mode'] || 'summary'
        raise ArgumentError, 'mode must be "summary", "extract" or "recognize".' unless %w[summary extract recognize].include?(mode)
        return PlanReader.read(request) if mode == 'recognize'

        doc = open_file(request['path'])
        mode == 'summary' ? summary(doc) : extract(doc, request)
      end

      # A DWG goes through AutoCAD when it is installed. Else SketchUp reads it, which leaves its texts and dimensions out.
      def open_file(path)
        return load(validate_path(path)) unless path.is_a?(String) && File.extname(path.strip).casecmp('.dwg').zero?

        Underlay.drawing(Sketchup.active_model, Underlay.path_of(path.strip))
      end

      def validate_path(path)
        raise ArgumentError, 'Give path: the full path of a .dxf or .dwg file on this computer.' unless path.is_a?(String) && !path.strip.empty?
        raise ArgumentError, 'path is too long.' if path.length > 1024
        raise ArgumentError, 'path contains control characters.' if path.match?(/[\x00-\x1f]/)

        full = File.expand_path(path)
        raise ArgumentError, 'Only .dxf and .dwg files can be read.' unless File.extname(full).casecmp('.dxf').zero?
        raise ArgumentError, "File not found: #{full}" unless File.file?(full)
        raise ArgumentError, "The file is larger than #{MAX_FILE_BYTES / 1024 / 1024} MB." if File.size(full) > MAX_FILE_BYTES

        full
      end

      # Parses the file once and keeps the result while path, size and mtime stay the same.
      def load(path)
        stat = File.stat(path)
        key = [path, stat.size, stat.mtime.to_f]
        return @cache[:doc] if @cache && @cache[:key] == key

        doc = stat.size > 4 * 1024 * 1024 ? stored(path, stat) { parse(File.binread(path)) } : parse(File.binread(path))
        doc[:file] = { 'name' => File.basename(path), 'bytes' => stat.size }
        @cache = { key: key, doc: doc }
        doc
      end

      # The result of the block, kept on disk while the file stays as it is: opening the panel again in another session
      # reads a large drawing in a moment.
      def stored(path, stat)
        recall(path, stat, 'drawing') || yield.tap { |doc| keep(path, stat, 'drawing', doc) if doc }
      end

      def kept_at(path, stat, part)
        File.join(Dir.tmpdir, STORE, "#{Digest::SHA256.hexdigest([path, stat.size, stat.mtime.to_i, AISketchBridge.respond_to?(:extension_version) ? AISketchBridge.extension_version : 0].join('|'))[0, 32]}-#{part}.bin")
      end

      def recall(path, stat, part)
        kept = kept_at(path, stat, part)
        return unless File.size?(kept)

        FileUtils.touch(kept)
        Marshal.load(File.binread(kept))
      rescue ArgumentError, TypeError, SystemCallError
        nil # cut short: read again
      end

      def keep(path, stat, part, what)
        kept = kept_at(path, stat, part)
        FileUtils.mkdir_p(File.dirname(kept))
        File.binwrite(kept, Marshal.dump(what))
        Dir.glob(File.join(File.dirname(kept), '*.bin')).sort_by { |f| -File.mtime(f).to_f }.drop(STORED).each { |f| File.delete(f) }
      rescue SystemCallError
        nil # a full disk is no reason not to show the drawing
      end

      def clear_cache
        @cache = nil
      end

      # ---------------------------------------------------------------- parsing

      # Millions of small objects that all stay alive: Ruby spent four fifths of the time looking through them for
      # garbage. It does so a few times only while a file of a size we take is read.
      def parse(bytes)
        raise ArgumentError, 'Binary DXF is not supported. Save the drawing as ASCII DXF.' if bytes.start_with?('AutoCAD Binary DXF')
        return read_pairs(bytes) if bytes.bytesize > MAX_FILE_BYTES

        was_off = GC.disable
        begin
          read_pairs(bytes)
        ensure
          GC.enable unless was_off
        end
      end

      def read_pairs(bytes)
        pairs = to_pairs(bytes)
        doc = { header: {}, layers: {}, blocks: {}, entities: [] }
        i = 0
        while i < pairs.size
          code, value = pairs[i]
          if code == 0 && value == 'SECTION'
            name = pairs[i + 1] && pairs[i + 1][1]
            i += 2
            case name
            when 'HEADER' then i = parse_header(pairs, i, doc)
            when 'TABLES' then i = parse_tables(pairs, i, doc)
            when 'BLOCKS' then i = parse_blocks(pairs, i, doc)
            when 'ENTITIES' then i = parse_entity_list(pairs, i, doc[:entities], 'ENDSEC')
            else i = skip_section(pairs, i)
            end
          else
            i += 1
          end
        end
        finish(doc)
      end

      def to_pairs(bytes)
        head = bytes[0, 65_536].b
        version = head[/\$ACADVER\s*\r?\n\s*1\s*\r?\n\s*(AC\d+)/n, 1]
        codepage = head[/\$DWGCODEPAGE\s*\r?\n\s*3\s*\r?\n\s*(\S+)/n, 1]
        text = bytes.dup.force_encoding('UTF-8')
        unless version && version >= 'AC1021' && text.valid_encoding?
          text = decode_codepage(bytes, CODEPAGES[codepage.to_s.upcase] || 'Windows-1252')
        end
        lines = text.split(/\r?\n/)
        pairs = []
        (0...(lines.size / 2)).each do |k|
          code = Integer(lines[2 * k].strip, 10)
          pairs << [code, lines[2 * k + 1]]
        rescue ArgumentError
          raise ArgumentError, "This does not look like an ASCII DXF file (bad group code on line #{2 * k + 1})."
        end
        pairs
      end

      def decode_codepage(bytes, enc)
        if enc == 'Windows-1258'
          out = bytes.b.gsub(/[\x80-\xFF]/n) { |ch| CP1258_HIGH_CHARS[ch.ord - 128].b }
          return out.force_encoding('UTF-8')
        end

        bytes.dup.force_encoding(enc).encode('UTF-8', invalid: :replace, undef: :replace, replace: '?')
      rescue Encoding::ConverterNotFoundError
        bytes.dup.force_encoding('Windows-1252').encode('UTF-8', invalid: :replace, undef: :replace, replace: '?')
      end

      def skip_section(pairs, i)
        i += 1 until i >= pairs.size || (pairs[i][0] == 0 && pairs[i][1] == 'ENDSEC')
        i + 1
      end

      def parse_header(pairs, i, doc)
        var = nil
        while i < pairs.size
          code, value = pairs[i]
          break if code == 0 && value == 'ENDSEC'

          if code == 9
            var = value.strip
          elsif var
            case var
            when '$ACADVER', '$DWGCODEPAGE' then doc[:header][var] = value.strip
            when '$INSUNITS' then doc[:header][var] = value.to_i
            when '$EXTMIN', '$EXTMAX'
              doc[:header][var] ||= []
              doc[:header][var] << value.to_f if [10, 20].include?(code)
            end
          end
          i += 1
        end
        i + 1
      end

      def parse_tables(pairs, i, doc)
        in_layer = false
        current = nil
        while i < pairs.size
          code, value = pairs[i]
          break if code == 0 && value == 'ENDSEC'

          if code == 0
            doc[:layers][current[:name]] = current if current && current[:name]
            current = nil
            in_layer = value == 'LAYER'
            current = { name: nil, flags: 0, color: 7 } if in_layer
          elsif in_layer && current
            case code
            when 2 then current[:name] = value.strip
            when 70 then current[:flags] = value.to_i
            when 62 then current[:color] = value.to_i
            when 6 then current[:ltype] = value.strip
            end
          end
          i += 1
        end
        doc[:layers][current[:name]] = current if current && current[:name]
        i + 1
      end

      def parse_blocks(pairs, i, doc)
        while i < pairs.size
          code, value = pairs[i]
          break if code == 0 && value == 'ENDSEC'

          if code == 0 && value == 'BLOCK'
            block = { name: nil, base: [0.0, 0.0], entities: [] }
            i += 1
            while i < pairs.size && pairs[i][0] != 0
              c, v = pairs[i]
              case c
              when 2 then block[:name] = v.strip
              when 10 then block[:base][0] = v.to_f
              when 20 then block[:base][1] = v.to_f
              end
              i += 1
            end
            i = parse_entity_list(pairs, i, block[:entities], 'ENDBLK')
            doc[:blocks][block[:name]] = block if block[:name]
          else
            i += 1
          end
        end
        i + 1
      end

      # Reads entities until `stop` (ENDSEC or ENDBLK). Returns the index after it.
      def parse_entity_list(pairs, i, out, stop)
        while i < pairs.size
          code, value = pairs[i]
          if code == 0 && value == stop
            i += 1
            i += 1 while i < pairs.size && pairs[i][0] != 0
            return i
          end
          if code == 0 && value == 'ENDSEC'
            return i
          end

          if code == 0
            @read = @read.to_i + 1
            GC.start if (@read % SWEEP_EVERY).zero?
            type = value.strip
            i += 1
            start = i
            i += 1 while i < pairs.size && pairs[i][0] != 0
            data = pairs[start...i]
            case type
            when 'POLYLINE'
              poly, i = read_old_polyline(data, pairs, i)
              keep_linetype(poly, data)
              out << poly
            when 'INSERT'
              ins = build_entity('INSERT', data)
              if ins && ins[:has_attribs]
                ins[:attribs], ins[:texts], i = read_attribs(pairs, i)
              end
              out << ins if ins
            else
              ent = build_entity(type, data)
              keep_linetype(ent, data) if ent && %w[LINE POLYLINE].include?(ent[:type])
              out << ent if ent
            end
          else
            i += 1
          end
        end
        i
      end

      # Only written when the entity has its own linetype; otherwise the layer decides.
      def keep_linetype(ent, data)
        own = data.find { |c, _| c == 6 }
        ent[:ltype] = own[1].strip if own && !own[1].strip.casecmp?('BYLAYER')
      end

      def read_attribs(pairs, i)
        attribs = {}
        texts = [] # the same values as they stand in the drawing: names of floors, rooms and axes are often attributes
        while i < pairs.size && pairs[i][0] == 0 && pairs[i][1] == 'ATTRIB'
          i += 1
          start = i
          tag = nil
          val = nil
          while i < pairs.size && pairs[i][0] != 0
            tag = pairs[i][1].strip if pairs[i][0] == 2
            val = pairs[i][1] if pairs[i][0] == 1
            i += 1
          end
          attribs[tag] = clean_text(val.to_s) if tag
          shown = build_entity('ATTRIB', pairs[start...i])
          texts << shown if shown
        end
        if i < pairs.size && pairs[i][0] == 0 && pairs[i][1] == 'SEQEND'
          i += 1
          i += 1 while i < pairs.size && pairs[i][0] != 0
        end
        [attribs, texts, i]
      end

      def read_old_polyline(data, pairs, i)
        flags = 0
        layer = '0'
        neg = false
        data.each do |c, v|
          flags = v.to_i if c == 70
          layer = v.strip if c == 8
          neg = v.to_f < 0 if c == 230
        end
        pts = []
        bulges = []
        while i < pairs.size && pairs[i][0] == 0 && pairs[i][1] == 'VERTEX'
          i += 1
          x = y = 0.0
          b = 0.0
          vflags = 0
          while i < pairs.size && pairs[i][0] != 0
            c, v = pairs[i]
            x = v.to_f if c == 10
            y = v.to_f if c == 20
            b = v.to_f if c == 42
            vflags = v.to_i if c == 70
            i += 1
          end
          next if (vflags & 16) != 0 # spline frame control point

          pts << [neg ? -x : x, y]
          bulges << b
        end
        if i < pairs.size && pairs[i][0] == 0 && pairs[i][1] == 'SEQEND'
          i += 1
          i += 1 while i < pairs.size && pairs[i][0] != 0
        end
        [{ type: 'POLYLINE', layer: layer, pts: pts, bulges: bulges, closed: (flags & 1) != 0 }, i]
      end

      def build_entity(type, data)
        g = Hash.new { |h, k| h[k] = [] }
        data.each { |c, v| g[c] << v }
        layer = (g[8].first || '0').strip
        neg = g[230].first.to_f < 0
        fx = ->(x) { neg ? -x : x }
        num = ->(c, d = 0.0) { g[c].first ? g[c].first.to_f : d }
        case type
        when 'LINE'
          { type: 'LINE', layer: layer, p: [num.(10), num.(20), num.(11), num.(21)] }
        when 'LWPOLYLINE'
          xs = g[10].map(&:to_f)
          ys = g[20].map(&:to_f)
          bulges = lw_bulges(data)
          pts = xs.zip(ys).map { |x, y| [fx.(x), y.to_f] }
          { type: 'POLYLINE', layer: layer, pts: pts, bulges: bulges, closed: (g[70].first.to_i & 1) != 0 }
        when 'CIRCLE'
          { type: 'CIRCLE', layer: layer, c: [fx.(num.(10)), num.(20)], r: num.(40) }
        when 'ARC'
          a0 = num.(50)
          a1 = num.(51)
          a0, a1 = 180.0 - a1, 180.0 - a0 if neg
          { type: 'ARC', layer: layer, c: [fx.(num.(10)), num.(20)], r: num.(40), a0: a0, a1: a1 }
        when 'TEXT', 'ATTDEF', 'ATTRIB'
          return nil if type == 'ATTDEF' || (type == 'ATTRIB' && g[70].first.to_i.anybits?(1)) # 1: invisible

          { type: 'TEXT', layer: layer, p: [fx.(num.(10)), num.(20)], h: num.(40), rot: num.(50), text: clean_text(g[1].first.to_s) }
        when 'MTEXT'
          raw = g[3].join + g[1].join
          # The turn is an angle or, in the numbers of dimensions, the direction of the line of text.
          { type: 'TEXT', layer: layer, p: [fx.(num.(10)), num.(20)], h: num.(40), rot: g[11].any? ? Math.atan2(num.(21), num.(11)) * 180 / Math::PI : num.(50), text: clean_mtext(raw), middle: g[71].first.to_i == 5 }
        when 'DIMENSION'
          { type: 'DIMENSION', layer: layer, value: g[42].first&.to_f, text: clean_mtext(g[1].first.to_s),
            line: [num.(10), num.(20)], p1: [num.(13), num.(23)], p2: [num.(14), num.(24)],
            kind: g[70].first.to_i & 7, block: g[2].first&.strip }
        when 'INSERT'
          { type: 'INSERT', layer: layer, name: g[2].first.to_s.strip, p: [fx.(num.(10)), num.(20)],
            sx: num.(41, 1.0) * (neg ? -1 : 1), sy: num.(42, 1.0), rot: neg ? -num.(50) : num.(50),
            has_attribs: g[66].first.to_i == 1, attribs: {} }
        when 'HATCH'
          pts = hatch_points(data).map { |x, y| [fx.(x), y] }
          { type: 'HATCH', layer: layer, pattern: g[2].first.to_s.strip, pts: pts }
        when 'SOLID'
          pts = [[10, 20], [11, 21], [12, 22], [13, 23]].map { |cx, cy| [fx.(num.(cx)), num.(cy)] }
          { type: 'POLYLINE', layer: layer, pts: pts.uniq, bulges: [], closed: true }
        end
      end

      # Boundary vertices and edge end points of a HATCH. Skips the elevation point (the first
      # 10/20 pair) and stops at the seed points (group 98), which can lie anywhere.
      def hatch_points(data)
        pts = []
        x = nil
        seen_first = false
        data.each do |c, v|
          break if c == 98

          case c
          when 10, 11 then x = v.to_f
          when 20, 21
            if x
              if c == 20 && !seen_first
                seen_first = true
              else
                pts << [x, v.to_f]
              end
            end
            x = nil
          end
        end
        pts
      end

      def lw_bulges(data)
        bulges = []
        data.each do |c, v|
          if c == 10
            bulges << 0.0
          elsif c == 42 && !bulges.empty?
            bulges[-1] = v.to_f
          end
        end
        bulges
      end

      def decode_unicode(text)
        text.gsub(/\\U\+([0-9A-Fa-f]{4})/) { [Regexp.last_match(1).hex].pack('U') }
            .gsub(/\\M\+[0-9A-Fa-f](\h{4})/) { '?' }
      end

      def nfc(text)
        text.unicode_normalize(:nfc)
      rescue StandardError
        text
      end

      def clean_text(text)
        nfc(decode_unicode(text)).gsub(/%%[cC]/, 'Ø').gsub(/%%[dD]/, '°').gsub(/%%[pP]/, '±').gsub(/%%[uUoO]/, '').strip
      end

      def clean_mtext(text)
        t = decode_unicode(text)
        t = t.gsub(/\\[Pp]/, "\n").gsub(/\\~/, ' ')
        t = t.gsub(/\\[ACcFfHhQqTtWw][^;\\{}]*;/, '')
        t = t.gsub(/\\S([^;]*)[\^#\/]([^;]*);/) { "#{Regexp.last_match(1)}/#{Regexp.last_match(2)}" }
        t = t.gsub(/\\[LlOoKk]/, '').gsub(/[{}]/, '').gsub('\\\\', '\\')
        clean_text(t)
      end

      def finish(doc)
        units = doc[:header]['$INSUNITS'] || 0
        scale, unit_name = UNIT_SCALE[units] || [1.0, "code #{units} (read as mm)"]
        doc[:scale] = scale
        doc[:unit_name] = unit_name
        doc[:block_bbox] = {}
        doc
      end

      # --------------------------------------------------------------- geometry

      def transform_point(pt, ins, base)
        x = (pt[0] - base[0]) * ins[:sx]
        y = (pt[1] - base[1]) * ins[:sy]
        a = ins[:rot] * Math::PI / 180.0
        [ins[:p][0] + x * Math.cos(a) - y * Math.sin(a), ins[:p][1] + x * Math.sin(a) + y * Math.cos(a)]
      end

      # What an insert does to a point of its block, as six numbers, after which outer is done: [a, b, c, d, e, f] with
      # x = a x + b y + c, y = d x + e y + f. nil moves nothing. Worked out once per insert, not once per point.
      def moving(outer, ins, base)
        t = ins[:rot] * Math::PI / 180.0
        a, b = ins[:sx] * Math.cos(t), -ins[:sy] * Math.sin(t)
        d, e = ins[:sx] * Math.sin(t), ins[:sy] * Math.cos(t)
        c, f = ins[:p][0] - a * base[0] - b * base[1], ins[:p][1] - d * base[0] - e * base[1]
        return [a, b, c, d, e, f] unless outer

        oa, ob, oc, od, oe, of = outer
        [oa * a + ob * d, oa * b + ob * e, oa * c + ob * f + oc, od * a + oe * d, od * b + oe * e, od * c + oe * f + of]
      end

      # The step from points of a block to points of the sheet, for what moving gives.
      def mover(m)
        return ->(pt) { pt } unless m

        a, b, c, d, e, f = m
        ->(pt) { x, y = pt; [a * x + b * y + c, d * x + e * y + f] }
      end

      def entity_points(ent)
        case ent[:type]
        when 'LINE' then [ent[:p][0, 2], ent[:p][2, 2]]
        when 'POLYLINE', 'HATCH' then ent[:pts]
        when 'CIRCLE', 'ARC'
          c = ent[:c]
          r = ent[:r]
          [[c[0] - r, c[1] - r], [c[0] + r, c[1] + r]]
        when 'TEXT' then [ent[:p]]
        when 'DIMENSION' then [ent[:line], ent[:p1], ent[:p2]]
        when 'INSERT' then [ent[:p]]
        else []
        end
      end

      def bbox_of(points)
        return nil if points.nil? || points.empty?

        if points.size == 2
          (ax, ay), (bx, by) = points
          return [ax < bx ? ax : bx, ay < by ? ay : by, ax > bx ? ax : bx, ay > by ? ay : by]
        end
        xs = points.map(&:first)
        ys = points.map(&:last)
        [xs.min, ys.min, xs.max, ys.max]
      end

      def merge_bbox(a, b)
        return b unless a
        return a unless b

        [[a[0], b[0]].min, [a[1], b[1]].min, [a[2], b[2]].max, [a[3], b[3]].max]
      end

      # Bounding box of a block definition in block coordinates (before the insert transform).
      def block_bbox(doc, name, depth = 0)
        return doc[:block_bbox][name] if doc[:block_bbox].key?(name)
        return nil if depth > MAX_BLOCK_DEPTH

        block = doc[:blocks][name]
        return nil unless block

        doc[:block_bbox][name] = nil # guards against recursive blocks
        box = nil
        block[:entities].each do |ent|
          next if ent[:type] == 'TEXT' && ent[:text].to_s.empty?

          box = merge_bbox(box, world_bbox(doc, ent, depth + 1))
        end
        doc[:block_bbox][name] = box
      end

      def world_bbox(doc, ent, depth = 0)
        return bbox_of(entity_points(ent)) unless ent[:type] == 'INSERT'

        inner = block_bbox(doc, ent[:name], depth)
        return bbox_of([ent[:p]]) unless inner

        base = doc[:blocks][ent[:name]][:base]
        corners = [[inner[0], inner[1]], [inner[2], inner[1]], [inner[2], inner[3]], [inner[0], inner[3]]]
        bbox_of(corners.map { |pt| transform_point(pt, ent, base) })
      end

      # ---------------------------------------------------------------- results

      def mm(value, scale)
        (value * scale).round(1)
      end

      def mm_pt(pt, scale, origin = [0.0, 0.0])
        [((pt[0] - origin[0]) * scale).round(1), ((pt[1] - origin[1]) * scale).round(1)]
      end

      def mm_box(box, scale, origin = [0.0, 0.0])
        return nil unless box

        mm_pt(box[0, 2], scale, origin) + mm_pt(box[2, 2], scale, origin)
      end

      def summary(doc)
        s = doc[:scale]
        counts = Hash.new { |h, k| h[k] = Hash.new(0) }
        extent = nil
        doc[:entities].each do |ent|
          counts[ent[:layer]][ent[:type].downcase] += 1
          extent = merge_bbox(extent, world_bbox(doc, ent)) unless ent[:type] == 'TEXT' && ent[:text].empty?
        end
        layers = counts.keys.sort.map do |name|
          info = doc[:layers][name]
          entry = { 'name' => name, 'entities' => counts[name] }
          if info
            entry['off'] = true if info[:color].to_i < 0
            entry['frozen'] = true if (info[:flags] & 1) != 0
          end
          entry
        end
        empty_layers = doc[:layers].keys.reject { |n| counts.key?(n) }.sort

        used = Hash.new(0)
        doc[:entities].each { |e| used[e[:name]] += 1 if e[:type] == 'INSERT' }
        blocks = used.sort_by { |_, c| -c }.first(80).map do |name, count|
          box = block_bbox(doc, name)
          size = box ? [mm(box[2] - box[0], s), mm(box[3] - box[1], s)] : nil
          { 'name' => name, 'count' => count, 'size_mm' => size }
        end

        texts = []
        doc[:entities].each do |e|
          if e[:type] == 'TEXT' && !e[:text].empty?
            texts << { 'text' => e[:text][0, 160], 'layer' => e[:layer], 'at_mm' => mm_pt(e[:p], s), 'height_mm' => mm(e[:h], s) }
          elsif e[:type] == 'INSERT' && !e[:attribs].empty?
            vals = e[:attribs].reject { |_, v| v.to_s.empty? }
            next if vals.empty?

            texts << { 'block' => e[:name], 'attributes' => vals, 'layer' => e[:layer], 'at_mm' => mm_pt(e[:p], s) }
          end
        end
        truncated_texts = texts.size > MAX_TEXTS
        texts = texts.sort_by { |t| -(t['height_mm'] || 1e9) }.first(MAX_TEXTS)

        hmin = doc[:header]['$EXTMIN']
        hmax = doc[:header]['$EXTMAX']
        extent = [hmin[0], hmin[1], hmax[0], hmax[1]] if hmin&.size.to_i >= 2 && hmax&.size.to_i >= 2 && hmin[0] < hmax[0]
        dims = doc[:entities].count { |e| e[:type] == 'DIMENSION' }
        {
          'file' => doc[:file],
          'dxf_version' => doc[:header]['$ACADVER'],
          'units' => doc[:unit_name],
          'mm_per_unit' => s,
          'extents_mm' => mm_box(extent, s),
          'entity_count' => doc[:entities].size,
          'dimension_count' => dims,
          'layers' => layers,
          'empty_layers' => empty_layers.first(200),
          'blocks' => blocks,
          'texts' => texts,
          'texts_truncated' => truncated_texts,
          'next_step' => 'For a floor plan call read_drawing with mode "recognize" first: it finds walls, doors, windows, columns and rooms by itself. For other drawings find the plan or section you need from texts (titles and their at_mm), then call read_drawing with mode "extract", a region around it, an origin at a grid intersection and the layers you need. Ask the user which layers mean walls, doors and grid lines when the names are unclear.'
        }
      end

      def validate_region(region)
        return nil if region.nil?

        ok = region.is_a?(Hash) && %w[min_mm max_mm].all? do |k|
          v = region[k]
          v.is_a?(Array) && v.size == 2 && v.all? { |n| n.is_a?(Numeric) && n.finite? }
        end
        raise ArgumentError, 'region needs min_mm [x, y] and max_mm [x, y].' unless ok

        a = region['min_mm']
        b = region['max_mm']
        raise ArgumentError, 'region min_mm must be below and left of max_mm.' unless a[0] < b[0] && a[1] < b[1]

        [a[0], a[1], b[0], b[1]]
      end

      def validate_point(value, label)
        return [0.0, 0.0] if value.nil?

        unless value.is_a?(Array) && value.size == 2 && value.all? { |n| n.is_a?(Numeric) && n.finite? }
          raise ArgumentError, "#{label} must be [x, y] in mm."
        end

        value.map(&:to_f)
      end

      def intersects?(a, b)
        a && a[0] <= b[2] && a[2] >= b[0] && a[1] <= b[3] && a[3] >= b[1]
      end

      def extract(doc, request)
        s = doc[:scale]
        region_mm = validate_region(request['region'])
        region = region_mm&.map { |v| v / s }
        origin = validate_point(request['origin_mm'], 'origin_mm').map { |v| v / s }
        layers = request['layers']
        if layers
          raise ArgumentError, 'layers must be a list of 1–64 layer names.' unless layers.is_a?(Array) && (1..64).cover?(layers.size) && layers.all? { |l| l.is_a?(String) }

          layer_set = layers.to_h { |l| [l.downcase, true] }
        end
        types = request['types'] || ENTITY_TYPES
        unless types.is_a?(Array) && !types.empty? && types.all? { |t| ENTITY_TYPES.include?(t) }
          raise ArgumentError, "types must be a list from: #{ENTITY_TYPES.join(', ')}."
        end

        limit = request['limit'] || DEFAULT_LIMIT
        raise ArgumentError, "limit must be 1–#{MAX_ENTITIES}." unless limit.is_a?(Integer) && (1..MAX_ENTITIES).cover?(limit)

        expand = request['expand_blocks']
        if expand
          raise ArgumentError, 'expand_blocks must be a list of up to 16 block names.' unless expand.is_a?(Array) && expand.size <= 16 && expand.all? { |n| n.is_a?(String) }

          expand = expand.to_h { |n| [n, true] }
        end

        out = []
        matched = 0
        walk = lambda do |ents, xf_chain, from_block|
          ents.each do |ent|
            if ent[:type] == 'INSERT' && expand && expand[ent[:name]] && xf_chain.size < MAX_BLOCK_DEPTH && doc[:blocks][ent[:name]]
              walk.call(doc[:blocks][ent[:name]][:entities], xf_chain + [ent], ent[:name])
              next
            end
            next unless types.include?(ent[:type].downcase)

            layer = ent[:layer] == '0' && from_block ? xf_chain.last[:layer] : ent[:layer]
            next if layer_set && !layer_set[layer.downcase]

            world = xf_chain.reverse.reduce(ent) { |e, ins| transform_entity(e, ins, doc[:blocks][ins[:name]][:base]) }
            box = world_bbox(doc, world)
            next if region && !intersects?(box, region)

            matched += 1
            next if out.size >= limit

            item = format_entity(doc, world, box, s, origin)
            item['layer'] = layer
            item['from_block'] = from_block if from_block
            out << item
          end
        end
        walk.call(doc[:entities], [], nil)

        {
          'file' => doc[:file],
          'units' => doc[:unit_name],
          'origin_mm' => mm_pt(origin, s),
          'region_mm' => region_mm,
          'matched' => matched,
          'returned' => out.size,
          'truncated' => matched > out.size,
          'entities' => out,
          'legend' => 'Coordinates are mm relative to origin_mm. L line p=[x1,y1,x2,y2]; P polyline pts (closed, bulges for arcs); C circle; A arc (degrees CCW); T text; D dimension value_mm with p1/p2 measured points; I block insert with bbox_mm and attributes; H hatch bbox_mm.'
        }
      end

      def transform_entity(ent, ins, base)
        tp = ->(pt) { transform_point(pt, ins, base) }
        e = ent.dup
        scale = Math.sqrt(ins[:sx].abs * ins[:sy].abs)
        case ent[:type]
        when 'LINE' then e[:p] = tp.(ent[:p][0, 2]) + tp.(ent[:p][2, 2])
        when 'POLYLINE', 'HATCH' then e[:pts] = ent[:pts].map(&tp)
        when 'CIRCLE' then e[:c] = tp.(ent[:c]); e[:r] = ent[:r] * scale
        when 'ARC'
          e[:c] = tp.(ent[:c])
          e[:r] = ent[:r] * scale
          e[:a0] = ent[:a0] + ins[:rot]
          e[:a1] = ent[:a1] + ins[:rot]
        when 'TEXT' then e[:p] = tp.(ent[:p]); e[:h] = ent[:h] * ins[:sy].abs; e[:rot] = ent[:rot] + ins[:rot]
        when 'DIMENSION'
          e[:line] = tp.(ent[:line]); e[:p1] = tp.(ent[:p1]); e[:p2] = tp.(ent[:p2])
          e[:value] = ent[:value] * scale if ent[:value]
        when 'INSERT'
          e[:p] = tp.(ent[:p])
          e[:rot] = ent[:rot] + ins[:rot]
          e[:sx] = ent[:sx] * ins[:sx]
          e[:sy] = ent[:sy] * ins[:sy]
        end
        e
      end

      def format_entity(doc, ent, box, s, origin)
        case ent[:type]
        when 'LINE'
          { 't' => 'L', 'p' => mm_pt(ent[:p][0, 2], s, origin) + mm_pt(ent[:p][2, 2], s, origin) }
        when 'POLYLINE'
          pts = ent[:pts].first(MAX_POLY_POINTS).map { |pt| mm_pt(pt, s, origin) }
          item = { 't' => 'P', 'closed' => ent[:closed], 'pts' => pts }
          item['bulges'] = ent[:bulges].first(MAX_POLY_POINTS).map { |b| b.round(4) } if ent[:bulges].any? { |b| b.abs > 1e-9 }
          item['points_truncated'] = true if ent[:pts].size > MAX_POLY_POINTS
          item
        when 'CIRCLE'
          { 't' => 'C', 'c' => mm_pt(ent[:c], s, origin), 'r' => mm(ent[:r], s) }
        when 'ARC'
          { 't' => 'A', 'c' => mm_pt(ent[:c], s, origin), 'r' => mm(ent[:r], s), 'a0' => ent[:a0].round(2), 'a1' => ent[:a1].round(2) }
        when 'TEXT'
          item = { 't' => 'T', 'text' => ent[:text][0, 300], 'p' => mm_pt(ent[:p], s, origin), 'h' => mm(ent[:h], s) }
          item['rot'] = ent[:rot].round(2) unless ent[:rot].zero?
          item
        when 'DIMENSION'
          item = { 't' => 'D', 'p1' => mm_pt(ent[:p1], s, origin), 'p2' => mm_pt(ent[:p2], s, origin), 'line' => mm_pt(ent[:line], s, origin) }
          item['value_mm'] = mm(ent[:value], s) if ent[:value]
          item['text'] = ent[:text] unless ent[:text].to_s.empty?
          item
        when 'INSERT'
          item = { 't' => 'I', 'name' => ent[:name], 'p' => mm_pt(ent[:p], s, origin), 'bbox_mm' => mm_box(box, s, origin) }
          item['rot'] = ent[:rot].round(2) unless ent[:rot].zero?
          item['scale'] = [ent[:sx].round(4), ent[:sy].round(4)] unless ent[:sx] == 1.0 && ent[:sy] == 1.0
          item['attributes'] = ent[:attribs] unless ent[:attribs].nil? || ent[:attribs].empty?
          item
        when 'HATCH'
          { 't' => 'H', 'pattern' => ent[:pattern], 'bbox_mm' => mm_box(box, s, origin) }
        else
          { 't' => '?' }
        end
      end
    end
  end
end
