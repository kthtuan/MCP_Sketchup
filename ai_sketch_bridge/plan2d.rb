require 'json'

module AISketchBridge
  # Extensions > AI Sketch Bridge > 2D Plan...: walls, columns, beams, slabs and openings drawn in plan (ui/plan.html).
  # The drawing is one list of parts, kept in the .skp. Build draws only the parts that changed since the last build,
  # and parts changed by hand in 3D are never drawn over without asking. Grid lines stay in the panel.
  # Reading and comparing are plain Ruby: tests/test_plan2d.rb.
  module Plan2d
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[Watcher KEY BUILT_KEY HOUSE TITLE PANEL_KEYS TYPES_PREF UNDER_PREF WORDS].each { |c| remove_const(c) if const_defined?(c, false) }
    KEY = 'plan2d'
    BUILT_KEY = 'plan2d_built'
    HOUSE = 'PLAN-2D'
    TITLE = 'Bảng vẽ 2D'.freeze
    # Only the panel uses these keys of a part.
    PANEL_KEYS = %w[kind].freeze
    TYPES_PREF = 'plan_types_file'
    UNDER_PREF = 'plan_underlay_folder'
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
      /Hole (\d+) is not fully inside the profile\. .*?points_mm\./ => 'lỗ thứ \1 nằm ngoài sàn.', /Holes must not touch each other or the profile edge\./ => 'lỗ chạm mép sàn hoặc chạm nhau.',
      /The file is larger than (\d+) MB\./ => 'File nặng quá \1 MB. Tách riêng mặt bằng cần lót ra một file.',
      /Profile edges intersect\./ => 'các cạnh cắt nhau.', /Profile edge doubles back\./ => 'có cạnh chạy ngược lại.',
      /(\S+) is already in the drawing: use change, or another id\./ => 'Tên \1 đã có trên bảng. Đổi tên hoặc xóa phần đó rồi nhận lại.',
      /(\S+): "in" must name a wall of the drawing\./ => '\1: tường chứa cửa này không còn trên bảng.',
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

      # What a build would refuse is refused before the panel shows it.
      def check(doc)
        AISketchBridge.structure_specs(bodies(doc)[0], [HOUSE])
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

      # ---- AI clients
      # The drawing as it is now, also what is not built yet.
      def current(model)
        @doc && model == @model && visible? ? @doc : stored(model, KEY)
      end

      def visible?
        !@dialog.nil? && @dialog.visible?
      end

      def read(model)
        doc = current(model)
        rows = PlanCheck.stored(model).select { |e| e['house'] == HOUSE }
        out = { 'plan' => doc && doc.slice('storeys', 'grids', 'types', 'parts'), 'group' => HOUSE, 'panel_open' => visible? }
        # origin_mm places what read_drawing finds in a DXF on the same spot as the panel does.
        under = ((doc && doc['under']) || []).map { |u| u.slice('storey', 'path', 'page', 'title').merge('origin_mm' => [-u['x'], -u['y']], 'scaled_by' => u['mm']) }
        out['underlays'] = under if under.any?
        out['section_lines'] = doc['cuts'] if doc && doc['cuts'].is_a?(Array) && doc['cuts'].any?
        by_hand = changed_by_hand(model, rows)
        out['changed_in_3d'] = by_hand if by_hand.any?
        out['proposal'] = @proposal.slice('status', 'note', 'added', 'changed', 'removed', 'underlays') if @proposal && @proposal['model'] == model.object_id
        out['next_step'] = doc ? 'edit_plan2d changes it by id. Sizes are mm; a beam or slab of a storey carries the floor of that storey.' : 'There is no drawing yet. edit_plan2d starts one: send storeys and add.'
        out
      end

      # The changes wait in the panel, dashed, until the user takes them; with auto-approve on they are drawn at once.
      def edit(model, request)
        raise ArgumentError, 'The 2D plan panel belongs to another open file. Ask the user to close it first.' if visible? && @model != model

        ops = request.slice(*PlanEdit::KEYS)
        Array(ops['underlays']).each { |u| Underlay.path_of(u['path']) if u.is_a?(Hash) && !Underlay.elsewhere?(u['path']) }
        doc, did = PlanEdit.merge(current(model), ops)
        check(doc)
        @proposal = nil
        if AISketchBridge.auto_approve?
          # Undo of what follows comes back to the drawing of the user, with the strokes that are not built.
          store_only(model, @doc) if visible? && @doc && @doc != stored(model, KEY)
          result = build(model, doc, 'live', @kept || [])
          @doc = result[:unsaved] ? doc : nil if visible?
          store_only(model, doc) if result[:unsaved] && !visible?
          @seen = model.get_attribute(PlanCheck::DICT, BUILT_KEY) if visible?
          js('take', { 'doc' => doc, 'built' => true }) if visible?
          out = { 'status' => 'drawn', 'drawn' => result[:drawn], 'erased' => result[:erased], 'to_look_at' => result[:notes], 'not_solid' => result[:open] }
          out['kept_as_changed_in_3d'] = result[:kept] if result[:kept].any?
          return out.merge(did)
        end

        @proposal = { 'status' => 'waiting', 'note' => request['note'].to_s[0, 400], 'ops' => ops, 'doc' => doc, 'model' => model.object_id }.merge(did)
        visible? ? push_proposal : open
        { 'status' => 'waiting_for_user', 'next_step' => 'Nothing is drawn yet: the changes are shown dashed in the 2D plan panel. Ask the user to take or decline them there, then call read_plan2d: proposal.status says accepted or declined. A new edit_plan2d replaces a proposal that still waits.' }.merge(did)
      end

      # ---- the window
      def open
        return @dialog.bring_to_front if visible?

        @doc = nil
        @before_cut = nil
        @kept = []
        @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_Plan2d', scrollable: false, resizable: true,
                                     width: 1100, height: 760, min_width: 640, min_height: 420, style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.add_action_callback('ready') { |_c| guard { load_plan } }
        @dialog.add_action_callback('save') { |_c, json| guard { @doc = JSON.parse(json) if same_model? } }
        @dialog.add_action_callback('build') { |_c, json, mode| guard { build_now(JSON.parse(json), mode.to_s) } }
        @dialog.add_action_callback('accept') { |_c, json| guard { accept(JSON.parse(json)) } }
        @dialog.add_action_callback('decline') { |_c| @proposal['status'] = 'declined' if @proposal }
        @dialog.add_action_callback('save_types') { |_c, json| guard { save_types(JSON.parse(json)) } }
        @dialog.add_action_callback('pick_under') { |_c| guard { pick_under } }
        @dialog.add_action_callback('load_under') { |_c, path, page, asked| guard { load_under(path, page.to_i, asked) } }
        @dialog.add_action_callback('read_under') { |_c, json| guard { read_under(JSON.parse(json)) } }
        @dialog.add_action_callback('find_plans') { |_c, path| guard { find_plans(path, true) } }
        @dialog.add_action_callback('lay_out') { |_c, json| guard { lay_out(JSON.parse(json)) } }
        @dialog.add_action_callback('cut') { |_c, json| guard { cut(JSON.parse(json)) } }
        @dialog.add_action_callback('cut_scene') { |_c, id| guard { cut_scene(id) } }
        @dialog.add_action_callback('drop_cut') { |_c, id| guard { drop_cut(id) } }
        @dialog.add_action_callback('uncut') { |_c| guard { uncut } }
        @dialog.add_action_callback('load_types') { |_c, json| guard { load_types(JSON.parse(json)) } }
        @dialog.set_on_closed { keep_drawing }
        @dialog.set_file(File.join(EXTENSION_ROOT, 'ui', 'plan.html'))
        @dialog.show
      end

      # Called a moment after Undo or Redo: SketchUp must be done with it first.
      def undone
        return unless visible? && @model && @model.valid?

        # Undo of something else in the model leaves the panel alone.
        now = built_text
        return if now == @seen

        @seen = now
        @doc = nil
        js('follow', stored(@model, KEY))
      end

      def before_save(model)
        return unless @doc && model == @model && @doc != stored(model, KEY)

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
        doc = stored(@model, KEY)
        js('companyTypes', company_types) unless doc
        js('setPlan', doc)
        push_proposal
      end

      def push_proposal
        return unless @proposal && @proposal['status'] == 'waiting' && @proposal['model'] == @model.object_id

        js('propose', @proposal.slice('title', 'note', 'doc', 'added', 'changed', 'removed', 'underlays'))
      end

      # Merged again with what the user has drawn since the AI sent it.
      def accept(doc)
        same_model?
        return unless @proposal && @proposal['status'] == 'waiting'

        ops = PlanEdit.still_there(doc, @proposal['ops'])
        raise ArgumentError, 'Các phần AI muốn sửa đã bị xóa khỏi bảng. Bấm Bỏ để đóng đề xuất.' if ops.values.all?(&:empty?)

        doc, = PlanEdit.merge(doc, ops)
        check(doc)
        @proposal['status'] = 'accepted'
        js('take', { 'doc' => doc })
      end

      def store_only(model, doc)
        model.start_operation('Save 2D Plan', true)
        store(model, KEY, doc)
        model.commit_operation
      end

      # ---- the drawing under the sheet
      def pick_under
        same_model?
        at = Sketchup.read_default('AISketchBridge', UNDER_PREF, '').to_s
        path = UI.openpanel('Chọn bản vẽ lót', File.directory?(at) ? at : '', 'Bản vẽ|*.dxf;*.dwg;*.pdf;*.png;*.jpg;*.jpeg||')
        return unless path

        path = path.tr('\\', '/')
        Sketchup.write_default('AISketchBridge', UNDER_PREF, File.dirname(path))
        send_under(path, 1, true)
        find_plans(path, false) if Underlay::LINES.include?(File.extname(path).downcase)
      end

      # A file with the plans of several floors: the panel lists them. asked: the user wants to see the list again.
      def find_plans(path, asked)
        list = Underlay.plan_list(@model, path)
        return js('plansFound', list.merge('path' => path)) if list['plans'].size > 1

        js('told', { 'text' => 'File này chỉ có một mặt bằng.' }) if asked
      rescue ArgumentError => e
        raise if asked

        js('told', { 'text' => e.message }) if e.message.include?('quá nhiều nét')
      end

      def lay_out(request)
        same_model?
        js('plansPlaced', { 'path' => request['path'], 'list' => Underlay.lay_out(@model, request['path'], request['floors'], request['parts']) })
      end

      # asked: the user pressed the button for a file on another computer.
      def load_under(path, page, asked)
        return js('noUnder', { 'path' => path, 'page' => page, 'ask' => true }) if Underlay.elsewhere?(path) && !asked

        send_under(path, page, false)
      rescue ArgumentError => e
        js('noUnder', { 'path' => path, 'page' => page, 'why' => e.message })
      end

      def send_under(path, page, fresh)
        head, *rest = Underlay.pieces(Underlay.open(@model, path, page))
        about = { 'path' => path, 'page' => page, 'name' => File.basename(path) }
        js('underStart', head.merge(about))
        rest.each { |piece| js('underMore', piece.merge(about)) }
        js('underDone', about.merge('fresh' => fresh))
      end

      # Walls, doors, windows and columns read from the lines under the part of the sheet that shows.
      # They wait dashed, like the changes of an AI client.
      def read_under(request)
        same_model?
        doc = request['doc']
        items = (doc['under'] || []).select { |u| request['storeys'].include?(u['storey']) }
        raise ArgumentError, 'Tầng này chưa có bản vẽ lót.' if items.empty?

        add = []
        unclear = []
        failed = {}
        items.sort_by { |u| u['storey'] }.each do |item|
          more, notes = Underlay.walls(@model, item, doc.merge('parts' => doc['parts'] + add), request['region'], request['sizes'])
          add += more
          unclear += notes.map { |t| items.size > 1 ? "Tầng #{item['storey']}: #{t}" : t }
        rescue ArgumentError => e
          raise if items.size == 1

          failed[item['storey']] = e.message
        end
        raise ArgumentError, failed.map { |n, why| "Tầng #{n}: #{why}" }.join(' ') if add.empty?

        unclear = failed.map { |n, why| "Tầng #{n} chưa đọc được: #{why}" } + unclear
        left_out = []
        begin
          merged, did = PlanEdit.merge(doc, { 'add' => add })
          check(merged)
        rescue ArgumentError => e
          # One door on a column must not cost the user the whole floor.
          bad = add.select { |p| p['type'] != 'wall' && e.message.match?(/(?<![\w-])#{Regexp.escape(p['id'])}(?![\w-])/) }.map { |p| p['id'] }
          raise if bad.empty?

          left_out |= bad
          add = add.reject { |p| bad.include?(p['id']) }
          raise if add.empty?
          retry
        end
        count = add.group_by { |p| p['type'] }.transform_values(&:size)
        named = { 'wall' => 'tường', 'column' => 'cột', 'door' => 'cửa đi', 'window' => 'cửa sổ' }
        notes = ["Đọc được #{named.filter_map { |k, v| "#{count[k]} #{v}" if count[k] }.join(', ')}."]
        notes << 'Mặt bằng không ghi chiều cao nên cửa lấy cao, bậu của loại đang chọn. Xem lại sau khi nhận.' if count['door'] || count['window']
        notes << "Chưa đặt được #{left_out.join(', ')}, cần vẽ tay." if left_out.any?
        @proposal = { 'status' => 'waiting', 'title' => 'Đọc từ bản vẽ lót', 'note' => (notes + unclear.first(6)).join(' '), 'ops' => { 'add' => add }, 'doc' => merged, 'model' => @model.object_id }.merge(did)
        push_proposal
      end

      # ---- the types of the company: one .json file, on a shared drive if they like
      def types_path
        path = Sketchup.read_default('AISketchBridge', TYPES_PREF, '').to_s
        path.empty? ? nil : path
      end

      # The file used last starts every new drawing. A drive that is not there now is no reason to stop.
      def company_types
        types_path && File.file?(types_path) ? PlanEdit.read_types(File.read(types_path, encoding: 'UTF-8')) : nil
      rescue StandardError
        nil
      end

      def save_types(types)
        at = types_path ? File.dirname(types_path) : ''
        path = UI.savepanel('Lưu bộ loại cấu kiện', File.directory?(at) ? at : '', 'bo-loai-cau-kien.json')
        return unless path

        path += '.json' unless path.downcase.end_with?('.json')
        File.write(path, PlanEdit.types_file(types), encoding: 'UTF-8')
        Sketchup.write_default('AISketchBridge', TYPES_PREF, path.tr('\\', '/'))
        js('told', { 'text' => "Đã lưu bộ loại vào #{File.basename(path)}. Bản vẽ mới sẽ dùng bộ này." })
      end

      def load_types(types)
        at = types_path ? File.dirname(types_path) : ''
        path = UI.openpanel('Chọn bộ loại cấu kiện', File.directory?(at) ? at : '', 'Bộ loại|*.json||')
        return unless path

        all, new, kept = PlanEdit.add_types(types, PlanEdit.read_types(File.read(path, encoding: 'UTF-8')))
        Sketchup.write_default('AISketchBridge', TYPES_PREF, path.tr('\\', '/'))
        js('takeTypes', all)
        text = "Đã thêm #{new} loại."
        text += " #{kept.size} loại trùng tên nhưng khác cỡ, giữ cỡ của bản vẽ: #{kept.first(4).join(', ')}." if kept.any?
        js('told', { 'text' => text })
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

      # ---- section lines
      # A line of the panel becomes a section plane with hatched faces; pressed again it moves there. Its scene is a button of its own.
      def cut(line)
        same_model?
        house = @model.entities.grep(Sketchup::Group).find { |g| g.name == HOUSE }
        raise ArgumentError, 'Chưa có 3D để cắt. Bấm Dựng 3D trước.' unless house

        AISketchBridge.ensure_root_editing_context(@model)
        # The house may have been moved or turned in SketchUp.
        a, b = line.values_at('a', 'b').map { |p| Geom::Point3d.new(p[0].mm, p[1].mm, 0).transform(house.transformation).to_a.first(2).map { |v| v * 25.4 } }
        planes = @model.entities.grep(Sketchup::SectionPlane)
        old = planes.find { |s| s.get_attribute(SECTION_DICT, 'panel_cut') == line['id'] }
        name = "Mặt cắt #{line['name']}-#{line['name']}"
        page = cut_page(line['id'], old)
        raise ArgumentError, "Trong file đã có section hoặc scene khác tên #{name}. Đổi tên đường cắt này." if planes.any? { |s| s != old && s.name == name } || (@model.pages[name] && (old.nil? || @model.pages[name] != page))

        @before_cut ||= { camera: copy_of(@model.active_view.camera), style: @model.styles.selected_style }
        result = old ? move_cut(old, page, a, b, line['look'], name) : AISketchBridge.create_section(@model, { 'model_token' => AISketchBridge.model_token(@model), 'deadline' => Time.now.to_f + 60, 'name' => name, 'kind' => 'section', 'line_mm' => [a, b], 'look' => line['look'] }, panel_cut: line['id'])
        (@cut_pages ||= {})[[@model.object_id, line['id']]] = @model.pages[name]
        text = result['empty_cut'] ? "#{name} không cắt qua khối nào." : "Đã cắt #{name}.#{' Scene cùng tên đã cập nhật.' if @model.pages[name]}"
        text += " #{result['open_parts_skipped']} khối hở không tô hatch được." if result['open_parts_skipped'].to_i.positive?
        js('told', { 'text' => text, 'bad' => result['empty_cut'] == true })
      end

      # The scene of a section line. Undo gives a section its old name back, not its scene, so the scene is kept in mind.
      def cut_page(id, plane)
        known = (@cut_pages || {})[[@model.object_id, id]]
        known = nil unless known && known.valid? && @model.pages.include?(known)
        known || (plane && @model.pages[plane.get_attribute(SECTION_DICT, 'scene').to_s])
      end

      def move_cut(plane, page, a, b, look, name)
        origin, normal, = AISketchBridge.section_line(a, b, look)
        @model.start_operation('Move Section', true)
        begin
          plane.set_plane([origin, normal])
          plane.name = name
          plane.set_attribute(SECTION_DICT, 'scene', name)
          faces = @model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
          tag = "#{SECTION_TAG_PREFIX}#{name}"[0, 64]
          faces.layer.name = tag if faces && faces.layer.name.start_with?(SECTION_TAG_PREFIX) && @model.layers[tag].nil?
          plane.activate
          result = AISketchBridge.rebuild_section(@model, plane, AISketchBridge.section_fill_of({}, plane))
          cut_tags.each { |l| l.visible = l.name == result['faces_tag'] }
          @model.commit_operation
        rescue StandardError
          @model.abort_operation
          raise
        end
        # Outside of the step: a scene must not hold what Undo can take away.
        AISketchBridge.use_cut_style(@model, result['cut_line_mm'])
        view = @model.active_view
        view.camera = AISketchBridge.section_camera(@model, 'section', origin, normal)
        view.zoom_extents
        view.zoom(0.9)
        if page
          page.name = name if page.name != name
          page.update(PAGE_USE_CAMERA | PAGE_USE_SECTION_PLANES)
          AISketchBridge.watch_section(@model, plane, [page])
        end
        result
      end

      # A scene for LayOut, once the section stays. Only for the section on screen: the scene takes the view as it is.
      def cut_scene(id)
        same_model?
        plane = section_of(id)
        raise ArgumentError, 'Bấm Cắt trong SketchUp trước, rồi tạo scene.' unless plane && @model.entities.active_section_plane == plane

        name = plane.name
        if cut_page(id, plane)
          js('told', { 'text' => "#{name} đã có scene. Bấm Cắt trong SketchUp để cập nhật." })
          return
        end
        faces = @model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
        layer = faces ? faces.layer : AISketchBridge.section_tag(@model, name)
        (@cut_pages ||= {})[[@model.object_id, id]] = AISketchBridge.section_scenes(@model, plane, name, layer, []).first
        js('told', { 'text' => "Đã tạo scene #{name}. Từ đây đừng Ctrl+Z lùi qua lúc cắt." })
      end

      def section_of(id)
        @model.entities.grep(Sketchup::SectionPlane).find { |s| s.get_attribute(SECTION_DICT, 'panel_cut') == id }
      end

      # Back to the whole house, as it looked before the first cut. Section planes and scenes stay.
      def uncut
        same_model?
        @model.start_operation('Hide Section', true)
        @model.entities.active_section_plane = nil
        cut_tags.each { |l| l.visible = false }
        if @before_cut
          @model.styles.selected_style = @before_cut[:style] if @before_cut[:style] && @model.styles.include?(@before_cut[:style])
          @model.active_view.camera = @before_cut[:camera]
        end
        @model.commit_operation
        @before_cut = nil
      end

      # Takes the section of a line away for good: plane, hatch, scene and tag.
      def drop_cut(id)
        same_model?
        plane = section_of(id)
        raise ArgumentError, 'Đường này chưa có section trong SketchUp.' unless plane

        page = cut_page(id, plane)
        uncut if @model.entities.active_section_plane == plane
        @model.start_operation('Delete Section', true)
        begin
          faces = @model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
          tag = faces&.layer
          AISketchBridge.erase_section_faces(@model, plane)
          plane.erase!
          @model.pages.erase(page) if page
          @model.layers.remove(tag) if tag && tag.name.start_with?(SECTION_TAG_PREFIX)
          @model.commit_operation
        rescue StandardError
          @model.abort_operation
          raise
        end
        js('told', { 'text' => 'Đã xóa section. Đường cắt vẫn còn trên bảng.' })
      end

      def cut_tags
        @model.layers.select { |l| l.name.start_with?(SECTION_TAG_PREFIX) }
      end

      def copy_of(camera)
        copy = Sketchup::Camera.new(camera.eye, camera.target, camera.up, camera.perspective?)
        camera.perspective? ? copy.fov = camera.fov : copy.height = camera.height
        copy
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

        store_only(@model, doc)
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

  def self.edit_plan2d(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)
    Plan2d.edit(model, request)
  end
end
