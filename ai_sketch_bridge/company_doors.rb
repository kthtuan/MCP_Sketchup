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
    %i[TYPE SHAPES SHARED MAX_FILES MAX_SECONDS WINDOW_NAME].each { |c| remove_const(c) if const_defined?(c, false) }
    TYPE = 'company_file'.freeze
    SHAPES = %w[rectangular half_round low_arch].freeze
    SHARED = 'ai_sketch_doors.json'.freeze
    MAX_FILES = 400
    MAX_SECONDS = 4
    WINDOW_NAME = %r{window|cửa sổ|cua so|vách|vach|(\A|/)w\d|\bcs\b}i.freeze

    class << self
      # Where this computer keeps its own settings and pictures.
      attr_writer :home

      def home = @home || ROOT

      def folder
        path = (read_json(settings_file) || {})['folder']
        path if path.is_a?(String) && !path.empty?
      end

      def folder=(path)
        write_json(settings_file, { 'folder' => path && path.tr('\\', '/') })
      end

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
      # beyond the limits, so a smaller folder should be chosen.
      def files
        root = folder
        return { 'files' => [], 'more' => false } unless root
        raise "Không mở được thư mục #{root}. Kiểm tra ổ mạng, hoặc chọn thư mục khác." unless File.directory?(root)

        found = []
        queue = ['']
        stop = Time.now + MAX_SECONDS
        until queue.empty? || found.size > MAX_FILES || Time.now > stop
          at = queue.shift
          names = children(File.join(root, at))
          dirs, plain = names.partition { |n| File.directory?(File.join(root, at, n)) }
          plain.each { |n| found << (at.empty? ? n : "#{at}/#{n}") if n =~ /\.skp\z/i }
          dirs.each { |n| queue << (at.empty? ? n : "#{at}/#{n}") unless n.start_with?('.', '$') }
        end
        known = shared['files']
        found = found.first(MAX_FILES + 1)
        # Downloaded doors are often all called the same, each in a folder of its own.
        same = found.map { |rel| File.basename(rel, '.*').downcase }.tally
        rows = found.first(MAX_FILES).map do |rel|
          name = File.basename(rel, '.*')
          name = "#{File.basename(File.dirname(rel))} / #{name}" if same[name.downcase] > 1 && rel.include?('/')
          { 'file' => rel, 'name' => name, 'group' => rel.include?('/') ? File.dirname(rel) : '' }.merge(info(rel, known) || {})
        end
        { 'files' => rows, 'more' => found.size > MAX_FILES || !queue.empty? }
      end

      # The full path of a file of the folder; nothing outside of it.
      def path(rel)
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

      # Without an answer from the office: the size of the file itself, and door or window by its name.
      def guess(rel, bounds)
        width, height = facing(bounds).values_at(:width, :height)
        { 'width_mm' => width.round, 'height_mm' => height.round, 'kind' => rel.unicode_normalize(:nfc) =~ WINDOW_NAME ? 'window' : 'door', 'shape' => 'rectangular' }
      end

      def presets
        folder ? shared['presets'] : []
      end

      def presets=(list)
        write_json(shared_file, shared.merge('presets' => list))
      end

      # The options a company file has in the spec of its unit.
      def options(spec)
        o = spec['options'] || {}
        own = o['own_mm']
        raise ArgumentError, 'A company file needs options.file and options.own_mm [width, height].' unless o['file'].is_a?(String) && own.is_a?(Array) && own.size == 2 && own.all? { |v| size?(v) }

        { file: o['file'], own: own, kind: o['kind'] == 'window' ? 'window' : 'door' }
      end

      # How a file lies: its long side is the width, and it is seen from its front (-y), or from +x
      # when it was drawn along y. bounds: { min: [x, y, z], max: [x, y, z] } in mm.
      def facing(bounds)
        size = bounds[:max].zip(bounds[:min]).map { |a, b| a - b }
        turned = size[1] > size[0]
        { turned: turned, width: turned ? size[1] : size[0], height: size[2] }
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
        from[2], to[2] = bounds[:min][2], 0.0 if kind == 'door'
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

      def bounds(definition)
        box = definition.bounds
        raise 'File này trống.' if box.empty?

        { min: [box.min.x, box.min.y, box.min.z].map(&:to_mm), max: [box.max.x, box.max.y, box.max.z].map(&:to_mm) }
      end

      # The size of a file, read by loading it and taking it out again.
      def measure(model, rel)
        model.start_operation('Measure door file', true)
        begin
          bounds(load(model, rel))
        ensure
          model.abort_operation
        end
      end

      private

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
    end
  end

  # A unit made of a company file: one component around it, with the spec every unit remembers, so
  # it is found, counted, changed and undone like the others.
  def self.build_company_door(model, spec, map, kept = nil)
    file, own, kind = CompanyDoors.options(spec).values_at(:file, :own, :kind)
    tag = kind == 'window' ? 'A-WINDOW' : 'A-DOOR'
    code = door_code(model, spec, tag, kept)
    source = CompanyDoors.load(model, file)
    raise "File #{file} là cửa dựng bằng thư viện: chọn loại đó trong danh mục." if door_record(source)

    definition = model.definitions.add("#{code} #{File.basename(file, '.*')} #{DoorLibrary.size_text(spec)}")
    m = CompanyDoors.matrix(CompanyDoors.bounds(source), own, spec, kind)
    m[12, 3] = m[12, 3].map { |v| v.mm.to_f }
    part = definition.entities.add_instance(source, Geom::Transformation.new(m))
    part.name = "#{code}_#{File.basename(file, '.*')}"
    apply_tag(model, part, map[tag] || tag)
    remember_door(definition, spec, code, tag)
  end
end
