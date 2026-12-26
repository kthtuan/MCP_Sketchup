require 'json'

module AISketchBridge
  # Extensions > AI Sketch Bridge > 2D Plan...: walls, columns, beams, slabs and openings drawn in plan (ui/plan.html).
  # The drawing is one list of parts, kept in the .skp. Build draws only the parts that changed since the last build,
  # and parts changed by hand in 3D are never drawn over without asking. Grid lines stay in the panel.
  # Reading and comparing are plain Ruby: tests/test_plan2d.rb.
  module Plan2d
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[KEY BUILT_KEY HOUSE TITLE PANEL_KEYS].each { |c| remove_const(c) if const_defined?(c, false) }
    KEY = 'plan2d'
    BUILT_KEY = 'plan2d_built'
    HOUSE = 'PLAN-2D'
    TITLE = 'Bảng vẽ 2D'.freeze
    # Only the panel uses these keys of a part.
    PANEL_KEYS = %w[kind].freeze

    class << self
      def bodies(doc)
        raise ArgumentError, 'Bản vẽ 2D bị hỏng.' unless doc.is_a?(Hash) && doc['parts'].is_a?(Array) && doc['storeys'].is_a?(Array)

        parts = doc['parts'].map { |p| p.reject { |k, _| PANEL_KEYS.include?(k) } }
        return [[], []] if parts.empty?

        plan = WallPlan.read(parts, doc['storeys'], {}, [0, 0])
        [plan[:bodies], plan[:notes]]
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
        house = AISketchBridge.path_transform(model, [HOUSE]).inverse
        places = AISketchBridge.collect_instances_with_tr(model.entities).to_h { |e, tr| [e.persistent_id.to_s, [e, tr]] }
        rows.each_with_object({}) do |entry, out|
          entity, tr = places[entry['entity']]
          next out[entry['id']] = 'đã bị xóa' unless entity

          box = AISketchBridge.world_bounds_mm(entity, house * tr)
          wall = entry['openings'].any? ? AISketchBridge.read_wall(entity, house * tr) : nil
          now = { box: box['min'] + box['max'], openings: wall && PlanCheck.openings(WallOpenings.rows(wall[:state][:openings])) }
          list = PlanCheck.differences(entry, now)
          out[entry['id']] = list.join('; ') if list.any?
        end
      end

      # Returns { changed: } when the user has to choose first, or { drawn:, erased:, kept:, notes: }.
      def build(model, doc, mode = '')
        AISketchBridge.ensure_root_editing_context(model)
        list, notes = bodies(doc)
        prints = list.to_h { |b| [b[:id], print_of(b)] }
        built = stored(model, BUILT_KEY) || {}
        rows = PlanCheck.stored(model).select { |e| e['house'] == HOUSE && built.key?(e['id']) }
        changed = changed_by_hand(model, rows)
        return { changed: changed.map { |id, what| { 'id' => id, 'what' => what } } } if changed.any? && !%w[keep replace].include?(mode)

        todo = steps(prints, built, changed.keys, mode)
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
        { drawn: made.size, erased: todo[:gone].size, kept: mode == 'keep' ? changed.size : 0, notes: notes, open: made.reject { |_, g, _| g.manifold? }.map { |b, _, _| b[:id] } }
      end

      # ---- the window
      def open
        if @dialog && @dialog.visible?
          @dialog.bring_to_front
          return
        end
        @doc = nil
        @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_Plan2d', scrollable: false, resizable: true,
                                     width: 1100, height: 760, min_width: 640, min_height: 420, style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.add_action_callback('ready') { |_c| guard { load_plan } }
        @dialog.add_action_callback('save') { |_c, json| guard { @doc = JSON.parse(json) if same_model? } }
        @dialog.add_action_callback('build') { |_c, json, mode| guard { build_now(JSON.parse(json), mode.to_s) } }
        @dialog.set_on_closed { keep_drawing }
        @dialog.set_file(File.join(EXTENSION_ROOT, 'ui', 'plan.html'))
        @dialog.show
      end

      private

      def load_plan
        @model = Sketchup.active_model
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
        result = build(@model, doc, mode)
        return js('askChanged', result[:changed]) if result[:changed]

        @doc = nil
        text = "Đã dựng #{result[:drawn]} khối"
        text += ", xóa #{result[:erased]} khối" if result[:erased].positive?
        text += ", giữ #{result[:kept]} khối sửa tay" if result[:kept].positive?
        text = 'Mô hình đã đúng với bảng, không có gì phải dựng lại' if (result[:drawn] + result[:erased] + result[:kept]).zero?
        text += ". Khối hở: #{result[:open].first(5).join(', ')}" if result[:open].any?
        text += ". Cần xem lại: #{result[:notes].first(2).join(' ')}" if result[:notes].any?
        js('told', { 'text' => "#{text}." })
      end

      # What was drawn since the last build goes into the file when the panel closes.
      def keep_drawing
        doc = @doc
        @doc = nil
        @dialog = nil
        return unless doc && @model && @model.valid? && @model == Sketchup.active_model

        @model.start_operation('Save 2D Plan', true)
        store(@model, KEY, doc)
        @model.commit_operation
      end

      def guard
        yield
      rescue StandardError => e
        js('told', { 'text' => e.message, 'bad' => true })
      end

      def js(name, data)
        @dialog&.execute_script("#{name}(#{JSON.generate(data)})")
      end
    end
  end
end
