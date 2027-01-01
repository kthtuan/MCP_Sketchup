require 'json'
require 'fileutils'

module AISketchBridge
  # Extensions > AI Sketch Bridge > Doors and Windows...: pictures of the types, a few settings, and
  # three ways to use them: click openings in the model, fill the selected walls, or change the
  # selected doors. The server is asked in the background; the click or button is the user's yes.
  module DoorDialog
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TITLE SELECTION_DELAY WIDTH RAW_WIDTH ASK].each { |c| remove_const(c) if const_defined?(c, false) }
    TITLE = 'Thư viện cửa'.freeze
    SELECTION_DELAY = 0.4
    # The settings on the left, the pictures beside them.
    WIDTH = 860
    # How much the panel with the files that are not finished yet adds to the window.
    RAW_WIDTH = 520
    ASK = 'Dùng AI Sketch Bridge: gọi cover_doors, xem hình các mẫu cửa đang chờ rồi chuyển từng mẫu về chuẩn.'.freeze

    class << self
      def open
        if @dialog && @dialog.visible?
          @dialog.bring_to_front
          return
        end
        @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_Doors_2', scrollable: true, resizable: true,
                                     width: WIDTH, height: 780, min_width: 420, min_height: 420, style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.add_action_callback('ready') { |_c| guard { start } }
        @dialog.add_action_callback('choose') { |_c, json| guard { @choice = JSON.parse(json); tool&.refresh } }
        @dialog.add_action_callback('turn') { |_c, way| guard { turn(way) } }
        @dialog.add_action_callback('pick') { |_c, json| guard { pick(JSON.parse(json)) } }
        @dialog.add_action_callback('apply') { |_c, json| guard { apply(JSON.parse(json)) } }
        @dialog.add_action_callback('save_preset') { |_c, json| guard { save_preset(JSON.parse(json)) } }
        @dialog.add_action_callback('find') { |_c| guard { find_doors } }
        @dialog.add_action_callback('company_folder') { |_c| guard { choose_folder } }
        @dialog.add_action_callback('company_path') { |_c, path| guard { use_folder(path) } }
        @dialog.add_action_callback('company_up') { |_c| guard { use_folder(CompanyDoors.above) } }
        @dialog.add_action_callback('company_refresh') { |_c| guard { push_company } }
        @dialog.add_action_callback('company_file') { |_c, rel| guard { company_file(rel) } }
        @dialog.add_action_callback('raw_panel') { |_c, on| guard { raw_panel(on) } }
        @dialog.add_action_callback('cover') { |_c, json| guard { cover(JSON.parse(json)) } }
        @dialog.add_action_callback('ask_ai') { |_c, json| guard { ask_ai(JSON.parse(json)) } }
        @dialog.add_action_callback('drop_waiting') { |_c, id| guard { drop_waiting(id) } }
        @dialog.add_action_callback('samples_folder') { |_c| guard { samples_folder } }
        @dialog.add_action_callback('drop_preset') { |_c, name| guard { drop_preset(name) } }
        @dialog.add_action_callback('connection') { |_c| ConnectionDialog.open }
        @dialog.set_on_closed { closed }
        @dialog.set_file(File.join(EXTENSION_ROOT, 'ui', 'doors.html'))
        @dialog.show
      end

      def visible?
        !@dialog.nil? && @dialog.visible?
      end

      # The tool that places doors, while it is in use.
      attr_accessor :tool

      # The type and settings chosen in the window now.
      def choice
        @choice || {}
      end

      # A key of the tool changed the hinge side ('hinge') or turned a company file over ('mirror'): the window follows.
      def turned(key, value)
        @choice = choice.merge(key => value)
        js('setTurn', { 'key' => key, 'value' => value })
      end

      # Doors clicked with the picker, however deep in groups: { entity:, parent_tr: }. They stand in
      # for the selection of SketchUp, which only reaches into the group that is open.
      def picked
        (@picked ||= []).select! { |p| p[:entity].valid? }
        @picked
      end

      def pick_door(found, add)
        list = picked
        there = list.find { |p| p[:entity] == found[:entity] }
        @picked = if !add then [found]
                  elsif there then list - [there]
                  else list + [found]
                  end
        Sketchup.active_model.selection.clear
        push_selection
      end

      # The picker was started or left. Leaving it forgets what was picked.
      def picking(on)
        @picking = on
        js('picking', on)
        return if on || picked.empty?

        @picked = []
        guard { push_selection }
      end

      # Builds or changes the targets as chosen. Used by the buttons and by the tool.
      def place(targets, choice, rows = [], &done)
        return say('Đang chờ máy chủ, thử lại sau vài giây.', false) if @working

        model = Sketchup.active_model
        AISketchBridge.ensure_root_editing_context(model)
        ask = request_for(choice)
        targets.each_with_index { |t, i| AISketchBridge.door_settle(t, rows[i] || {}, ask) }
        targets = targets.select { |t| t[:spec] }
        targets.each { |t| pair_hinges(t[:spec]) }
        return say('Hãy chọn một loại cửa trong danh mục trước.', false) if targets.empty?

        @working = true
        js('busy', true)
        missing = AISketchBridge.door_missing(model, targets)
        fetch(missing) do |error|
          @working = false
          js('busy', false)
          if error
            say(error, false)
          else
            guard do
              commit(model, targets, choice['tag_map'])
            end
            done&.call
          end
        end
      rescue StandardError => e
        @working = false
        js('busy', false)
        say(e.message, false)
      end

      # Every opening in the model of the same kind and size as these.
      def with_same_size(scene, targets)
        size = ->(o) { [o[:kind], (o[:to] - o[:from]).round, (o[:head] - o[:sill]).round, o[:shape], o[:rise].to_f.round] }
        wanted = targets.select { |t| t[:wall] }.map { |t| size.call(t[:opening]) }.uniq
        more = scene[:walls].flat_map do |w|
          w[:read][:state][:openings].select { |o| wanted.include?(size.call(o)) }.map { |o| AISketchBridge.door_target(scene, w, o) }
        end
        more.reject { |t| t[:door].nil? && AISketchBridge.door_occupant(scene, t) }
      end

      def say(text, ok = true)
        text = DoorLibrary.wall_refusal_in_vietnamese(text) unless ok
        js('toast', { 'ok' => ok, 'message' => text })
        Sketchup.status_text = "AI Sketch Bridge: #{text}"
        nil
      end

      def known_types
        list = read_json(types_file)
        list.is_a?(Array) ? list : []
      end

      # After an AI app decided about the doors that waited.
      def samples_changed
        return unless visible?

        push_samples
      end

      def selection_changed
        return unless visible?

        UI.stop_timer(@selection_timer) if @selection_timer
        @selection_timer = UI.start_timer(SELECTION_DELAY, false) do
          @selection_timer = nil
          guard do
            @picked = [] unless Sketchup.active_model.selection.empty?
            push_selection
          end if visible?
        end
      end

      private

      def guard
        yield
      rescue StandardError => e
        say(e.message, false)
      end

      def js(fn, data)
        @dialog.execute_script("window.#{fn} && #{fn}(#{JSON.generate([data])[1..-2].gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')})") if visible?
      end

      def start
        model = Sketchup.active_model
        watch(model)
        names = model.layers.map(&:name)
        map = AISketchBridge.door_tag_map(model)
        pictures = Dir.glob(File.join(EXTENSION_ROOT, 'ui', 'doors', '*.png')).map { |f| File.basename(f, '.png') }
        js('setFile', { 'tags' => names, 'tag_map' => map, 'suggested' => DoorLibrary.suggest_tags(names, map), 'pictures' => pictures,
                        'materials' => model.materials.map(&:name).sort, 'presets' => presets })
        cached = read_json(types_file)
        js('setTypes', cached) if cached.is_a?(Array) && !cached.empty?
        # SketchUp keeps the size of a window that was closed with the panel open; the page starts without it.
        raw_panel(false) if CompanyDoors.setting('raw_open')
        guard { push_samples }
        guard { push_company } if CompanyDoors.folder
        push_selection
        find_doors if model.selection.empty? && model.active_path.nil?
        AISketchBridge.run_plan_async('plan_doors', {}) do |plan, error|
          types = plan && plan['metrics'] && plan['metrics']['types']
          if types.is_a?(Array) && !types.empty?
            write_json(types_file, types)
            js('setTypes', types)
          else
            js('serverError', error || 'Máy chủ không trả về danh mục cửa.')
          end
        end
      end

      def find_doors
        Sketchup.active_model.select_tool(DoorPicker.new)
      end

      def current(model)
        picked.empty? ? model.selection.to_a : picked.map { |p| p[:entity] }
      end

      # --- doors of the office
      def choose_folder
        at = CompanyDoors.folder
        # Any file of the folder: the dialog for folders shows no files, so a folder of doors looks empty in it.
        path = UI.openpanel('Chọn một file cửa .skp bất kỳ, cả thư mục chứa nó sẽ được nạp', at && File.directory?(at) ? at : '', 'SketchUp|*.skp||')
        use_folder(path) if path.is_a?(String) && !path.empty?
      end

      # Shows the folder of this path. A file that was pointed at is chosen at once.
      def use_folder(path)
        file = CompanyDoors.choose(path)
        push_company
        js('companyChosen', file) if file
      end

      # The list at once, then the pictures one by one: reading them from a network takes a while.
      def push_company
        stop_pictures
        list = CompanyDoors.files
        js('setCompany', { 'folder' => CompanyDoors.folder, 'files' => list['files'], 'others' => list['others'], 'more' => list['more'], 'up' => !CompanyDoors.above.nil? })
        push_samples
        left = list['files'].partition { |f| !f['other'] }.flatten.map { |f| f['file'] }
        @picture_timer = UI.start_timer(0.05, true) do
          rel = left.shift
          next stop_pictures unless rel && visible?

          begin
            picture = CompanyDoors.picture(rel)
            js('setCompanyPicture', { 'file' => rel, 'picture' => picture }) if picture
          rescue StandardError
            next # a file without a picture is shown by its name
          end
        end
      end

      def stop_pictures
        UI.stop_timer(@picture_timer) if @picture_timer
        @picture_timer = nil
      end

      # The finished samples, where they are kept, and the doors that wait for an AI app.
      def push_samples
        js('setPresets', presets)
        js('setSamples', { 'folder' => DoorSamples.folder, 'ask' => ASK,
                           'waiting' => DoorSamples.waiting.map { |r| r.slice('id', 'name', 'picture', 'from', 'width_mm', 'height_mm') } })
      end

      # The panel with the files of the office opens beside the window, which grows and shrinks with it.
      def raw_panel(on)
        return unless @dialog.respond_to?(:get_size)

        width, height = @dialog.get_size
        @dialog.set_size([width + (on ? RAW_WIDTH : -RAW_WIDTH), WIDTH].max, height)
        CompanyDoors.remember_setting('raw_open', on || nil)
      end

      # A file was chosen: the doors in it, as far as they can be told.
      def company_file(rel)
        js('setRaw', { 'file' => rel, 'path' => CompanyDoors.path(rel), 'doors' => CompanyDoors.study(Sketchup.active_model, rel, known_types) })
      rescue StandardError => e
        js('setRaw', { 'file' => rel, 'failed' => e.message })
      end

      # Way 1: the plugin turns doors of a file into samples, from one loading of it.
      def cover(data)
        each_door(data, 'Đã chuyển') { |rel, row, cut| cover_door(rel, row, cut) }
      end

      # Way 2: doors are put aside with their pictures for an AI app, which decides through cover_doors.
      def ask_ai(data)
        each_door(data, 'Đang chờ AI') { |rel, row, cut| put_aside(rel, row, cut) }
      end

      def each_door(data, done)
        return say('Đang chuyển mẫu khác, chờ một chút.', false) if @covering

        rel, rows = data.values_at('file', 'items')
        @covering = true
        js('coverProgress', { 'at' => 1, 'of' => rows.size })
        # After the window has shown that it is at work: a large file takes a while.
        UI.start_timer(0.1, false) do
          guard do
            failed = []
            begin
              AISketchBridge.cut_door_samples(Sketchup.active_model, rel) do |cut|
                rows.each_with_index do |row, i|
                  js('coverProgress', { 'at' => i + 1, 'of' => rows.size })
                  yield rel, row, cut
                rescue StandardError => e
                  failed << "#{row['name']}: #{e.message}"
                end
              end
            ensure
              @covering = false
              js('coverProgress', nil)
              push_samples
            end
            text = "#{done} #{rows.size - failed.size}/#{rows.size} mẫu."
            failed.empty? ? say(text) : say("#{text} #{failed.first(3).join(' ')}", false)
          end
        end
      end

      def cover_door(rel, row, cut)
        from = { 'file' => CompanyDoors.path(rel), 'piece' => row['piece_mm'] }
        name = DoorSamples.free_name(row['name'], from)
        sample = if row['how'] == 'standard'
                   DoorSamples.standard(row, name, 'plugin')
                 else
                   file = DoorSamples.file_name(name)
                   out = File.join(DoorSamples.folder, file)
                   cut.call(row['piece_mm'], out)
                   FileUtils.cp(row['picture'], out.sub(/\.skp\z/, '.png')) if row['picture'] && File.file?(row['picture'])
                   DoorSamples.kept(row, name, file, 'plugin')
                 end
        DoorSamples.add(sample.merge('from' => from))
        DoorSamples.waiting.each { |r| DoorSamples.done_waiting(r['id']) if r['from'] == from }
        CompanyDoors.remember(rel, *row.values_at('width_mm', 'height_mm', 'kind', 'opening_shape')) if row['edited'] && row['only']
      end

      def put_aside(rel, row, cut)
        from = { 'file' => CompanyDoors.path(rel), 'piece' => row['piece_mm'] }
        file = "#{DoorSamples::WAITING}/#{Digest::SHA256.hexdigest(from.inspect)[0, 12]}.skp"
        out = File.join(DoorSamples.folder, file)
        drawn, solid = [out.sub(/\.skp\z/, '.png'), out.sub(/\.skp\z/, '-3d.png')]
        cut.call(row['piece_mm'], out) do |copy|
          front = nil
          DoorReader.read(CompanyDoors.faces(copy, CompanyDoors::MAX_DOOR) || [], rel) { |_, *f| front ||= f }
          File.binwrite(drawn, AISketchBridge.png_bytes(*DoorReader.picture(*front, 900))) if front
        end
        Sketchup.save_thumbnail(out, solid)
        shown = { 'picture' => drawn, 'picture_3d' => solid }.select { |_, f| File.file?(f) }
        DoorSamples.wait_for(row.reject { |k, _| %w[how edited only picture].include?(k) }.merge('file' => DoorSamples::HERE + file, 'from' => from, **shown))
      end

      def drop_waiting(id)
        DoorSamples.done_waiting(id)
        push_samples
      end

      # Where the samples go: a folder of the network serves the whole office.
      def samples_folder
        path = UI.select_directory(title: 'Chọn thư mục lưu mẫu cửa, dùng chung thì chọn trên ổ mạng', directory: File.directory?(DoorSamples.folder) ? DoorSamples.folder : '')
        return unless path.is_a?(String) && !path.empty?

        DoorSamples.folder = path
        push_samples
        say("Mẫu cửa từ nay lưu ở #{DoorSamples.folder}.")
      end

      def request_for(choice)
        choice.slice(*DoorLibrary::OPENING_KEYS).merge(
          'type' => choice['type'], 'hinge' => choice['hinge'], 'swing' => choice['swing'], 'open_deg' => choice['open_deg'],
          'options' => choice['options'], 'flip' => choice['flip'], 'stand' => choice['stand'], 'mirror' => choice['mirror']
        ).reject { |_, v| v.nil? || v == '' }
      end

      # Plans for the missing specs, one background call after the other.
      def fetch(specs, &done)
        return done.call(nil) if specs.empty?

        named = specs.each_with_index.to_h { |s, i| ["U#{i + 1}", s] }
        step = lambda do
          AISketchBridge.run_plan_async('plan_doors', DoorLibrary.plan_arguments(named)) do |plan, error|
            next done.call(DoorLibrary.refusal_in_vietnamese(DoorLibrary.explain(error, named), known_types)) if error

            begin
              found = AISketchBridge.store_door_plans(named, plan)
              named = named.reject { |name, _| found.include?(name) }
              found.empty? ? done.call('Máy chủ không trả về cửa nào.') : named.empty? ? done.call(nil) : step.call
            rescue StandardError => e
              done.call(e.message)
            end
          end
        end
        step.call
      end

      def commit(model, targets, tag_map)
        raise 'Mô hình đã đổi trong lúc chờ. Bấm lại lần nữa.' unless Sketchup.active_model == model && targets.all? { |t| still_there?(t) }

        DoorLibrary.check_tag_map(tag_map) if tag_map
        done = AISketchBridge.door_commit(model, targets, tag_map)
        kinds = done['types'].map { |t| "#{t['code']} (#{DoorLibrary.size_text(t)})" }
        say((["Đã dựng #{done['placements'].size} cửa: #{kinds.first(6).join(', ')}. Ctrl+Z để trả lại."] + done['notes'].first(3).map { |n| DoorLibrary.note_in_vietnamese(n) }).join(' '))
        push_selection
      end

      def still_there?(target)
        (target[:wall].nil? || target[:wall][:entity].valid?) && (target[:door].nil? || target[:door][:entity].valid?)
      end

      def pick(choice)
        @choice = choice
        watch(Sketchup.active_model) unless @watched == Sketchup.active_model
        Sketchup.active_model.select_tool(DoorTool.new)
        # Typed distances and arrow keys go to the model, not to the button that was pressed.
        Sketchup.focus if Sketchup.respond_to?(:focus)
      end

      # 'hinge': the hinge to the other jamb. 'side': the door to the other face of the wall, opening the other way.
      # While the placing tool is in use this is about the door under the cursor, else about the selected doors.
      def turn(way)
        raise ArgumentError, "Unknown turn: #{way}" unless %w[hinge side].include?(way)
        return tool.turn(way.to_sym) if tool

        model = Sketchup.active_model
        selected = current(model)
        AISketchBridge.ensure_root_editing_context(model)
        scene = AISketchBridge.door_scene(model)
        doors = AISketchBridge.door_selection(scene, selected)[:doors]
        return say('Chọn cửa đã dựng trước, hoặc bấm "Bấm vào mô hình" rồi đưa chuột lên tường.', false) if doors.empty?

        targets = doors.map { |d| AISketchBridge.door_home(scene, d) || { door: d, kind: d[:record]['code'].start_with?('W') ? 'window' : 'door' } }
        rows = doors.map { |d| turned_row(d, way) }
        targets, rows = targets.zip(rows).select(&:last).transpose
        return say('Cửa này không có bên bản lề để đổi.', false) unless targets

        place(targets, {}, rows)
      end

      # What changes for one door that stands there, or nil when it has no hinge side.
      def turned_row(door, way)
        spec = door[:record]['spec']
        stand = door[:stand] ||= AISketchBridge.door_stand(door)
        row = way == 'side' ? { 'flip' => true } : {}
        if spec['type'] == CompanyDoors::TYPE then row['mirror'] = !stand[:mirror]
        elsif DoorLibrary.hinged?(spec['type']) && spec['hinge'] != 'both' && leaves_of(spec) != 2 then row['hinge'] = spec['hinge'] == 'right' ? 'left' : 'right'
        end
        row unless row.empty?
      end

      def leaves_of(spec)
        DoorLibrary.leaves(spec['type'], known_types.find { |t| t['id'] == spec['type'] }, spec['width_mm'], (spec['options'] || {})['leaves'])
      end

      # Two leaves hang from both jambs. A side that was chosen for, or kept from, a single leaf would hang both from one.
      def pair_hinges(spec)
        return unless %w[left right].include?(spec['hinge']) && DoorLibrary.hinged?(spec['type']) && !spec['type'].include?('folding')

        spec.delete('hinge') if leaves_of(spec) == 2
      end

      # how: "selection" for what is selected, "same" for every opening of the same size as those.
      def apply(data)
        @choice = data
        model = Sketchup.active_model
        watch(model) unless @watched == model
        # Inside an open group SketchUp gives positions another meaning, so close it before measuring.
        selected = current(model)
        AISketchBridge.ensure_root_editing_context(model)
        scene = AISketchBridge.door_scene(model)
        targets, skipped = AISketchBridge.door_targets(model, scene, { 'selection' => true, 'opening_shape' => data['opening_shape'] }, selected)
        # A door type goes to the doors of the selected walls only; single units may become anything.
        kind = AISketchBridge.door_selection(scene, selected)[:walls].empty? ? nil : data['kind']
        chosen = targets.select { |t| kind.nil? || t[:kind] == kind }
        chosen = with_same_size(scene, chosen) if data['how'] == 'same' && chosen.any? { |t| t[:wall] }
        if chosen.empty?
          return say(skipped.empty? ? 'Chưa chọn tường hay cửa nào có ô phù hợp. Tường chưa có ô thì dùng "Bấm vào mô hình" rồi bấm lên tường.' : skipped.first['reason'], false)
        end
        place(chosen, data)
      end

      # Tells the window what the buttons would work on, and shows the settings of a selected door.
      def push_selection
        model = Sketchup.active_model
        chosen = current(model)
        return js('setSelection', { 'doors' => 0, 'windows' => 0, 'filled' => 0 }) if chosen.empty?

        scene = AISketchBridge.door_scene(model)
        found = AISketchBridge.door_selection(scene, chosen)
        rows = found[:walls].flat_map { |w| w[:read][:state][:openings] }
        state = { 'walls' => found[:walls].map { |w| w[:entity] }.uniq.size, 'doors' => rows.count { |o| o[:kind] == 'door' }, 'windows' => rows.count { |o| o[:kind] == 'window' },
                  'filled' => found[:doors].size }
        if found[:doors].size == 1 && found[:walls].empty?
          record = found[:doors][0][:record]
          state.merge!('code' => record['code'], 'spec' => record['spec'])
        end
        js('setSelection', state)
      end

      # The finished samples, then what older versions saved beside the files or on this computer only.
      def presets
        own = DoorSamples.list.map { |p| (picture = DoorSamples.picture(p)) ? p.merge('picture' => picture) : p }
        (CompanyDoors.presets + own_presets).each_with_object(own) { |p, list| list << p unless list.any? { |o| o['name'] == p['name'] } }
      end

      def own_presets
        list = read_json(presets_file)
        list.is_a?(Array) ? list.select { |p| p.is_a?(Hash) && p['name'].is_a?(String) && p['type'].is_a?(String) } : []
      end

      def save_preset(choice)
        raise ArgumentError, 'Chọn một loại cửa trước khi lưu mẫu.' unless choice['type']

        # Cancel answers false, not nil.
        answer = UI.inputbox(['Tên mẫu:'], [choice['title'].to_s], 'Lưu mẫu cửa của công ty')
        name = answer ? answer.first.to_s.strip[0, 60] : ''
        return if name.empty?

        sample = { 'name' => DoorSamples.tidy(name) }.merge(request_for(choice).reject { |k, _| %w[flip stand mirror width_mm height_mm sill_mm].include?(k) })
        # The size the type was taken from, for new openings.
        sample['sample'] = choice['sample'] if choice['sample'].is_a?(Hash)
        DoorSamples.add(sample)
        push_samples
        say("Đã lưu mẫu #{name}.")
      end

      def drop_preset(name)
        sample = DoorSamples.find(name)
        shared = !sample && CompanyDoors.presets.any? { |p| p['name'] == name }
        more = if shared then 'Mẫu này nằm trong thư mục chung của công ty, mọi máy sẽ mất nó.'
               elsif sample&.dig('options', 'file') then 'File .skp đã cắt riêng cũng bị xóa. File gốc và cửa đã dựng trong mô hình vẫn còn.'
               else 'Cửa đã dựng trong mô hình vẫn còn.'
               end
        return unless UI.messagebox("Xóa mẫu #{name}? #{more}", MB_YESNO) == IDYES

        if sample then DoorSamples.drop(name)
        elsif shared then CompanyDoors.presets = CompanyDoors.presets.reject { |p| p['name'] == name }
        else write_json(presets_file, own_presets.reject { |p| p['name'] == name })
        end
        push_samples
      end

      def types_file = File.join(ROOT, 'door_types.json')
      def presets_file = File.join(ROOT, 'door_presets.json')

      def read_json(path)
        File.file?(path) ? JSON.parse(File.read(path, encoding: 'UTF-8')) : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end

      def write_json(path, value)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, JSON.pretty_generate(value), encoding: 'UTF-8')
      end

      def watch(model)
        unwatch
        @observer = SelectionWatch.new
        @watched = model
        model.selection.add_observer(@observer)
      end

      def unwatch
        @watched.selection.remove_observer(@observer) if @watched && @observer
      rescue StandardError
        nil
      ensure
        @watched = @observer = nil
      end

      def closed
        unwatch
        UI.stop_timer(@selection_timer) if @selection_timer
        @selection_timer = nil
        stop_pictures
        Sketchup.active_model.select_tool(nil) if @picking
      end
    end

    class SelectionWatch < Sketchup::SelectionObserver
      def onSelectionBulkChange(_selection) = DoorDialog.selection_changed
      def onSelectionCleared(_selection) = DoorDialog.selection_changed
      # One part at a time: how other plugins and scripts select.
      def onSelectionAdded(_selection, _entity) = DoorDialog.selection_changed
      def onSelectionRemoved(_selection, _entity) = DoorDialog.selection_changed
    end
  end

  # Click an opening to put the chosen type in it; Shift+click takes every opening of that size.
  # Click solid wall to cut an opening there and put the type in it, in one Undo. The distance to the end of the
  # wall, to its corner or to the next opening is drawn on the wall; a number typed in the Measurements box sets the
  # red one. Arrow keys: left and right for the hinge side, up and down for the side of the wall it stands on.
  class DoorTool
    %i[KEYS RED INK].each { |c| remove_const(c) if const_defined?(c, false) }
    KEYS = { 37 => :left, 38 => :up, 39 => :right, 40 => :down, 9 => :measure }.freeze
    RED = [200, 40, 30].freeze
    INK = [36, 59, 74].freeze

    def activate
      read
      @view = Sketchup.active_model.active_view
      DoorDialog.tool = self
      tell
      @view.invalidate
    end

    def deactivate(view)
      DoorDialog.tool = nil if DoorDialog.tool.equal?(self)
      view.invalidate
    end

    def resume(view)
      tell
      view.invalidate
    end

    # Esc lets go of a typed distance first, and leaves the tool the next time.
    def onCancel(reason, view)
      return Sketchup.active_model.select_tool(nil) unless @held && reason.to_i.zero?

      @held = @side = nil
      look(view)
    end

    # The keys and the Measurements box belong to the model as soon as the cursor is over it.
    def onMouseEnter(_view)
      Sketchup.focus if Sketchup.respond_to?(:focus)
    end

    def enableVCB? = true

    def onMouseMove(_flags, x, y, view)
      @at = [x, y]
      look(view) unless @held
    end

    def onLButtonUp(flags, x, y, view)
      @at = [x, y]
      found = @held || at(x, y, view)
      return DoorDialog.say('Bấm vào ô cửa hoặc lên một đoạn tường thẳng. Ở góc tường thì bấm lùi vào trong đoạn.', false) unless found

      put(found, view, (flags & CONSTRAIN_MODIFIER_MASK) != 0)
    end

    def onReturn(view)
      put(@held, view, false) if @held
    end

    def onKeyDown(key, _repeat, _flags, view)
      way = KEYS[key]
      return false unless way

      if way == :measure
        @side = measured(@over) == :from ? :to : :from if fresh?(@over)
      else
        turn(way, view)
      end
      tell
      view.invalidate
      true
    end

    def onUserText(text, view)
      return DoorDialog.say('Đưa chuột lên chỗ tường trống trước, rồi gõ khoảng cách. Ô có sẵn không dời bằng cách này.', false) unless fresh?(@over)

      wall, opening, = @over
      side = measured(@over)
      gap = DoorLibrary.gaps(wall[:flat], openings_of(wall), opening)
      wide = opening[:to] - opening[:from]
      from = if text.strip == '=' then opening[:from] + (gap[:to][0] - gap[:from][0]) / 2.0
             else
               # A bare number is in mm like every number of the window, whatever the units of the model are.
               typed = text.strip.match?(/\A\d+([.,]\d+)?\z/) ? text.strip.tr(',', '.').to_f : text.to_l.to_mm
               side == :from ? opening[:from] - gap[:from][0] + typed : opening[:to] + gap[:to][0] - typed - wide
             end
      unless from.between?(1, wall[:flat][:length] - wide - 1)
        return DoorDialog.say("Ô rộng #{wide.round} đặt như vậy sẽ vượt khỏi đoạn tường dài #{wall[:flat][:length].round}.", false)
      end

      @side = side
      @held = @over = [wall, *new_opening(wall, nil, from)]
      tell
      view.invalidate
    rescue ArgumentError
      DoorDialog.say('Không đọc được số này. Gõ khoảng cách như 500 hoặc 1200mm, hoặc gõ = để đặt giữa.', false)
    end

    # The type or a setting changed in the window.
    def refresh
      if @held
        from = @held[1] && @held[1][:from]
        @held = from ? [@held[0], *new_opening(@held[0], nil, from)] : nil
        @over = @held
      end
      return unless @view

      look(@view) if !@held && @at
      @view.invalidate
    end

    # :left, :right, :up and :down as seen on the screen; :hinge and :side change to the other one.
    def turn(way, view = @view)
      now = facing(@over)
      unless DoorLibrary.hinged?(type) || type == CompanyDoors::TYPE
        return tell('Loại cửa này không có bên bản lề.') if %i[left right hinge].include?(way)
      end
      case way
      when :left, :right, :hinge
        return tell('Cửa này mở từ hai bên nên không đổi bên bản lề.') if leaves(@over) == 2 && DoorLibrary.hinged?(type)

        flip_hinge(now) if way == :hinge || on_screen(view, :hinge, now) != way
      else
        return unless way == :side || on_screen(view, :side, now) != way

        # Turned round in the wall, with the hinge at the jamb where it was.
        there = @over && @over[1] && @over[1][:id]
        there ? @there = !@there : @round = !@round
        flip_hinge(now) if now
      end
      view&.invalidate
      tell
    end

    def draw(view)
      return unless @over

      wall, opening, problem = @over
      return unless opening

      depth = seen_depth(view, wall)
      view.drawing_color = problem ? Sketchup::Color.new(200, 60, 50, 110) : opening[:id] ? Sketchup::Color.new(232, 163, 61, 110) : Sketchup::Color.new(60, 140, 200, 110)
      quad = corners(wall, opening, depth)
      view.draw(GL_POLYGON, quad)
      view.drawing_color = Sketchup::Color.new(*INK)
      view.line_width = 3
      view.draw(GL_LINE_LOOP, quad)
      draw_gaps(view, wall, opening, depth)
      draw_facing(view, wall, opening) unless problem
      view.tooltip = label(opening)
    end

    def getExtents
      box = Geom::BoundingBox.new
      box.add(corners(*@over.first(2))) if @over && @over[1]
      box
    end

    private

    def read
      AISketchBridge.ensure_root_editing_context(Sketchup.active_model)
      @scene = AISketchBridge.door_scene(Sketchup.active_model)
      @flat = @scene[:walls].map { |w| { flat: w[:flat], openings: openings_of(w) } }
      @types = DoorDialog.known_types.to_h { |t| [t['id'], t] }
      @over = @held = @side = nil
      @outward = {}
    end

    def type = DoorDialog.choice['type']

    def openings_of(wall) = wall[:read][:state][:openings]

    def fresh?(found) = !!(found && found[1] && found[1][:id].nil?)

    # What is under the cursor now.
    def look(view)
      found = @at && at(*@at, view)
      return if same?(found, @over)

      # A door that stands there is shown as it stands, until a key turns it. New ones of one wall all face the same way.
      @there = false
      if found
        home = [found[0][:entity].entityID, found[0][:read][:part]]
        @round = false unless [nil, home].include?(@home)
        @side = nil unless @home == home
        @home = home
      end
      @over = found
      tell
      view.invalidate
    end

    def put(found, view, all)
      wall, opening, problem = found
      return DoorDialog.say(problem, false) if problem

      now = facing(found)
      choice = DoorDialog.choice.reject { |k, _| k == 'flip' }
      if opening[:id].nil?
        target = AISketchBridge.door_new_target(@scene, wall, opening).merge(outward: now[:outward])
        return DoorDialog.place([target], choice) { again(view) }
      end

      unless opening[:shape] || choice['opening_shape']
        return DoorDialog.say('Ô này có hình tự do, không phải chữ nhật, vòm một cung hay tròn. Chọn "Dạng ô" để đổi hình ô, rồi bấm lại.', false)
      end

      target = AISketchBridge.door_target(@scene, wall, opening)
      other = !target[:door] && AISketchBridge.door_occupant(@scene, target)
      return DoorDialog.say("Ô này đã có '#{other.name.empty? ? other.definition.name : other.name}'. Xóa khối đó trước.", false) if other

      list = all ? DoorDialog.with_same_size(@scene, [target]) : [target]
      list.each { |t| t[:outward] = -t[:outward] } if now[:outward] != target[:outward]
      DoorDialog.place(list, choice) { again(view) }
    end

    def again(view)
      read
      look(view)
      view.invalidate
    end

    def at(x, y, view)
      eye, dir = view.pickray(x, y)
      found = DoorLibrary.wall_hit(@flat, [eye.x.to_mm, eye.y.to_mm, eye.z.to_mm], [dir.x.to_f, dir.y.to_f, dir.z.to_f])
      return unless found

      wall = @scene[:walls][found[0]]
      found[1] ? [wall, found[1], nil] : [wall, *new_opening(wall, found[2])]
    end

    # The opening a click on solid wall would cut, as it will look, and why it cannot be there. from: its left jamb,
    # when it was typed.
    def new_opening(wall, along, from = nil)
      choice = DoorDialog.choice
      size = %w[width_mm height_mm sill_mm].to_h { |k| [k, choice[k] || (choice['cut'] || {})[k]] }
      return [nil, 'Chọn một loại cửa trong danh mục trước.'] unless size['width_mm'] && size['height_mm']

      state = wall[:read][:state]
      from ||= DoorLibrary.jamb_near(wall[:flat], along, size['width_mm'])
      return [nil, "#{wall[:read][:part] ? 'Đoạn tường' : 'Tường'} này ngắn hơn ô rộng #{size['width_mm'].round}."] unless from

      fresh = WallOpenings.fresh(from, size['width_mm'], size['height_mm'], size['sill_mm'], state[:base])
      fresh = WallOpenings.adjusted(fresh, nil, nil, choice['sill_mm'], choice['opening_shape'], state[:base])
      near = ->(gap) { ->(o) { fresh[:from] < o[:to] + gap && o[:from] < fresh[:to] + gap && fresh[:sill] < o[:head] + gap && o[:sill] < fresh[:head] + gap } }
      problem = if state[:openings].any?(&near.call(50)) then 'Chỗ này đè lên ô đã có. Dời chuột sang chỗ tường trống.'
                elsif (wall[:read][:blocked] || []).any?(&near.call(1)) then 'Chỗ này vướng hốc tường hoặc tường khác nối vào. Dời chuột sang chỗ tường trống.'
                elsif fresh[:head] > wall[:flat][:height] - 20 then "Ô cao tới #{fresh[:head].round}, tường chỉ cao #{wall[:flat][:height].round}. Nhập chiều cao ô nhỏ hơn."
                end
      [fresh, problem]
    rescue ArgumentError => e
      [nil, e.message]
    end

    def same?(a, b)
      return a.nil? && b.nil? unless a && b

      key = ->(o) { o && [o[:id], o[:from], o[:to], o[:sill], o[:head]] }
      a[0].equal?(b[0]) && key.call(a[1]) == key.call(b[1]) && a[2] == b[2]
    end

    # Which way the unit will stand: { outward:, hinge:, swing:, mirror: }, nil over nothing.
    def facing(found)
      wall, opening, = found
      return nil unless opening

      target = @outward[[wall.object_id, opening[:id]]] ||= opening[:id] ? AISketchBridge.door_target(@scene, wall, opening) : AISketchBridge.door_new_target(@scene, wall, opening)
      choice = DoorDialog.choice
      old = target[:door] && target[:door][:record]['spec']
      stood = old && old['type'] == type ? old : {}
      { outward: (opening[:id] ? @there : @round) ? -target[:outward] : target[:outward], hinge: choice['hinge'] || (old && old['hinge']) || 'left',
        swing: type.to_s.include?('awning') ? 'out' : choice['swing'] || stood['swing'] || (type.to_s.include?('window') ? 'out' : 'in'),
        mirror: choice.key?('mirror') ? choice['mirror'] : !!(stood['type'] && target[:door][:stand][:mirror]) }
    end

    def leaves(found)
      return 1 unless found && found[1]

      wide = DoorDialog.choice['width_mm'] || found[1][:to] - found[1][:from]
      DoorLibrary.leaves(type.to_s, @types[type], wide, (DoorDialog.choice['options'] || {})['leaves'])
    end

    def flip_hinge(now)
      if type == CompanyDoors::TYPE
        DoorDialog.turned('mirror', !(now ? now[:mirror] : DoorDialog.choice['mirror']))
      elsif DoorLibrary.hinged?(type) && leaves(@over) != 2
        DoorDialog.turned('hinge', (now ? now[:hinge] : DoorDialog.choice['hinge'] || 'left') == 'left' ? 'right' : 'left')
      end
    end

    # Where the hinge is, or the side the leaf opens to, as the user sees it.
    def on_screen(view, what, now)
      return nil unless now && view

      wall, opening, = @over
      if what == :hinge
        return nil unless DoorLibrary.hinged?(type)

        pick = DoorLibrary.swings(wall[:flat], opening, now[:outward], now[:hinge], now[:swing], 1)[0]
        a, b = [pick[:hinge], pick[:closed]].map { |p| view.screen_coords(point(p)) }
        a.x < b.x ? :left : :right
      else
        pick = DoorLibrary.swings(wall[:flat], opening, now[:outward], now[:hinge], now[:swing], 1)[0]
        a, b = [pick[:hinge], pick[:arc].last].map { |p| view.screen_coords(point(p)) }
        b.y < a.y ? :up : :down
      end
    end

    # The side whose distance a typed number sets: the nearer one, until Tab takes the other.
    def measured(found)
      return @side if @side

      gap = DoorLibrary.gaps(found[0][:flat], openings_of(found[0]), found[1])
      gap[:from][0] <= gap[:to][0] ? :from : :to
    end

    def point(mm) = Geom::Point3d.new(*mm.map(&:mm))

    def spot(wall, along, up, depth = 0.0)
      o, a = wall[:flat].values_at(:origin, :along)
      point([o[0] + a[0] * along - a[1] * depth, o[1] + a[1] * along + a[0] * depth, o[2] + up])
    end

    # The face of the wall that looks at the user: 0 for the front, its thickness for the back.
    def seen_depth(view, wall)
      a, o = wall[:flat].values_at(:along, :origin)
      camera = view.camera
      look = camera.perspective? ? [o[0] - camera.eye.x.to_mm, o[1] - camera.eye.y.to_mm] : [camera.direction.x, camera.direction.y]
      look[0] * a[1] - look[1] * a[0] <= 0 ? 0.0 : wall[:flat][:thickness]
    end

    def corners(wall, opening, depth = 0.0)
      box = [[opening[:from], opening[:sill]], [opening[:to], opening[:sill]], [opening[:to], opening[:head]], [opening[:from], opening[:head]]]
      (%w[arch round].include?(opening[:shape]) ? opening[:ring] : box).map { |u, v| spot(wall, u, v, depth) }
    end

    # A line as the user sees it, without what lies behind the camera; nil when all of it does.
    def on_view(view, a, b)
      camera = view.camera
      if camera.perspective?
        ahead = [a, b].map { |p| (p - camera.eye).dot(camera.direction) }
        least = 50.mm
        return nil if ahead.all? { |d| d < least }

        a, b = [a, b].each_with_index.map do |p, i|
          next p if ahead[i] >= least

          t = (least - ahead[1 - i]) / (ahead[i] - ahead[1 - i])
          q = [a, b][1 - i]
          Geom::Point3d.new(q.x + (p.x - q.x) * t, q.y + (p.y - q.y) * t, q.z + (p.z - q.z) * t)
        end
      end
      [a, b].map { |p| view.screen_coords(p).tap { |s| s.z = 0 } }
    end

    # The distance on either side, on the wall itself; the one that a typed number sets is red.
    def draw_gaps(view, wall, opening, depth)
      gap = DoorLibrary.gaps(wall[:flat], openings_of(wall), opening)
      up = (opening[:sill] + opening[:head]) / 2.0
      main = opening[:id].nil? ? measured([wall, opening]) : nil
      { from: [opening[:from] - gap[:from][0], opening[:from]], to: [opening[:to], opening[:to] + gap[:to][0]] }.each do |side, (a, b)|
        next if b - a < 1

        line = on_view(view, spot(wall, a, up, depth), spot(wall, b, up, depth))
        next unless line

        color = Sketchup::Color.new(*(side == main ? RED : INK))
        view.drawing_color = color
        view.line_width = side == main ? 3 : 2
        view.line_stipple = ''
        view.draw2d(GL_LINES, line)
        [a, b].each do |u|
          tick = on_view(view, spot(wall, u, up - 90, depth), spot(wall, u, up + 90, depth))
          view.draw2d(GL_LINES, tick) if tick
        end
        write(view, "#{(b - a).round}", [(line[0].x + line[1].x) / 2.0, (line[0].y + line[1].y) / 2.0], color)
      end
    end

    # Each leaf with the way it turns, on the floor of the opening; a unit without hinges shows its outside only.
    def draw_facing(view, wall, opening)
      now = facing([wall, opening])
      view.line_stipple = ''
      if DoorLibrary.hinged?(type)
        view.drawing_color = Sketchup::Color.new(199, 120, 20)
        DoorLibrary.swings(wall[:flat], opening, now[:outward], now[:hinge], now[:swing], leaves([wall, opening])).each do |s|
          { s[:arc].each_cons(2) => 2, [[s[:hinge], s[:arc].last]] => 4 }.each do |lines, width|
            view.line_width = width
            lines.each { |a, b| (line = on_view(view, point(a), point(b))) && view.draw2d(GL_LINES, line) }
          end
        end
      end
      front = now[:outward].positive?
      far = front ? -450.0 : wall[:flat][:thickness] + 450
      name = on_view(view, *[far, far].map { |d| spot(wall, (opening[:from] + opening[:to]) / 2.0, opening[:sill], d) })
      write(view, now[:mirror] && type == CompanyDoors::TYPE ? 'Mặt ngoài, lật đối xứng' : 'Mặt ngoài', [name[0].x, name[0].y], Sketchup::Color.new(*INK)) if name
    end

    def write(view, text, (x, y), color)
      half = text.size * 4.5 + 6
      view.drawing_color = Sketchup::Color.new(255, 255, 255, 225)
      view.draw2d(GL_POLYGON, [[-half, -11], [half, -11], [half, 11], [-half, 11]].map { |dx, dy| Geom::Point3d.new(x + dx, y + dy, 0) })
      view.draw_text(Geom::Point3d.new(x, y - 9, 0), text, size: 11, bold: true, color: color, align: TextAlignCenter)
    end

    def label(opening)
      kind = opening[:kind] == 'window' ? 'Cửa sổ' : 'Cửa đi'
      wide = (opening[:to] - opening[:from]).round
      return "#{kind} tròn Ø#{wide}" if opening[:shape] == 'round'

      "#{kind} #{wide} x #{(opening[:head] - opening[:sill]).round}#{", vòm cao #{opening[:rise].round}" if opening[:shape] == 'arch'}"
    end

    def tell(text = nil)
      wall, opening, problem = @over
      Sketchup.status_text = if text then text
                             elsif problem then problem
                             elsif opening.nil? then 'Đưa chuột vào ô cửa, hoặc lên tường trống để khoét ô mới. Esc để thoát.'
                             elsif opening[:id] then "#{label(opening)}: bấm để dựng, Shift+bấm để dựng mọi ô cùng kích thước. Phím ← → đổi bên bản lề, ↑ ↓ đổi mặt tường."
                             elsif @held then "#{label(opening)}: đã giữ chỗ theo số vừa gõ. Bấm chuột hoặc Enter để dựng, Esc để bỏ."
                             else "#{label(opening)}: gõ khoảng cách rồi Enter, hoặc bấm để dựng. Phím ← → đổi bên bản lề, ↑ ↓ đổi mặt tường, Tab đo từ đầu kia."
                             end
      return unless fresh?(@over)

      gap = DoorLibrary.gaps(wall[:flat], openings_of(wall), opening)[measured(@over)]
      Sketchup.vcb_label = gap[1] == :wall ? 'Cách đầu tường' : 'Cách ô bên cạnh'
      Sketchup.vcb_value = "#{gap[0].round} mm"
    end
  end
end
