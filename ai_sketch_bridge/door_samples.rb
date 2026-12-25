require 'json'
require 'fileutils'

# The doors of an office that are ready to use. A door of a .skp becomes one in two ways: rebuilt with
# a type of the library, or kept as it is drawn, cut out of its file, cleaned and saved on its own. The
# plugin does it alone, or an AI app looks at the pictures of the doors that wait and decides.
# The original files are only read. Plain Ruby except for cutting: tests/test_door_samples.rb.
module AISketchBridge
  module DoorSamples
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[HERE LIST WAITING MAX_SAMPLES MAX_WAITING HOWS].each { |c| remove_const(c) if const_defined?(c, false) }
    # A file of this folder in the options of a door, as opposed to one of the folder that is shown.
    HERE = '~/'.freeze
    LIST = 'ai_sketch_doors.json'.freeze
    WAITING = 'cho-ai'.freeze
    MAX_SAMPLES = 500
    MAX_WAITING = 60
    HOWS = %w[standard keep].freeze

    class << self
      # On this computer, or a folder of the office network that was chosen.
      def folder = CompanyDoors.setting('samples') || File.join(CompanyDoors.home, 'door_samples')

      def folder=(path)
        full = path.to_s.tr('\\', '/')
        raise ArgumentError, "Không thấy thư mục #{full}." unless File.directory?(full)

        CompanyDoors.remember_setting('samples', full)
      end

      def path(rel)
        name = rel.to_s.delete_prefix(HERE)
        ok = name =~ /\.skp\z/i && name !~ %r{[\\:]|\A/} && !name.split('/').include?('..')
        raise ArgumentError, 'The file must be a .skp of the saved samples.' unless ok

        full = File.join(folder, name)
        raise "Không thấy file #{name} trong thư mục mẫu #{folder}." unless File.file?(full)

        full
      end

      def list
        rows = (CompanyDoors.read_json(File.join(folder, LIST)) || {})
        rows = rows['presets'] if rows.is_a?(Hash)
        rows.is_a?(Array) ? rows.select { |p| p.is_a?(Hash) && p['name'].is_a?(String) && p['type'].is_a?(String) } : []
      end

      def find(name) = list.find { |p| p['name'] == name }

      # Adds a sample. It takes the place of the one with its name, and of the one made from the same door.
      def add(sample)
        old, rows = list.partition { |p| p['name'] == sample['name'] || (p['from'] && p['from'] == sample['from']) }
        raise ArgumentError, "Tối đa #{MAX_SAMPLES} mẫu." if rows.size >= MAX_SAMPLES

        write(rows << sample)
        old.each { |p| forget_file(p) }
        sample
      end

      # Takes a sample out, with the .skp that was made for it.
      def drop(name)
        gone = find(name) or return
        write(list - [gone])
        forget_file(gone)
      end

      # The picture of a kept sample: the one drawn when it was cut, or nil.
      def picture(sample)
        file = sample.dig('options', 'file')
        return unless file.is_a?(String) && file.start_with?(HERE)

        full = File.join(folder, file.delete_prefix(HERE)).sub(/\.skp\z/i, '.png')
        full if File.file?(full)
      end

      def tidy(name)
        name = name.to_s.gsub(/[\x00-\x1f]/, ' ').gsub(/\s+/, ' ').strip[0, 60].to_s.strip
        raise ArgumentError, 'Mẫu cần có tên.' if name.empty?

        name
      end

      # The name, or the name with a number behind it when another door has it already.
      def free_name(name, from = nil)
        name = tidy(name)
        taken = list.reject { |p| from && p['from'] == from }.map { |p| p['name'].downcase }
        return name unless taken.include?(name.downcase)

        (2..).each { |i| return "#{name} (#{i})" unless taken.include?("#{name} (#{i})".downcase) }
      end

      # The sample a row of the reader becomes with a type of the library.
      def standard(row, name, by)
        raise ArgumentError, 'Chưa có loại nào trong thư viện giống mẫu này. Giữ nguyên hình, hoặc nhờ AI xem.' unless row['type'].is_a?(String)

        out = { 'name' => name, 'type' => row['type'], 'options' => row['options'].is_a?(Hash) ? row['options'] : {}, 'by' => by }
        out['opening_shape'] = row['opening_shape'] if %w[half_round low_arch].include?(row['opening_shape'])
        out['sample'] = { 'type' => row['type'], **size(row), 'sill_mm' => sill(row) } unless row['style_only']
        out
      end

      # The sample a row becomes when it stays as drawn. file: where it was saved, relative to this folder.
      def kept(row, name, file, by)
        kind = row['kind'] == 'window' ? 'window' : 'door'
        own = size(row).values
        out = { 'name' => name, 'type' => CompanyDoors::TYPE, 'options' => { 'file' => HERE + file, 'own_mm' => own, 'kind' => kind }, 'by' => by }
        CompanyDoors.options(out)
        out.merge('opening_shape' => %w[half_round low_arch].include?(row['opening_shape']) ? row['opening_shape'] : 'rectangular')
      end

      # The doors that wait for an AI app: { id:, name:, file:, from:, picture:, ... } and what was read of each.
      def waiting
        rows = CompanyDoors.read_json(waiting_file)
        rows.is_a?(Array) ? rows.select { |r| r.is_a?(Hash) && r['id'].is_a?(String) } : []
      end

      def wait_for(row)
        rows = waiting.reject { |r| r['from'] == row['from'] }
        raise ArgumentError, "Đang có #{MAX_WAITING} mẫu chờ AI. Chuyển hoặc bỏ bớt trước." if rows.size >= MAX_WAITING

        id = "s#{(waiting.map { |r| r['id'][/\d+/].to_i } + [0]).max + 1}"
        CompanyDoors.write_json(waiting_file, rows << row.merge('id' => id))
        id
      end

      def done_waiting(id)
        gone, rest = waiting.partition { |r| r['id'] == id }
        CompanyDoors.write_json(waiting_file, rest)
        gone.each { |r| remove(r['file']) if r['file'] && File.file?(File.join(folder, r['file'].delete_prefix(HERE))) }
      end

      # What an AI app gets to see: the pictures and numbers of the doors that wait.
      def overview
        rows = waiting.map do |r|
          r.slice('id', 'name', 'width_mm', 'height_mm', 'kind', 'leaves', 'glass', 'opening_shape', 'ornate', 'style_only', 'odd', 'picture', 'picture_3d')
           .merge('suggested_type' => r['type'], 'suggested_options' => r['options']).compact
        end
        { 'waiting' => rows, 'samples' => list.map { |p| p['name'] },
          'next' => rows.empty? ? 'Nothing waits. The user adds doors in Extensions > AI Sketch Bridge > Doors and Windows, tab "Cửa công ty", button "Nhờ AI".' :
            'Look at every picture first. Then call cover_doors with covers: how "standard" with the type of plan_doors that comes closest and its options, or how "keep" for lattices, carvings and whatever no type matches. Correct name, kind, leaves and sizes where the picture shows they were read wrong; colours that were read stay unless you give others.' }
      end

      # What an AI app decided. Every door on its own, so one mistake does not lose the others.
      def cover(covers, types)
        raise ArgumentError, 'covers must list 1 to 60 doors.' unless covers.is_a?(Array) && covers.size.between?(1, 60)

        results = covers.map do |c|
          { 'id' => c['id'], 'sample' => cover_one(c, types) }
        rescue StandardError => e
          { 'id' => c.is_a?(Hash) ? c['id'] : nil, 'error' => e.message }
        end
        { 'results' => results, 'still_waiting' => waiting.map { |r| r['id'] } }
      end

      # Moves a door that waited to its final place.
      def keep_file(from, name)
        base = file_name(name)
        source = path(from)
        drawn = source.sub(/\.skp\z/i, '.png')
        FileUtils.mv(source, File.join(folder, base))
        solid = source.sub(/\.skp\z/i, '-3d.png')
        File.delete(solid) if File.file?(solid)
        FileUtils.mv(drawn, File.join(folder, base).sub(/\.skp\z/i, '.png')) if File.file?(drawn)
        base
      end

      # A file name of this folder that is still free.
      def file_name(name)
        FileUtils.mkdir_p(folder)
        plain = name.gsub(%r{[\\/:*?"<>|]}, '-').sub(/[. ]+\z/, '')
        [plain, *(2..99).map { |i| "#{plain} (#{i})" }].map { |n| "#{n}.skp" }.find { |n| !File.exist?(File.join(folder, n)) } or raise 'Tên này đã dùng quá nhiều lần.'
      end

      private

      def cover_one(change, types)
        raise ArgumentError, 'Every cover is an object with id and how.' unless change.is_a?(Hash)

        row = waiting.find { |r| r['id'] == change['id'] } or raise ArgumentError, "No door #{change['id'].inspect} waits."
        raise ArgumentError, "how must be #{HOWS.join(' or ')}." unless HOWS.include?(change['how'])

        row = row.merge(change.slice('width_mm', 'height_mm', 'kind', 'opening_shape', 'type')).merge('options' => options(row, change))
        size(row)
        name = free_name(change['name'] || row['name'], row['from'])
        sample = if change['how'] == 'standard'
                   raise ArgumentError, "Unknown type #{row['type'].inspect}. plan_doors without openings lists them." unless types.any? { |t| t['id'] == row['type'] }

                   standard(row, name, 'ai')
                 else
                   raise ArgumentError, 'This one is a row without a size of its own: use how "standard".' if row['style_only']

                   kept(row, name, keep_file(row['file'], name), 'ai')
                 end
        add(sample.merge('from' => row['from']))
        done_waiting(row['id'])
        name
      end

      # What was read stays where the AI app says nothing about it; for another type only the colours do.
      def options(row, change)
        read = row['options'].is_a?(Hash) ? row['options'] : {}
        read = read.slice('materials') if change['type'] && change['type'] != row['type']
        change['options'].is_a?(Hash) ? read.merge(change['options']) : read
      end

      def size(row)
        both = row.values_at('width_mm', 'height_mm')
        raise ArgumentError, 'Rộng và cao phải từ 100 đến 12000 mm.' unless both.all? { |v| v.is_a?(Numeric) && v.finite? && v.between?(100, 12_000) }

        { 'width_mm' => both[0], 'height_mm' => both[1] }
      end

      # A window as high as a door stands on the floor.
      def sill(row) = row['kind'] == 'window' && row['height_mm'] <= 1900 ? 900 : 0

      def waiting_file = File.join(folder, WAITING, 'cho-ai.json')

      def write(rows)
        file = File.join(folder, LIST)
        held = CompanyDoors.read_json(file)
        CompanyDoors.write_json(file, (held.is_a?(Hash) ? held : {}).merge('presets' => rows))
      end

      def forget_file(sample)
        file = sample.dig('options', 'file')
        remove(file) if file.is_a?(String) && file.start_with?(HERE) && list.none? { |p| p.dig('options', 'file') == file }
      end

      # Only what this module made: a .skp of the samples, its backup and pictures.
      def remove(file)
        full = path(file)
        [full, *%w[.skb .png -3d.png].map { |e| full.sub(/\.skp\z/i, e) }].each { |f| File.delete(f) if File.file?(f) }
      rescue StandardError
        nil # in use, or gone already
      end
    end
  end

  # Doors of one file, each on its own: the block gets what cuts one out, cleans it and saves it to a file.
  # The .skp is loaded once, when the first one is cut, and the model stays as it was. The second block
  # gets the cut door before it goes.
  def self.cut_door_samples(model, rel)
    source = nil
    started = false
    cut = lambda do |piece, out, &seen|
      started ||= model.start_operation('Cut door samples', true) || true
      source ||= CompanyDoors.load(model, rel)
      raise 'File này là cửa dựng bằng thư viện: chọn loại đó trong danh mục rồi bấm Lưu mẫu.' if door_record(source)

      copy = CompanyDoors.piece(model, source, piece)
      CompanyDoors.clean(model, copy)
      low = copy.bounds.min
      copy.entities.transform_entities(Geom::Transformation.translation(Geom::Vector3d.new(-low.x, -low.y, -low.z)), copy.entities.to_a)
      copy.name = File.basename(out, '.*')
      FileUtils.mkdir_p(File.dirname(out))
      raise "Không lưu được #{out}." unless copy.save_as(out)

      seen&.call(copy)
    end
    yield cut
  ensure
    model.abort_operation if started
  end
end
