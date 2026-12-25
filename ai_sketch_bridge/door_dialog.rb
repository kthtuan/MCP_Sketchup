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
        js('toast', { 'ok' => ok, 'message' => text })
        Sketchup.status_text = "AI Sketch Bridge: #{text}"
        nil
      end

      def selection_changed
        return unless visible?

        UI.stop_timer(@selection_timer) if @selection_timer
        @selection_timer = UI.start_timer(SELECTION_DELAY, false) do
          @selection_timer = nil
          guard { push_selection } if visible?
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
        push_selection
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

      def request_for(choice)
        { 'type' => choice['type'], 'hinge' => choice['hinge'], 'swing' => choice['swing'], 'open_deg' => choice['open_deg'],
          'options' => choice['options'], 'opening_shape' => choice['opening_shape'], 'flip' => choice['flip'] }.reject { |_, v| v.nil? || v == '' }
      end

      # Plans for the missing specs, one background call after the other.
      def fetch(specs, &done)
        return done.call(nil) if specs.empty?

        named = specs.each_with_index.to_h { |s, i| ["U#{i + 1}", s] }
        step = lambda do
          AISketchBridge.run_plan_async('plan_doors', DoorLibrary.plan_arguments(named)) do |plan, error|
            next done.call(DoorLibrary.explain(error, named)) if error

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
        say((["Đã dựng #{done['placements'].size} cửa: #{kinds.first(6).join(', ')}. Ctrl+Z để trả lại."] + done['notes'].first(3)).join(' '))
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
        selected = model.selection.to_a
        AISketchBridge.ensure_root_editing_context(model)
        scene = AISketchBridge.door_scene(model)
        targets, skipped = AISketchBridge.door_targets(model, scene, { 'selection' => true, 'opening_shape' => data['opening_shape'] }, selected)
        # A door type goes to the doors of the selected walls only; single units may become anything.
        kind = AISketchBridge.door_selection(scene, selected)[:walls].empty? ? nil : data['kind']
        chosen = targets.select { |t| kind.nil? || t[:kind] == kind }
        chosen = with_same_size(scene, chosen) if data['how'] == 'same' && chosen.any? { |t| t[:wall] }
        if chosen.empty?
          return say(skipped.empty? ? 'Chưa chọn tường hay cửa nào có ô phù hợp. Chọn trong mô hình, hoặc bấm "Bấm ô cửa trên mô hình".' : skipped.first['reason'], false)
        end
        place(chosen, data)
      end

      # Tells the window what the buttons would work on, and shows the settings of a selected door.
      def push_selection
        model = Sketchup.active_model
        return js('setSelection', { 'doors' => 0, 'windows' => 0, 'filled' => 0 }) if model.selection.empty?

        scene = AISketchBridge.door_scene(model)
        picked = AISketchBridge.door_selection(scene, model.selection)
        rows = picked[:walls].flat_map { |w| w[:read][:state][:openings] }
        state = { 'walls' => picked[:walls].size, 'doors' => rows.count { |o| o[:kind] == 'door' }, 'windows' => rows.count { |o| o[:kind] == 'window' },
                  'filled' => picked[:doors].size }
        if picked[:doors].size == 1 && picked[:walls].empty?
          record = picked[:doors][0][:record]
          state.merge!('code' => record['code'], 'spec' => record['spec'])
        end
        js('setSelection', state)
      end

      def presets
        list = read_json(presets_file)
        list.is_a?(Array) ? list.select { |p| p.is_a?(Hash) && p['name'].is_a?(String) && p['type'].is_a?(String) } : []
      end

      def save_preset(choice)
        raise ArgumentError, 'Chọn một loại cửa trước khi lưu mẫu.' unless choice['type']

        name = UI.inputbox(['Tên mẫu:'], [''], 'Lưu mẫu cửa của công ty')
        name = name && name.first.to_s.strip[0, 60]
        return if name.nil? || name.empty?

        list = presets.reject { |p| p['name'] == name }
        raise ArgumentError, "Tối đa #{MAX_PRESETS} mẫu." if list.size >= MAX_PRESETS

        write_json(presets_file, list << { 'name' => name }.merge(request_for(choice).reject { |k, _| k == 'flip' }))
        js('setPresets', presets)
        say("Đã lưu mẫu #{name}.")
      end

      def drop_preset(name)
        write_json(presets_file, presets.reject { |p| p['name'] == name })
        js('setPresets', presets)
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
      end
    end

    class SelectionWatch < Sketchup::SelectionObserver
      def onSelectionBulkChange(_selection) = DoorDialog.selection_changed
      def onSelectionCleared(_selection) = DoorDialog.selection_changed
    end
  end

  # Click an opening to put the chosen type in it; Shift+click takes every opening of that size.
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
      return DoorDialog.say('Bấm vào trong một ô cửa của tường thẳng.', false) unless found

      wall, opening = found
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

      wall, opening = @over
      view.drawing_color = Sketchup::Color.new(232, 163, 61, 110)
      quad = corners(wall, opening)
      view.draw(GL_POLYGON, quad)
      view.drawing_color = Sketchup::Color.new(36, 59, 74)
      view.line_width = 3
      view.draw(GL_LINE_LOOP, quad)
      view.tooltip = label(opening)
    end

    def getExtents
      box = Geom::BoundingBox.new
      box.add(corners(*@over)) if @over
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
      found = DoorLibrary.hit(@flat, [eye.x.to_mm, eye.y.to_mm, eye.z.to_mm], [dir.x.to_f, dir.y.to_f, dir.z.to_f])
      found && [@scene[:walls][found[0]], found[1]]
    end

    def same?(a, b)
      a.nil? ? b.nil? : !b.nil? && a[0].equal?(b[0]) && a[1][:id] == b[1][:id]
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
      Sketchup.status_text = @over ? "#{label(@over[1])}: bấm để dựng, Shift+bấm để dựng mọi ô cùng kích thước." : 'Đưa chuột vào ô cửa rồi bấm. Esc để thoát.'
    end
  end
end
