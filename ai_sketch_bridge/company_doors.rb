require 'json'
require 'digest'
require 'fileutils'

# Doors an office already has as .skp files: a folder on this computer or on the office network,
# shown in the window of the door library. The files are only read, and never sent anywhere. A small
# JSON file in the same folder holds what everyone shares: the opening each file is made for, and
# the saved types. Plain Ruby except for loading and pictures: tests/test_company_doors.rb.
module AISketchBridge
  module CompanyDoors
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TYPE SHAPES SHARED MAX_FILES MAX_SCAN MAX_SECONDS MAX_FACES MAX_DOOR MAX_LOOSE READ_SECONDS MAX_DEPTH WINDOW_NAME DOOR_NAME DOOR_WORDS NOT_DOORS OTHER_FOLDERS].each { |c| remove_const(c) if const_defined?(c, false) }
    TYPE = 'company_file'.freeze
    SHAPES = %w[rectangular half_round low_arch].freeze
    SHARED = 'ai_sketch_doors.json'.freeze
    MAX_FILES = 400
    MAX_SCAN = 5000
    MAX_SECONDS = 4
    MAX_FACES = 40_000
    # One door on its own may have more, as carved ones do; after so many seconds only sizes are read.
    MAX_DOOR = 250_000
    MAX_LOOSE = 5000
    READ_SECONDS = 30
    MAX_DEPTH = 6
    WINDOW_NAME = %r{window|cửa sổ|cua so|vách|vach|(\A|/)w\d|\bcs\b}i.freeze
    DOOR_NAME = %r{door|cửa đi|cua di|(\A|/)d\d}i.freeze

    # What doors, windows and gates are called in a folder that also holds furniture, without accents,
    # in the languages the downloaded ones come in. A gate is "cổng": without accents that
    # is also "công" and "cong" (curved), so it has to come first.
    DOOR_WORDS = %r{
      (?<!in|out)doors?|window|\bcua(?!dra)|\bvach\b|\A\s*cong\b(?!\s(ty|trinh|nghiep|cong|viec|an|suat|tac)\b)|\bgates?\b|partition|louvre|louver|shutter|bifold|casement|
      \bporta(s|o|il)?\b|\A\s*portes?\b(?!\s*(couteaux|manteaux))|\bpuertas?\b|\bventanas?\b|\bjanelas?\b|\bfenetres?\b|\btur(en)?\b|\bfenster|\bfinestr|\bvrata\b|\bdver|\bokno\b|\A\s*(d|s|w|ds|dw)\s?\d{1,3}\b
    }x.freeze
    # What has the word in its name and is something else: fittings, furniture, curtains.
    NOT_DOORS = /cabinet|cupboard|\btu\b|wardrobe|shelf|\bke\b|sofa|seat|\b(?<!with )(handles?|hinges?|locks?)\b|\btay\s?nam|\bban le\b|\bkhoa\b|blinds?\b|curtain|\brem\b|urinal/.freeze
    # Folders of other things: nothing in them is a door, whatever it is called.
    OTHER_FOLDERS = /\b(lamps?|lights?|lighting|den|bep|kitchen|phu kien|cars?|o ?to|xe|vehicles?|ghe|chairs?|cay|trees?)\b/.freeze

    class << self
      # Where this computer keeps its own settings and pictures.
      attr_writer :home

      def home = @home || ROOT

      def folder
        path = (read_json(settings_file) || {})['folder']
        path if path.is_a?(String) && !path.empty?
      end

      def folder=(path)
        remember_setting('folder', path && path.tr('\\', '/'))
      end

      # What this computer keeps about the doors of the office: the folder that is shown, and where the
      # finished samples go.
      def setting(name) = (read_json(settings_file) || {})[name]
      def remember_setting(name, value) = write_json(settings_file, (read_json(settings_file) || {}).merge(name => value).compact)

      # Takes what the user picked or pasted: a folder, or a .skp file in it. Returns the file, relative
      # to the folder, when it was one. The dialogs of Windows show either folders or files, never both.
      def choose(path)
        full = path.to_s.strip.gsub(/\A["']+|["']+\z/, '').strip.tr('\\', '/')
        full = full.sub(%r{(?<=[^/:])/+\z}, '')
        raise ArgumentError, 'Chưa có đường dẫn thư mục.' if full.empty?

        file = File.basename(full) if full =~ /\.skp\z/i && !File.directory?(full)
        at = file ? File.dirname(full) : full
        raise ArgumentError, "Không thấy thư mục #{at}. Kiểm tra lại đường dẫn hoặc ổ mạng." unless File.directory?(at)
        raise ArgumentError, "Không thấy file #{full}." if file && !File.file?(full)

        self.folder = at
        file
      end

      # The folder above, for a library kept as one folder per door. Nil at the top of a drive or share.
      def above
        root = folder or return
        up = File.dirname(root)
        up if up != root && up !~ %r{\A(//[^/]*|\.)\z} && File.directory?(up)
      end

      # The .skp files, folder by folder, those at the top first. more: the folder holds others
      # beyond the limits, so a smaller folder should be chosen. other: nothing says it is a door; left
      # out when nothing says so of any file, and the doors come first where there are too many.
      # others: how many of those the folder holds, also beyond the limits.
      def files
        root = folder
        return { 'files' => [], 'more' => false } unless root
        raise "Không mở được thư mục #{root}. Kiểm tra ổ mạng, hoặc chọn thư mục khác." unless File.directory?(root)

        found = []
        queue = ['']
        stop = Time.now + MAX_SECONDS
        until queue.empty? || found.size > MAX_SCAN || Time.now > stop
          at = queue.shift
          names = children(File.join(root, at))
          dirs, plain = names.partition { |n| File.directory?(File.join(root, at, n)) }
          plain.each { |n| found << (at.empty? ? n : "#{at}/#{n}") if n =~ /\.skp\z/i && !n.start_with?('.') }
          dirs.each { |n| queue << (at.empty? ? n : "#{at}/#{n}") unless n.start_with?('.', '$') }
        end
        known = shared['files']
        doors = found.select { |rel| known.key?(rel) || like_door?(rel) }
        picked = (doors + (found - doors)).first(MAX_FILES).to_h { |rel| [rel, true] }
        others = doors.empty? ? {} : (found - doors).to_h { |rel| [rel, true] }
        # Downloaded doors are often all called the same, each in a folder of its own.
        same = found.map { |rel| File.basename(rel, '.*').downcase }.tally
        rows = found.select { |rel| picked[rel] }.map do |rel|
          name = File.basename(rel, '.*')
          name = "#{File.basename(File.dirname(rel))} / #{name}" if same[name.downcase] > 1 && rel.include?('/')
          { 'file' => rel, 'name' => name, 'group' => rel.include?('/') ? File.dirname(rel) : '' }.merge(info(rel, known) || {}).merge(others[rel] ? { 'other' => true } : {})
        end
        { 'files' => rows, 'others' => others.size, 'more' => (doors.empty? ? found : doors).size > MAX_FILES || !queue.empty? }
      end

      # Whether a file is called a door, or lies in a folder of doors.
      def like_door?(rel)
        above = folder.to_s.split('/').last(2)
        *folders, name = rel.sub(/\.skp\z/i, '').split('/').map { |part| plain(part) }
        return false if folders.any? { |part| part.match?(OTHER_FOLDERS) || part.match?(NOT_DOORS) }

        [*folders, name, *above.map { |part| plain(part) }].any? do |name|
          name.match?(DOOR_WORDS) && !name.match?(NOT_DOORS)
        end
      end

      # The full path of a file of the folder; nothing outside of it.
      def path(rel)
        return DoorSamples.path(rel) if rel.is_a?(String) && rel.start_with?(DoorSamples::HERE)

        root = folder or raise 'Chưa chọn thư mục cửa của công ty.'
        ok = rel.is_a?(String) && rel =~ /\.skp\z/i && !rel.start_with?('/', '\\') && rel !~ /\A[a-z]:/i && !rel.split(%r{[/\\]}).include?('..')
        raise ArgumentError, 'The file must be a .skp inside the company door folder.' unless ok

        full = File.join(root, rel)
        raise "Không thấy file #{rel} trong thư mục cửa của công ty." unless File.file?(full)

        full
      end

      # What someone in the office set for this file: the opening it is made for and what it is.
      def info(rel, known = shared['files'])
        row = known[rel]
        return unless row.is_a?(Hash) && size?(row['width_mm']) && size?(row['height_mm']) && %w[door window].include?(row['kind'])

        { 'shape' => 'rectangular' }.merge(row.slice('width_mm', 'height_mm', 'kind')).merge(row.slice('shape').select { |_, v| SHAPES.include?(v) })
      end

      def remember(rel, width, height, kind, shape = 'rectangular')
        raise ArgumentError, 'Rộng và cao của mẫu phải từ 100 đến 12000 mm.' unless size?(width) && size?(height)
        raise ArgumentError, 'kind must be door or window.' unless %w[door window].include?(kind)

        raise ArgumentError, "shape must be #{SHAPES.join(', ')}." unless SHAPES.include?(shape)

        all = shared
        all['files'][rel] = { 'width_mm' => width, 'height_mm' => height, 'kind' => kind, 'shape' => shape }
        write_json(shared_file, all)
      end

      # Without an answer from the office: the size of the frame in the file, and door or window by its
      # name. A name that says both, or neither, is settled by the height.
      def guess(rel, bounds)
        width, height = facing(bounds).values_at(:width, :height)
        raise ArgumentError, "File này quá nhỏ (#{width.round} × #{height.round} mm), có thể sai đơn vị khi nhập. Mở file, phóng lên đúng cỡ rồi lưu lại." if [width, height].max < 200 && [width, height].min > 5

        window = guess_kind(rel, height) == 'window'
        # A door stands on the floor with all it has, also when its trims go round below.
        height = bounds[:max][2] - bounds[:foot] if !window && bounds[:foot]
        raise ArgumentError, 'File này không có khối đứng nào, có thể là bản vẽ 2D. Chọn file khác.' if width < 100 || height < 100
        known = like_door?(rel)
        raise ArgumentError, 'Không thấy khung cửa trong file này, có thể không phải cửa. Nếu đúng là cửa, nhập cỡ ô tường của mẫu ở trên rồi dùng.' if !known && (bounds[:whole] || odd(bounds))

        { 'width_mm' => width.round, 'height_mm' => height.round, 'kind' => window ? 'window' : 'door', 'shape' => 'rectangular',
          'measured' => bounds[:whole] ? 'whole' : 'frame', 'odd' => odd(bounds) || (known ? nil : 'Tên file không cho biết đây là cửa, xem lại trước khi dùng.') }.compact
      end

      def guess_kind(rel, height)
        # The name of the file says more than the folders it lies in.
        said = [File.basename(rel), rel].map do |name|
          name = name.unicode_normalize(:nfc)
          [name.match?(WINDOW_NAME), name.match?(DOOR_NAME)]
        end
        window, door = said.find(&:any?) || [false, false]
        window = height < 1800 if window == door
        window ? 'window' : 'door'
      end

      # What looks wrong about a file, before it goes into a wall. Nil when nothing does.
      def odd(bounds)
        size = facing(bounds)
        width, height, depth = [size[:width], size[:height], size[:depth]].map(&:round)
        if height < 600 && [width, depth].min > height then lying_message(height)
        elsif height > 6000 then "File này cao #{height} mm, có thể sai tỷ lệ hoặc gồm nhiều phần. Kiểm lại file trước khi dùng."
        elsif width > (bounds[:whole] ? 5000 : 8000) then "File này rộng #{width} mm, có thể gồm cả hàng rào hoặc nhiều mẫu đặt cạnh nhau. Nên tách riêng từng cửa."
        elsif bounds[:whole] && depth > 400 then "File này sâu #{depth} mm, cánh mở hoặc phần góc sẽ chìa ra ngoài tường."
        end
      end

      # Whether a door was drawn flat on the floor. Which end is its head is for a person to say.
      def lying?(low, high)
        x, y, z = low.zip(high).map { |a, b| b - a }
        z.between?(20, 700) && [x, y].min >= 700 && [x, y].min > z * 1.5
      end

      def lying_message(height) = "File này có vẻ vẽ nằm trên sàn (chỉ cao #{height.round} mm). Mở file, dựng đứng cửa lên rồi lưu lại."

      def presets
        folder ? shared['presets'] : []
      end

      def presets=(list)
        write_json(shared_file, shared.merge('presets' => list))
      end

      def read_json(file)
        File.file?(file) ? JSON.parse(File.read(file, encoding: 'UTF-8')) : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def write_json(file, value)
        FileUtils.mkdir_p(File.dirname(file))
        part = "#{file}.#{Process.pid}.part"
        File.write(part, JSON.pretty_generate(value), encoding: 'UTF-8')
        File.rename(part, file)
      rescue SystemCallError => e
        File.delete(part) if part && File.file?(part)
        raise "Không ghi được #{file}: #{e.message}"
      end

      # The options a company file has in the spec of its unit.
      def options(spec)
        o = spec['options'] || {}
        own = o['own_mm']
        raise ArgumentError, 'A company file needs options.file and options.own_mm [width, height].' unless o['file'].is_a?(String) && own.is_a?(Array) && own.size == 2 && own.all? { |v| size?(v) }

        piece = o['piece_mm']
        raise ArgumentError, 'options.piece_mm must be [left, front, right, back] in mm, and may add [bottom, top].' unless piece.nil? || (piece.is_a?(Array) && [4, 6].include?(piece.size) && piece.all? { |v| v.is_a?(Numeric) && v.finite? })

        { file: o['file'], own: own, kind: o['kind'] == 'window' ? 'window' : 'door', piece: piece }
      end

      # How a file lies: its long side is the width, and it is seen from its front (-y), or from +x
      # when it was drawn along y. bounds: { min: [x, y, z], max: [x, y, z] } in mm.
      def facing(bounds)
        size = bounds[:max].zip(bounds[:min]).map { |a, b| a - b }
        turned = size[1] > size[0]
        { turned: turned, width: turned ? size[1] : size[0], depth: turned ? size[0] : size[1], height: size[2] }
      end

      # The box of the frame alone, which is the opening the file is made for. Leaves that stand open,
      # symbols on the floor and trims on the wall all make the file larger than that. faces: the corners
      # of every face, [[x, y, z], ...] in mm. Nil when no frame can be told from the rest.
      #
      # The head of a frame tells the most: it runs along the wall, and no open leaf reaches up to it.
      def frame(faces)
        upright = faces.reject { |f| flat?(f) }
        return if upright.empty?

        low, top = upright.flatten(1).map { |p| p[2] }.minmax
        bands = [10, 30, 60, 120].map { |b| faces.flatten(1).select { |p| p[2] >= top - b } }
        along = nil
        head = bands.first(3).find do |points|
          wide = [0, 1].map { |i| spread(points, i) }
          along = wide[1] > wide[0] ? 1 : 0
          wide[along] >= 300 && wide[along] >= wide[1 - along] * 3
        end
        # The top of a small arch says little: then a file that is clearly wider than deep is one frame.
        around = upright.flatten(1)
        along = spread(around, 1) > spread(around, 0) ? 1 : 0 unless head
        return unless head || spread(around, along) >= spread(around, 1 - along) * 3

        across = 1 - along
        # An arch gets wider further down: then all of the file counts.
        flat = head && spread(head, along) >= [spread(bands[bands.index(head) + 1], along) * 0.9, spread(around, along) * 0.45].max
        from, to = (flat ? head : around).map { |p| p[along] }.minmax
        depth = head_depth(faces, along, from, to, top) || (head || around).map { |p| p[across] }.minmax
        trim = flat ? trim_width(faces, along, (from + to) / 2, depth.sum / 2, top) : 0
        # What reaches over the frame at the top does so at the sides as well, unless a side shows otherwise.
        left, right = [[from, 1], [to, -1]].map { |edge, way| side_trim(upright, along, edge, way, depth.sum / 2, (top - low) * 0.3) || trim }
        trim = [left, right].min unless flat
        left = right = trim = 0 if to - from - left - right < 300

        # A window has them below as well. A narrower gap there is only the air under a leaf.
        below = trim.zero? ? 0 : trim_width(faces.map { |f| f.map { |x, y, z| [x, y, -z] } }, along, (from + to) / 2, depth.sum / 2, -low)
        below = 0 unless below.between?([20, trim * 0.5].max, trim * 2)

        box = { min: [0.0, 0.0, low + below], max: [0.0, 0.0, top - trim], foot: low }
        box[:min][along], box[:max][along] = from + left, to - right
        box[:min][across], box[:max][across] = depth
        box if facing(box)[:turned] == (along == 1)
      end

      # The matrix (16 numbers, column by column, mm) that puts the file into the frame of a unit: left
      # jamb on the outer face at the origin, x along the wall, y into it. own: the opening the file is
      # made for; trims may reach over it on both sides. The depth stays, in the middle of the wall.
      def matrix(bounds, own, spec, kind)
        sx = spec['width_mm'] / own[0].to_f
        sz = spec['height_mm'] / own[1].to_f
        x, y, z = facing(bounds)[:turned] ? [[0, -1, 0], [sx, 0, 0], [0, 0, sz]] : [[sx, 0, 0], [0, 1, 0], [0, 0, sz]]
        from = bounds[:min].zip(bounds[:max]).map { |a, b| (a + b) / 2.0 }
        to = [spec['width_mm'] / 2.0, spec['wall_mm'] / 2.0, spec['height_mm'] / 2.0]
        # A door stands on the floor; the trim of a window goes round all four sides.
        from[2], to[2] = bounds[:foot] || bounds[:min][2], 0.0 if kind == 'door'
        at = (0..2).map { |i| to[i] - x[i] * from[0] - y[i] * from[1] - z[i] * from[2] }
        [*x, 0, *y, 0, *z, 0, *at, 1].map(&:to_f)
      end

      def picture_file(full)
        File.join(home, 'door_pictures', "#{Digest::SHA256.hexdigest("#{full}|#{File.mtime(full).to_i}")[0, 32]}.png")
      end

      # The preview stored in the .skp, kept on this computer. Nil when the file has none.
      def picture(rel)
        full = path(rel)
        out = picture_file(full)
        return out if File.file?(out)

        FileUtils.mkdir_p(File.dirname(out))
        Sketchup.save_thumbnail(full, out) && File.file?(out) ? out : nil
      end

      def load(model, rel)
        full = path(rel)
        begin
          definition = Sketchup.version.to_i >= 21 ? model.definitions.load(full, allow_newer: true) : model.definitions.load(full)
        rescue IOError, ArgumentError => e
          raise "SketchUp không đọc được file #{rel}: #{e.message}"
        end
        definition or raise "SketchUp không đọc được file #{rel}."
      end

      # The frame in the file, or all of it when there is no telling.
      def bounds(definition, found = faces(definition))
        box = definition.bounds
        raise 'File này trống.' if box.empty?

        low, high = [box.min, box.max].map { |p| [p.x, p.y, p.z].map(&:to_mm) }
        raise lying_message(high[2] - low[2]) if lying?(low, high)

        found = found && frame(found.map { |f| f[:loops][0] })
        return found if found

        { min: low, max: high, whole: true }
      end

      # What is in a file, read by loading it and taking it out again: a row for every door in it, the upper
      # ones first, from left to right.
      def study(model, rel, types)
        model.start_operation('Measure door file', true)
        begin
          definition = load(model, rel)
          all = faces(definition)
          run = run?(definition, rel)
          doors = all ? read([all], rel, types, run) : []
          # Its groups may tell more doors than the gaps between them.
          parts = groups(definition)
          parts = chunks(definition) if parts.nil? && all.nil?
          doors = read(in_turn(parts), rel, types, run) if parts && (all.nil? || parts.count { |part| part.is_a?(Hash) } > doors.size)
          # Signs and scraps next to the doors.
          high = doors.map { |d| d['height_mm'] }.max
          doors = doors.reject { |d| d['height_mm'] < high * 0.5 }
          doors = [alone(rel, bounds(definition, all))] if doors.empty?
          known = info(rel) if doors.size == 1
          doors[0].merge!(known.slice('width_mm', 'height_mm', 'kind'), 'opening_shape' => known['shape']) if known
          doors.first(DoorReader::MAX_PIECES).sort_by { |d| d['piece_mm'] ? [-(d['piece_mm'][4] / DoorReader::TIER).round, d['piece_mm'][0]] : [0, 0] }
        ensure
          model.abort_operation
        end
      end

      # The doors with few faces first: should the time run out, only the heaviest go without a picture.
      def in_turn(parts)
        count = counter
        parts.sort_by { |part| part.is_a?(Hash) ? part[:nodes].sum { |e, *| count_of(e, count) } : part.size }
      end

      # How many faces a group has with all that is in it.
      def counter = Hash.new { |h, d| h[d] = d.entities.sum { |e| count_of(e, h) } }
      def count_of(entity, count) = entity.is_a?(Sketchup::Face) ? 1 : entity.respond_to?(:definition) ? count[entity.definition] : 0

      # The doors in some parts of a file: faces, or the box of one door with what is in it.
      def read(parts, rel, types, run)
        stop = Time.now + READ_SECONDS
        parts.flat_map do |part|
          single = part.is_a?(Hash)
          part = Time.now < stop && collect(part[:nodes], MAX_DOOR) || part if single
          next [heavy(part, rel)].compact if part.is_a?(Hash)

          DoorReader.read(part, rel, types, run, single: single) do |row, *front|
            row['faces'] = front[0].size if front[0].size > MAX_FACES
            row['picture'] = draw(rel, row, *front)
          end
        end
      end

      # A file with a group for every door, whatever else is around those groups. Nil for any other.
      def groups(definition)
        level = nodes(definition.entities, Geom::Transformation.new, nil)
        MAX_DEPTH.times { level = open_node(level[0]) if level.size == 1 && !loose?(level[0]) }
        doors, left = DoorReader.stands(level) { |n| loose?(n) ? [n] : open_node(n) }
        doors && [*doors.map { |list| boxed(list) }, *(left.empty? ? [] : [collect(left.map { |n| n[:node] })].compact)]
      end

      # The faces of a file that is too large to be read in one go, door by door: its groups are told apart
      # by their boxes, and opened as far as it takes. What stays too large comes as its box and nodes.
      def chunks(definition)
        count = counter
        out = []
        queue = [[nodes(definition.entities, Geom::Transformation.new, nil), 0]]
        until queue.empty?
          found, depth = queue.shift
          DoorReader.split(found).each do |part|
            size = part.sum { |n| count_of(n[:node][0], count) }
            if size <= MAX_FACES
              out << collect(part.map { |n| n[:node] })
            elsif depth < MAX_DEPTH && part.any? { |n| n[:node][0].respond_to?(:definition) }
              queue << [part.flat_map { |n| open_node(n) }, depth + 1]
            else
              out << boxed(part)
            end
          end
        end
        out.reject { |part| part.is_a?(Array) && part.empty? }
      end

      # A file in which no door was found on its own: all of it, or the reason why it is none.
      def alone(rel, box)
        size = guess(rel, box)
        size.merge('opening_shape' => size.delete('shape'), 'leaves' => 1, 'glass' => 0, 'options' => {})
      end

      # What can be said of a door that has too many faces to be read: its size.
      def heavy(box, rel)
        size = facing(box)
        return unless size[:width].between?(300, 12_000) && size[:height].between?(DoorReader::TIER, 6000)

        { 'width_mm' => size[:width].round, 'height_mm' => size[:height].round, 'depth_mm' => size[:depth].round, 'kind' => guess_kind(rel, size[:height]), 'leaves' => 1, 'glass' => 0,
          'opening_shape' => 'rectangular', 'measured' => 'whole', 'heavy' => true, 'options' => {},
          'piece_mm' => [*box[:min].first(2), *box[:max].first(2), box[:min][2], box[:max][2]].map { |v| v.round(1) } }
      end

      # Whether a file was drawn with Profile Builder: a row of any length, whose sizes mean nothing.
      def run?(definition, rel)
        return true if plain("#{folder}/#{rel}").include?('profile builder')

        definition.entities.any? { |e| [e, *(e.respond_to?(:definition) ? [e.definition] : [])].any? { |x| x.attribute_dictionaries.to_a.any? { |d| d.name =~ /profile.?builder/i } } }
      end

      # One door out of a file that holds several: a copy without the others. piece: where it lies in the
      # file, [left, front, right, back, bottom, top] in mm.
      def piece(model, source, piece)
        copy = model.definitions.add("#{source.name} 1")
        copy.entities.add_instance(source, Geom::Transformation.new).explode
        prune(copy.entities, Geom::Transformation.new, piece) if piece
        raise 'Không tách được cửa này khỏi file.' if copy.bounds.empty?

        copy
      end

      # Leaves a door as it stands in a building: without what is hidden, notes, and the lines of a plan
      # drawn on the floor, and without tags of its own, so it follows the tag of the unit.
      def clean(model, definition)
        floor = definition.bounds.min.z.to_mm + 5
        seen = {}
        queue = [[definition, Geom::Transformation.new]]
        until queue.empty?
          found, at = queue.pop
          next if seen[found]

          seen[found] = true
          gone, rest = found.entities.to_a.partition { |e| litter?(e, at, floor) }
          gone.each { |e| e.locked = false if e.respond_to?(:locked=) }
          found.entities.erase_entities(gone.select(&:valid?)) unless gone.empty?
          rest.select(&:valid?).each do |e|
            e.layer = model.layers[0] unless e.layer == model.layers[0]
            queue << [e.definition, at * e.transformation] if e.respond_to?(:definition)
          end
        end
      end

      # Without accents, and with the signs that stand for spaces in names as spaces.
      def plain(name)
        name.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').tr('đĐ', 'dD').downcase.gsub(/[+_.-]+/, ' ')
      end

      # The visible faces of a file for the reader, in mm. Nil for a file with too many to go through.
      def faces(definition, most = MAX_FACES)
        identity = Geom::Transformation.new
        collect(definition.entities.map { |e| [e, identity, nil] }, most)
      end

      private

      # Some groups and faces with the box around them all.
      def boxed(list)
        corners = list.flat_map { |n| n[:loops][0] }
        low, high = (0..2).map { |i| corners.map { |p| p[i] }.minmax }.transpose
        { min: low, max: high, whole: true, nodes: list.map { |n| n[:node] } }
      end

      # rows: [entity, transformation of what holds it, material it takes over].
      def collect(rows, most = MAX_FACES)
        out = []
        queue = rows.dup
        looks = Hash.new { |h, m| h[m] = look_of(m) }
        until queue.empty?
          e, at, painted = queue.pop
          next if unseen?(e)

          if e.is_a?(Sketchup::Face)
            return nil if out.size >= most

            loops = [e.outer_loop, *(e.loops - [e.outer_loop])].map { |l| l.vertices.map { |v| v.position.transform(at).to_a.map(&:to_mm) } }
            out << { loops: loops }.merge(looks[e.material || painted || e.back_material])
          elsif e.respond_to?(:definition)
            inner = at * e.transformation
            e.definition.entities.each { |k| queue << [k, inner, e.material || painted] }
          end
        end
        out
      end

      def litter?(entity, at, floor)
        case entity
        when Sketchup::Face then unseen?(entity)
        when Sketchup::Edge then entity.faces.empty? && extents(entity, at)[2][1] < floor
        else !entity.respond_to?(:definition) || entity.is_a?(Sketchup::Image) || unseen?(entity)
        end
      end

      def unseen?(entity) = entity.hidden? || (entity.layer && !entity.layer.visible?)

      # Faces and groups as their boxes, in the form the reader cuts: { loops: [[low, high]], node: }.
      def nodes(entities, at, painted)
        entities.filter_map do |e|
          next if unseen?(e) || !(e.is_a?(Sketchup::Face) || e.respond_to?(:definition))

          { loops: [extents(e, at).transpose], node: [e, at, painted], face: e.is_a?(Sketchup::Face) }
        end
      end

      # A group with so many faces of its own that it is one modelled lump.
      def loose?(node) = node[:node][0].respond_to?(:definition) && node[:node][0].definition.entities.size > MAX_LOOSE

      def open_node(node)
        e, at, painted = node[:node]
        e.respond_to?(:definition) ? nodes(e.definition.entities, at * e.transformation, e.material || painted) : [node]
      end

      # Writes the picture of one door of a file. Nil when it cannot be drawn: then it is shown by its size.
      def draw(rel, row, faces, width, height)
        out = picture_file(path(rel)).sub(/\.png\z/, "-#{Digest::SHA256.hexdigest(row['piece_mm'].inspect)[0, 8]}.png")
        unless File.file?(out)
          FileUtils.mkdir_p(File.dirname(out))
          File.binwrite(out, AISketchBridge.png_bytes(*DoorReader.picture(faces, width, height)))
        end
        out
      rescue SystemCallError
        nil
      end

      # Takes out what lies beside the piece. A group that reaches over it is taken apart in turn.
      def prune(entities, at, piece)
        left, front, right, back, bottom, top = piece
        bounds = [[left, right], [front, back], *(top ? [[bottom, top]] : [])]
        out, over = entities.to_a.partition { |e| extents(e, at).zip(bounds).any? { |(a, b), (c, d)| d && (b < c - 1 || a > d + 1) } }
        over.each do |e|
          next unless e.respond_to?(:definition)
          next if extents(e, at).zip(bounds).all? { |(a, b), (c, d)| d.nil? || (a > c - 20 && b < d + 20) }

          e.make_unique
          prune(e.definition.entities, at * e.transformation, piece)
        end
        entities.erase_entities(out.select(&:valid?)) unless out.empty?
      end

      # From where to where an entity goes along x, y and z of the file, in mm.
      def extents(entity, at)
        box = entity.respond_to?(:definition) ? entity.definition.bounds : entity.bounds
        at *= entity.transformation if entity.respond_to?(:definition)
        corners = Array.new(8) { |i| box.corner(i).transform(at) }
        [corners.map { |p| p.x.to_mm }.minmax, corners.map { |p| p.y.to_mm }.minmax, corners.map { |p| p.z.to_mm }.minmax]
      end

      def look_of(material)
        return { glass: false, look: nil, rgb: nil } unless material

        color = material.color
        { glass: material.alpha < 0.9 || plain(material.display_name).match?(/glass|\bkinh\b|glazing/), look: material.display_name, rgb: [color.red, color.green, color.blue] }
      end

      def flat?(face) = face.map { |p| p[2] }.minmax.then { |a, b| b - a < 1 }
      def spread(points, axis) = points.map { |p| p[axis] }.minmax.then { |a, b| b - a }

      # From front to back, how deep the head is: cut at a few places, the shallowest one counts, since
      # a leaf that stands half open may cross the others.
      def head_depth(faces, along, from, to, top)
        cuts = [0.1, 0.3, 0.5, 0.7, 0.9].filter_map do |share|
          at = from + (to - from) * share
          depths = faces.flat_map do |face|
            face.each_with_index.filter_map do |a, i|
              b = face[i - 1]
              next if (a[along] < at) == (b[along] < at)

              t = (at - a[along]) / (b[along] - a[along])
              a[1 - along] + t * (b[1 - along] - a[1 - along]) if a[2] + t * (b[2] - a[2]) >= top - 150
            end
          end
          depths.minmax unless depths.empty?
        end
        cuts.reject { |a, b| b - a < 10 }.min_by { |a, b| b - a }
      end

      # How far the trims reach over the frame: they lie before and behind the wall, so over the middle
      # of its depth the first thing met from above is the frame itself. 0 without trims.
      def trim_width(faces, along, middle, depth, top)
        lying = faces.select { |f| flat?(f) && f[0][2] >= top - 200 }
        return 0 unless lying.any? { |f| f[0][2] >= top - 1 }

        met = lying.select { |f| inside?(f, along, middle, depth) }.map { |f| f[0][2] }.max
        met && top - met > 5 ? top - met : 0
      end

      # The same from a side: the outermost high face that goes through the middle of the depth. Nil without one.
      def side_trim(upright, along, edge, way, depth, high)
        sides = upright.select { |f| spread(f, along) < 1 && spread(f, 2) >= high && f.map { |p| p[1 - along] }.minmax.then { |a, b| a < depth && b > depth } }
        met = sides.map { |f| (f[0][along] - edge) * way }.min
        met && met <= 200 ? (met > 5 ? met : 0) : nil
      end

      # Whether a lying face covers a point: u along the wall, v across it.
      def inside?(face, along, u, v)
        face.each_with_index.count do |a, i|
          b = face[i - 1]
          au, av, bu, bv = a[along], a[1 - along], b[along], b[1 - along]
          (av > v) != (bv > v) && u < au + (v - av) * (bu - au) / (bv - av)
        end.odd?
      end

      def size?(value) = value.is_a?(Numeric) && value.finite? && value.between?(100, 12_000)
      def settings_file = File.join(home, 'door_folder.json')

      def shared_file
        File.join(folder || raise('Chưa chọn thư mục cửa của công ty.'), SHARED)
      end

      def shared
        data = folder && read_json(shared_file)
        data = {} unless data.is_a?(Hash)
        list = data['presets'].is_a?(Array) ? data['presets'].select { |p| p.is_a?(Hash) && p['name'].is_a?(String) && p['type'].is_a?(String) } : []
        data.merge('files' => data['files'].is_a?(Hash) ? data['files'] : {}, 'presets' => list)
      end

      def children(dir)
        Dir.children(dir, encoding: 'UTF-8').sort_by(&:downcase)
      rescue SystemCallError
        []
      end
    end
  end

  # Definitions that came with a file and are not used, such as the other doors in it.
  def self.drop_unused(model, keep)
    known = keep.to_h { |d| [d, true] }
    loop do
      unused = model.definitions.to_a.reject { |d| known[d] || d.image? || d.count_instances.positive? }
      break if unused.empty?

      unused.each { |d| model.definitions.remove(d) }
    end
  end

  # A unit made of a company file: one component around it, with the spec every unit remembers, so
  # it is found, counted, changed and undone like the others.
  def self.build_company_door(model, spec, map, kept = nil)
    file, own, kind, piece = CompanyDoors.options(spec).values_at(:file, :own, :kind, :piece)
    tag = kind == 'window' ? 'A-WINDOW' : 'A-DOOR'
    code = door_code(model, spec, tag, kept)
    before = model.definitions.to_a if piece
    source = CompanyDoors.load(model, file)
    raise "File #{file} là cửa dựng bằng thư viện: chọn loại đó trong danh mục." if door_record(source)

    source = CompanyDoors.piece(model, source, piece) if piece
    definition = model.definitions.add("#{code} #{File.basename(file, '.*')} #{DoorLibrary.size_text(spec)}")
    m = CompanyDoors.matrix(CompanyDoors.bounds(source), own, spec, kind)
    m[12, 3] = m[12, 3].map { |v| v.mm.to_f }
    part = definition.entities.add_instance(source, Geom::Transformation.new(m))
    part.name = "#{code}_#{File.basename(file, '.*')}"
    apply_tag(model, part, map[tag] || tag)
    drop_unused(model, before + [definition]) if piece
    remember_door(definition, spec, code, tag)
  end
end
