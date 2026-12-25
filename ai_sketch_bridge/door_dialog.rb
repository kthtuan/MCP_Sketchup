require 'json'
require 'fileutils'

module AISketchBridge
  # Extensions > AI Sketch Bridge > Doors and Windows...: pictures of the types, a few settings, and
  # three ways to use them: click openings in the model, fill the selected walls, or change the
  # selected doors. The server is asked in the background; the click or button is the user's yes.
  module DoorDialog
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TITLE SELECTION_DELAY MAX_PRESETS].each { |c| remove_const(c) if const_defined?(c, false) }
    TITLE = 'Thư viện cửa'.freeze
    SELECTION_DELAY = 0.4
    MAX_PRESETS = 60

    class << self
      def open
        if @dialog && @dialog.visible?
          @dialog.bring_to_front
          return
        end
        @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_Doors', scrollable: true, resizable: true,
                                     width: 560, height: 760, min_width: 420, min_height: 420, style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.add_action_callback('ready') { |_c| guard { start } }
        @dialog.add_action_callback('choose') { |_c, json| guard { @choice = JSON.parse(json) } }
        @dialog.add_action_callback('pick') { |_c, json| guard { pick(JSON.parse(json)) } }
        @dialog.add_action_callback('apply') { |_c, json| guard { apply(JSON.parse(json)) } }
        @dialog.add_action_callback('save_preset') { |_c, json| guard { save_preset(JSON.parse(json)) } }
        @dialog.add_action_callback('find') { |_c| guard { find_doors } }
        @dialog.add_action_callback('company_folder') { |_c| guard { choose_folder } }
        @dialog.add_action_callback('company_path') { |_c, path| guard { use_folder(path) } }
        @dialog.add_action_callback('company_up') { |_c| guard { use_folder(CompanyDoors.above) } }
        @dialog.add_action_callback('company_refresh') { |_c| guard { push_company } }
        @dialog.add_action_callback('company_file') { |_c, rel| guard { company_file(rel) } }
        @dialog.add_action_callback('company_info') { |_c, json| guard { company_info(JSON.parse(json)) } }
        @dialog.add_action_callback('drop_preset') { |_c, name| guard { drop_preset(name) } }
        @dialog.add_action_callback('connection') { |_c| ConnectionDialog.open }
        @dialog.set_on_closed { closed }
        @dialog.set_file(File.join(EXTENSION_ROOT, 'ui', 'doors.html'))
        @dialog.show
      end

      def visible?
        !@dialog.nil? && @dialog.visible?
      end

      # The type and settings chosen in the window now.
      def choice
        @choice || {}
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
      def place(targets, choice, &done)
        return say('Đang chờ máy chủ, thử lại sau vài giây.', false) if @working

        model = Sketchup.active_model
        AISketchBridge.ensure_root_editing_context(model)
        ask = request_for(choice)
        targets.each { |t| AISketchBridge.door_settle(t, {}, ask) }
        targets = targets.select { |t| t[:spec] }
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
              # Turning a unit round is meant once, not with every click that follows.
              choice.delete('flip')
              js('flipDone', true)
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
        js('setPresets', presets)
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

      # A file was chosen: the opening it is made for, from the office or measured now.
      def company_file(rel)
        found = CompanyDoors.study(Sketchup.active_model, rel, known_types)
        # Several doors are told apart by what was read; for one, what the office says of it comes first.
        info = found[:doors].size > 1 ? found[:doors][0].slice('width_mm', 'height_mm', 'kind') : CompanyDoors.info(rel) || CompanyDoors.guess(rel, found[:bounds])
        js('setCompanyInfo', info.merge('file' => rel, 'doors' => found[:doors]))
      rescue StandardError => e
        js('setCompanyInfo', { 'file' => rel, 'failed' => e.message })
        say(e.message, false)
      end

      def company_info(row)
        CompanyDoors.remember(row['file'], row['width_mm'], row['height_mm'], row['kind'], row['shape'])
        say("Đã ghi kích thước ô của mẫu #{File.basename(row['file'], '.*')} cho cả công ty.")
      end

      def request_for(choice)
        choice.slice(*DoorLibrary::OPENING_KEYS).merge(
          'type' => choice['type'], 'hinge' => choice['hinge'], 'swing' => choice['swing'], 'open_deg' => choice['open_deg'],
          'options' => choice['options'], 'flip' => choice['flip'], 'stand' => choice['stand']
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
        state = { 'walls' => found[:walls].size, 'doors' => rows.count { |o| o[:kind] == 'door' }, 'windows' => rows.count { |o| o[:kind] == 'window' },
                  'filled' => found[:doors].size }
        if found[:doors].size == 1 && found[:walls].empty?
          record = found[:doors][0][:record]
          state.merge!('code' => record['code'], 'spec' => record['spec'])
        end
        js('setSelection', state)
      end

      # Those of the office first, then those kept on this computer only.
      def presets
        office = CompanyDoors.presets.map { |p| p.merge('shared' => true) }
        office + own_presets.reject { |p| office.any? { |o| o['name'] == p['name'] } }
      end

      def own_presets
        list = read_json(presets_file)
        list.is_a?(Array) ? list.select { |p| p.is_a?(Hash) && p['name'].is_a?(String) && p['type'].is_a?(String) } : []
      end

      def save_preset(choice)
        raise ArgumentError, 'Chọn một loại cửa trước khi lưu mẫu.' unless choice['type']
        raise ArgumentError, 'Cửa từ file .skp đã nằm trong thư mục của công ty, không cần lưu mẫu.' if choice['type'] == CompanyDoors::TYPE

        # Cancel answers false, not nil.
        answer = UI.inputbox(['Tên mẫu:'], [choice['title'].to_s], 'Lưu mẫu cửa của công ty')
        name = answer ? answer.first.to_s.strip[0, 60] : ''
        return if name.empty?

        shared = !CompanyDoors.folder.nil?
        list = (shared ? CompanyDoors.presets : own_presets).reject { |p| p['name'] == name }
        raise ArgumentError, "Tối đa #{MAX_PRESETS} mẫu." if list.size >= MAX_PRESETS

        list << { 'name' => name }.merge(request_for(choice).reject { |k, _| %w[flip stand width_mm height_mm sill_mm].include?(k) })
        shared ? CompanyDoors.presets = list : write_json(presets_file, list)
        js('setPresets', presets)
        say(shared ? "Đã lưu mẫu #{name} vào thư mục của công ty." : "Đã lưu mẫu #{name} trên máy này.")
      end

      def drop_preset(name)
        if CompanyDoors.presets.any? { |p| p['name'] == name }
          return unless UI.messagebox("Xóa mẫu #{name} trong thư mục chung của công ty? Mọi máy sẽ mất mẫu này.", MB_YESNO) == IDYES

          CompanyDoors.presets = CompanyDoors.presets.reject { |p| p['name'] == name }
        else
          write_json(presets_file, own_presets.reject { |p| p['name'] == name })
        end
        js('setPresets', presets)
      end

      def known_types
        list = read_json(types_file)
        list.is_a?(Array) ? list : []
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
  # Click solid wall to cut an opening there and put the type in it, in one Undo.
  class DoorTool
    def activate
      read
      @view = Sketchup.active_model.active_view
      tell
      @view.invalidate
    end

    def deactivate(view)
      view.invalidate
    end

    def resume(view)
      tell
      view.invalidate
    end

    def onCancel(_reason, _view)
      Sketchup.active_model.select_tool(nil)
    end

    def onMouseMove(_flags, x, y, view)
      found = at(x, y, view)
      return if same?(found, @over)

      @over = found
      tell
      view.invalidate
    end

    def onLButtonUp(flags, x, y, view)
      found = at(x, y, view)
      return DoorDialog.say('Bấm vào ô cửa hoặc lên một bức tường thẳng.', false) unless found

      wall, opening, problem = found
      return DoorDialog.say(problem, false) if problem

      if opening[:id].nil?
        return DoorDialog.place([AISketchBridge.door_new_target(@scene, wall, opening)], DoorDialog.choice) do
          read
          view.invalidate
        end
      end

      unless opening[:shape] || DoorDialog.choice['opening_shape']
        return DoorDialog.say('Ô này có hình tự do, không phải chữ nhật, vòm một cung hay tròn. Chọn "Dạng ô" để đổi hình ô, rồi bấm lại.', false)
      end

      target = AISketchBridge.door_target(@scene, wall, opening)
      list = (flags & CONSTRAIN_MODIFIER_MASK).zero? ? [target] : DoorDialog.with_same_size(@scene, [target])
      other = !target[:door] && AISketchBridge.door_occupant(@scene, target)
      return DoorDialog.say("Ô này đã có '#{other.name.empty? ? other.definition.name : other.name}'. Xóa khối đó trước.", false) if other

      DoorDialog.place(list, DoorDialog.choice) do
        read
        view.invalidate
      end
    end

    def draw(view)
      return unless @over

      wall, opening, problem = @over
      return unless opening

      view.drawing_color = problem ? Sketchup::Color.new(200, 60, 50, 110) : opening[:id] ? Sketchup::Color.new(232, 163, 61, 110) : Sketchup::Color.new(60, 140, 200, 110)
      quad = corners(wall, opening)
      view.draw(GL_POLYGON, quad)
      view.drawing_color = Sketchup::Color.new(36, 59, 74)
      view.line_width = 3
      view.draw(GL_LINE_LOOP, quad)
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
      @flat = @scene[:walls].map { |w| { flat: w[:flat], openings: w[:read][:state][:openings] } }
      @over = nil
    end

    def at(x, y, view)
      eye, dir = view.pickray(x, y)
      found = DoorLibrary.wall_hit(@flat, [eye.x.to_mm, eye.y.to_mm, eye.z.to_mm], [dir.x.to_f, dir.y.to_f, dir.z.to_f])
      return unless found

      wall = @scene[:walls][found[0]]
      found[1] ? [wall, found[1], nil] : [wall, *new_opening(wall, found[2])]
    end

    # The opening a click on solid wall would cut, as it will look, and why it cannot be there.
    def new_opening(wall, along)
      choice = DoorDialog.choice
      size = %w[width_mm height_mm sill_mm].to_h { |k| [k, choice[k] || (choice['cut'] || {})[k]] }
      return [nil, 'Chọn một loại cửa trong danh mục trước.'] unless size['width_mm'] && size['height_mm']

      state = wall[:read][:state]
      from = DoorLibrary.jamb_near(wall[:flat], along, size['width_mm'])
      return [nil, "Tường này ngắn hơn ô rộng #{size['width_mm'].round}."] unless from

      fresh = WallOpenings.fresh(from, size['width_mm'], size['height_mm'], size['sill_mm'], state[:base])
      fresh = WallOpenings.adjusted(fresh, nil, nil, choice['sill_mm'], choice['opening_shape'], state[:base])
      other = state[:openings].find { |o| fresh[:from] < o[:to] + 50 && o[:from] < fresh[:to] + 50 && fresh[:sill] < o[:head] + 50 && o[:sill] < fresh[:head] + 50 }
      problem = if other then 'Chỗ này đè lên ô đã có. Dời chuột sang chỗ tường trống.'
                elsif fresh[:head] > wall[:flat][:height] - 20 then "Ô cao tới #{fresh[:head].round}, tường chỉ cao #{wall[:flat][:height].round}. Nhập chiều cao ô nhỏ hơn."
                end
      [fresh, problem]
    rescue ArgumentError => e
      [nil, e.message]
    end

    def same?(a, b)
      return a.nil? && b.nil? unless a && b

      key = ->(o) { o && [o[:id], o[:from], o[:head]] }
      a[0].equal?(b[0]) && key.call(a[1]) == key.call(b[1]) && a[2] == b[2]
    end

    def corners(wall, opening)
      o, a = wall[:flat].values_at(:origin, :along)
      box = [[opening[:from], opening[:sill]], [opening[:to], opening[:sill]], [opening[:to], opening[:head]], [opening[:from], opening[:head]]]
      (%w[arch round].include?(opening[:shape]) ? opening[:ring] : box).map do |u, v|
        Geom::Point3d.new((o[0] + a[0] * u).mm, (o[1] + a[1] * u).mm, (o[2] + v).mm)
      end
    end

    def label(opening)
      kind = opening[:kind] == 'window' ? 'Cửa sổ' : 'Cửa đi'
      wide = (opening[:to] - opening[:from]).round
      return "#{kind} tròn Ø#{wide}" if opening[:shape] == 'round'

      "#{kind} #{wide} x #{(opening[:head] - opening[:sill]).round}#{", vòm cao #{opening[:rise].round}" if opening[:shape] == 'arch'}"
    end

    def tell
      _, opening, problem = @over
      Sketchup.status_text = if problem then problem
                             elsif opening.nil? then 'Đưa chuột vào ô cửa, hoặc lên tường trống để khoét ô mới. Esc để thoát.'
                             elsif opening[:id] then "#{label(opening)}: bấm để dựng, Shift+bấm để dựng mọi ô cùng kích thước."
                             else "Ô mới #{label(opening)}, cách đầu tường #{opening[:from].round}: bấm để khoét và dựng."
                             end
    end
  end
end
