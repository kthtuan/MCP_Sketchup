require 'json'

module AISketchBridge
  # Extensions > AI Sketch Bridge > 2D Plan...: walls, columns, beams, slabs and openings drawn in plan (ui/plan.html).
  # The drawing is one list of parts, kept in the .skp. Build draws only the parts that changed since the last build,
  # and parts changed by hand in 3D are never drawn over without asking. Grid lines stay in the panel.
  # Reading and comparing are plain Ruby: tests/test_plan2d.rb.
  module Plan2d
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[Watcher KEY BUILT_KEY HOUSE TITLE PANEL_KEYS WORDS].each { |c| remove_const(c) if const_defined?(c, false) }
    KEY = 'plan2d'
    BUILT_KEY = 'plan2d_built'
    HOUSE = 'PLAN-2D'
    TITLE = 'Bảng vẽ 2D'.freeze
    # Only the panel uses these keys of a part.
    PANEL_KEYS = %w[kind].freeze
    # The messages of the drawing tools as the panel says them.
    WORDS = {
      /starts below slab (\S+) and runs through it\. .*?as a wall of its own\./ => 'bắt đầu dưới sàn \1 và chạy xuyên sàn. Cho tường bắt đầu từ mặt sàn, phần dưới vẽ thành tường riêng.',
      /Nothing was drawn\. Correct these first: / => 'Chưa dựng được. ',
      /runs into a column\. Move it or the column\./ => 'đang đè lên cột. Dời cửa hoặc dời cột.',
      /only (-?\d+) mm of it is left under the slab\. height_mm of a beam counts from the top of the slab\./ => 'dầm chỉ còn \1 mm dưới sàn. Chiều cao dầm tính cả sàn.',
      /(\S+) and (\S+) overlap: \S+ does not cross its whole width\./ => '\1 và \2 chồng nhau: \2 không cắt hết bề rộng.',
      /slab (\S+) covers only part of its width\./ => 'sàn \1 chỉ phủ một phần bề rộng dầm.',
      /beam (\S+) covers only part of its thickness, the whole wall ends under it\./ => 'dầm \1 chỉ phủ một phần bề dày, cả tường dừng dưới dầm.',
      /openings (.+?) overlap or leave the wall\. / => 'cửa \1 đè nhau hoặc ra ngoài tường. ',
      /(\S+ [\d-]+) and (\S+ [\d-]+) overlap\./ => '\1 và \2 đè nhau.',
      /must leave at least 1 mm of wall at both ends\./ => 'phải cách đầu tường ít nhất 1 mm.',
      /does not lie in wall (\S+)\./ => 'không nằm trong tường \1.',
      /is only (-?\d+) mm high\./ => 'chỉ cao \1 mm.',
      /opening ([\d-]+) is not there/ => 'mất ô cửa \1', /opening ([\d-]+) is not in the plan/ => 'có thêm ô cửa \1', /opening ([\d-]+):/ => 'ô cửa \1:',
      /\bleft\b/ => 'mặt trái', /\bright\b/ => 'mặt phải', /\bfront\b/ => 'mặt trước', /\bback\b/ => 'mặt sau', /\bbottom\b/ => 'đáy', /\btop\b/ => 'đỉnh',
      /\bfrom ([+-])/ => 'đầu \1', /\bto ([+-])/ => 'cuối \1', /\bsill\b/ => 'bậu', /\bhead\b/ => 'đỉnh cửa'
    }.freeze

    # SketchUp tells it about Undo, Redo and Save.
    class Watcher < (defined?(Sketchup::ModelObserver) ? Sketchup::ModelObserver : Object)
      def onTransactionUndo(_model)
        UI.start_timer(0, false) { Plan2d.undone }
      end

      def onTransactionRedo(_model)
        UI.start_timer(0, false) { Plan2d.undone }
      end

      # What was drawn since the last build is saved with the file.
      def onPreSaveModel(model)
        Plan2d.before_save(model)
      end
    end

    class << self
      def bodies(doc)
        raise ArgumentError, 'Bản vẽ 2D bị hỏng.' unless doc.is_a?(Hash) && doc['parts'].is_a?(Array) && doc['storeys'].is_a?(Array)

        parts = doc['parts'].map { |p| p.reject { |k, _| PANEL_KEYS.include?(k) } }
        return [[], []] if parts.empty?

        plan = WallPlan.read(parts, doc['storeys'], {}, [0, 0], fit: true)
        [plan[:bodies], plan[:notes]]
      end

      def said(text)
        WORDS.reduce(text.to_s) { |all, (from, to)| all.gsub(from, to) }
      end

      # One text per part: the same text means the same solid.
      def print_of(body)
        JSON.generate(body.map { |k, v| [k.to_s, v] })
      end

      # What a build has to do. built: id => text of the last build, changed: ids changed by hand in 3D.
      def steps(prints, built, changed, mode)
        held = mode == 'keep' ? changed : []
        again = mode == 'replace' ? changed : []
        draw = prints.keys.select { |id| !held.include?(id) && (built[id] != prints[id] || again.include?(id)) }
        gone = built.keys - prints.keys - held
        { draw: draw, erase: gone + draw.select { |id| built.key?(id) }, gone: gone }
      end

      def stored(model, key)
        raw = model.get_attribute(PlanCheck::DICT, key)
        value = raw.is_a?(String) && !raw.empty? ? JSON.parse(raw) : nil
        value.is_a?(Hash) ? value : nil
      rescue JSON::ParserError
        nil
      end

      def store(model, key, value)
        model.set_attribute(PlanCheck::DICT, key, JSON.generate(value))
      end

      # id => what is different now, for parts the last build drew.
      def changed_by_hand(model, rows)
        rows.each_with_object({}) do |entry, out|
          entity = model.find_entity_by_persistent_id(entry['entity'].to_i)
          tr = entity && axes_of(entity)
          next out[entry['id']] = 'đã bị xóa hoặc đưa ra khỏi nhóm' unless tr

          box = AISketchBridge.world_bounds_mm(entity, tr)
          wall = entry['openings'].any? ? AISketchBridge.read_wall(entity, tr) : nil
          now = { box: box['min'] + box['max'], openings: wall && PlanCheck.openings(WallOpenings.rows(wall[:state][:openings])) }
          list = PlanCheck.differences(entry, now)
          out[entry['id']] = said(list.join('; ')) if list.any?
        end
      end

      # The axes a part is drawn in, seen from the house: moving the whole house changes nothing. nil outside the house.
      # Only the groups around the part are read, so a stroke costs the same in a small and a large model.
      def axes_of(entity)
        tr = IDENTITY
        up = entity.parent
        while up.is_a?(Sketchup::ComponentDefinition)
          around = up.instances.first
          return nil unless around
          return tr if around.name == HOUSE && around.parent.is_a?(Sketchup::Model)

          tr = around.transformation * tr
          up = around.parent
        end
        nil
      end

      # Returns { changed: } when the user has to choose first, or { drawn:, erased:, kept:, notes: }.
      # mode 'live' follows every stroke: it looks only at the parts the stroke touches, leaves those changed by hand
      # as they are, draws the rest, and gives the ones that are not in kept yet as changed: too.
      def build(model, doc, mode = '', kept = [])
        AISketchBridge.ensure_root_editing_context(model)
        list, notes = bodies(doc)
        prints = list.to_h { |b| [b[:id], print_of(b)] }
        built = stored(model, BUILT_KEY) || {}
        rows = PlanCheck.stored(model).select { |e| e['house'] == HOUSE && built.key?(e['id']) }
        live = mode == 'live'
        touched = live ? steps(prints, built, [], '')[:erase] : built.keys
        changed = changed_by_hand(model, rows.select { |e| touched.include?(e['id']) })
        ask = live ? changed.reject { |id, _| kept.include?(id) } : changed
        ask = ask.map { |id, what| { 'id' => id, 'what' => what } }
        return { changed: ask } if ask.any? && !live && !%w[keep replace].include?(mode)

        asked = live && ask.any? ? { changed: ask } : {}

        mode = 'keep' if live
        todo = steps(prints, built, changed.keys, mode)
        # Grid lines and the like: no step to undo in SketchUp for something that does not show there.
        return { drawn: 0, erased: 0, kept: changed.keys, notes: notes, open: [], unsaved: true }.merge(asked) if live && todo[:draw].empty? && todo[:erase].empty?

        specs = AISketchBridge.structure_specs(list.select { |b| todo[:draw].include?(b[:id]) }, [HOUSE])
        old = rows.select { |e| todo[:erase].include?(e['id']) }.to_h { |e| [e['id'], model.find_entity_by_persistent_id(e['entity'].to_i)] }.compact
        model.start_operation('Build 2D Plan', true)
        begin
          made = specs.group_by { |_, _, path| path }.flat_map do |path, some|
            target = AISketchBridge.resolve_parent_path_entities(model, path)
            some.map { |b, spec, _| [b, AISketchBridge.extrude_group(model, target, spec, []), spec] }
          end
          # A colour put on the whole part stays on the part that replaces it.
          made.each { |b, group, _| group.material = old[b[:id]].material if old[b[:id]]&.material }
          old.each_value { |e| e.erase! if e.valid? }
          PlanCheck.forget(model, HOUSE, todo[:gone]) if todo[:gone].any?
          PlanCheck.remember(model, made.map { |b, group, spec| AISketchBridge.structure_entry(b, group, spec, HOUSE, [0, 0]) }) if made.any?
          store(model, BUILT_KEY, built.reject { |id, _| todo[:gone].include?(id) }.merge(prints.slice(*todo[:draw])))
          store(model, KEY, doc)
          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end
        show(model) if built.empty? && made.any?
        { drawn: made.size, erased: todo[:gone].size, kept: mode == 'keep' ? changed.keys : [], notes: notes, open: made.reject { |_, g, _| g.manifold? }.map { |b, _, _| b[:id] } }.merge(asked)
      end

      # The first parts may lie outside of what the view shows.
      def show(model)
        house = model.entities.grep(Sketchup::Group).find { |g| g.name == HOUSE }
        model.active_view.zoom(house) if house
      end

      # ---- the window
      def open
        if @dialog && @dialog.visible?
          @dialog.bring_to_front
          return
        end
        @doc = nil
        @kept = []
        @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_Plan2d', scrollable: false, resizable: true,
                                     width: 1100, height: 760, min_width: 640, min_height: 420, style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.add_action_callback('ready') { |_c| guard { load_plan } }
        @dialog.add_action_callback('save') { |_c, json| guard { @doc = JSON.parse(json) if same_model? } }
        @dialog.add_action_callback('build') { |_c, json, mode| guard { build_now(JSON.parse(json), mode.to_s) } }
        @dialog.set_on_closed { keep_drawing }
        @dialog.set_file(File.join(EXTENSION_ROOT, 'ui', 'plan.html'))
        @dialog.show
      end

      # Called a moment after Undo or Redo: SketchUp must be done with it first.
      def undone
        return unless @dialog && @dialog.visible? && @model && @model.valid?

        # Undo of something else in the model leaves the panel alone.
        now = built_text
        return if now == @seen

        @seen = now
        @doc = nil
        js('follow', stored(@model, KEY))
      end

      def before_save(model)
        return unless @doc && model == @model

        # Part of the step before it, so Undo is not spent on something that does not show.
        # The drawing stays here as well, in case that step is undone.
        model.start_operation('Save 2D Plan', true, false, true)
        store(model, KEY, @doc)
        model.commit_operation
      end

      private

      # What the last build drew, as the file has it: Undo of a build changes it, Undo of anything else does not.
      def built_text
        @model.get_attribute(PlanCheck::DICT, BUILT_KEY)
      end

      def load_plan
        watch(false)
        @model = Sketchup.active_model
        watch(true)
        @seen = built_text
        js('setPlan', stored(@model, KEY))
      end

      # The panel belongs to the file it was opened in.
      def same_model?
        return true if @model && @model.valid? && @model == Sketchup.active_model

        raise ArgumentError, 'Bảng này thuộc file khác. Đóng bảng rồi mở lại để vẽ cho file đang mở.'
      end

      def build_now(doc, mode)
        same_model?
        @doc = doc
        live = mode == 'live'
        result = build(@model, doc, mode, @kept)
        return js('askChanged', { 'list' => result[:changed] }) if result[:changed] && !live

        @doc = nil unless result[:unsaved]
        @seen = built_text
        @kept = live ? @kept | result[:kept] : result[:kept]
        if live
          js('drawn', live_text(result))
          # Asked once per part; strokes elsewhere go on, and Build asks again.
          js('askChanged', { 'list' => result[:changed], 'live' => true }) if result[:changed]
          return
        end

        text = "Đã dựng #{result[:drawn]} khối"
        text += ", xóa #{result[:erased]} khối" if result[:erased].positive?
        text += ", giữ #{result[:kept].size} khối sửa tay" if result[:kept].any?
        text = 'Mô hình đã đúng với bảng, không có gì phải dựng lại' if (result[:drawn] + result[:erased] + result[:kept].size).zero?
        text += ". Khối hở: #{result[:open].first(5).join(', ')}" if result[:open].any?
        text += ". Cần xem lại: #{said(result[:notes].first(2).join(' ')).chomp('.')}" if result[:notes].any?
        js('told', { 'text' => "#{text}." })
      end

      def live_text(result)
        return "Khối hở: #{result[:open].first(5).join(', ')}." if result[:open].any?

        return "Cần xem lại: #{said(result[:notes].first(2).join(' '))}" if result[:notes].any?

        result[:kept].any? ? "Giữ nguyên #{result[:kept].first(5).join(', ')} đã sửa tay trong 3D. Bấm Dựng 3D để chọn lại." : ''
      end

      # Undo and Redo in SketchUp take the drawing of that moment back into the panel.
      def watch(on)
        @model.remove_observer(@observer) if @observer && @model && @model.valid?
        @observer = on ? Watcher.new : nil
        @model.add_observer(@observer) if on
      end

      # What was drawn since the last build goes into the file when the panel closes.
      def keep_drawing
        doc = @doc
        watch(false)
        @doc = nil
        @dialog = nil
        return unless doc && doc != (@model && @model.valid? ? stored(@model, KEY) : nil) && @model && @model.valid? && @model == Sketchup.active_model

        @model.start_operation('Save 2D Plan', true)
        store(@model, KEY, doc)
        @model.commit_operation
      end

      def guard
        yield
      rescue StandardError => e
        js('told', { 'text' => said(e.message), 'bad' => true })
      end

      def js(name, data)
        @dialog&.execute_script("#{name}(#{JSON.generate(data)})")
      end
    end
  end
end
