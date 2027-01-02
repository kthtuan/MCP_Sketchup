require 'json'

module AISketchBridge
  # Extensions > AI Sketch Bridge > 2D Plan...: walls, columns, beams, slabs and openings drawn in plan (ui/plan.html).
  # The drawing is one list of parts, kept in the .skp. Build draws only the parts that changed since the last build,
  # and parts changed by hand in 3D are never drawn over without asking. Grid lines stay in the panel.
  # Reading and comparing are plain Ruby: tests/test_plan2d.rb.
  module Plan2d
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[Watcher KEY BUILT_KEY HOUSE TITLE MAX_PARTS LISTED CHECKED PANEL_KEYS TYPES_PREF UNDER_PREF WORDS].each { |c| remove_const(c) if const_defined?(c, false) }
    KEY = 'plan2d'
    BUILT_KEY = 'plan2d_built'
    HOUSE = 'PLAN-2D'
    TITLE = 'Bảng vẽ 2D'.freeze
    MAX_PARTS = 10_000 # in the whole drawing
    LISTED = 400       # in an answer to an AI client
    CHECKED = 60       # things to check in it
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

      # Anything drawn, moved or deleted, in this panel or by hand. Opening and closing a group counts as well.
      def onTransactionCommit(_model)
        Plan2d.model_changed
      end
    end

    class << self
      def bodies(doc)
        raise ArgumentError, 'Bản vẽ 2D bị hỏng.' unless doc.is_a?(Hash) && doc['parts'].is_a?(Array) && doc['storeys'].is_a?(Array)

        parts = doc['parts'].map { |p| p.reject { |k, _| PANEL_KEYS.include?(k) } }
        return [[], []] if parts.empty?
        raise ArgumentError, "Bản vẽ 2D chỉ giữ được #{MAX_PARTS} cấu kiện. Các tầng giống nhau thì vẽ một tầng, dựng xong rồi chép nhóm của tầng đó trong SketchUp." if parts.size > MAX_PARTS

        storeys = doc['storeys'].map { |s| s.slice(*WallPlan::STOREY_KEYS) }
        read = ->(list, fit) { WallPlan.read(list.map { |p| p.reject { |k, _| k == 'as_is' } }, storeys, {}, [0, 0], fit: fit, most: MAX_PARTS) }
        # What was read from the model stands there already: it is taken as it is and never cut to fit what is around it.
        # The rest is cut to fit it.
        whole = parts.select { |p| p['as_is'] }.to_h { |p| [p['id'], true] }
        return read.call(parts, true).values_at(:bodies, :notes) if whole.empty?

        theirs, ours = parts.partition { |p| whole[p['id']] || whole[p['in']] }
        kept = read.call(theirs.map { |p| PlanSync.topped(p) }, false)[:bodies]
        return [kept, []] if ours.empty?

        plan = read.call(ours + theirs.reject { |p| p['in'] }, true)
        cut = plan[:bodies].reject { |b| whole[b[:id]] || whole[b[:id].sub(/\.\d+\z/, '')] }
        [cut + kept, plan[:notes].reject { |n| whole[n[/\A[^:\s]+/]] }]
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

      # body id => what is different now, for the solids of these links.
      def changed_by_hand(links, now)
        links.each_with_object({}) do |l, out|
          solid = now[l['entity']]
          list = solid ? PlanSync.differences(l, solid) : ['đã bị xóa hoặc đưa ra khỏi nhóm']
          list = ["không còn là khối của bảng: #{solid['odd']}"] if solid && solid['odd']
          l['ids'].each { |id| out[id] = said(list.join('; ')) } if list.any?
        end
      end

      # Where the groups that hold parts stand: { definition => [groups from the house down, axes seen from the house] }.
      # Moving the whole house changes nothing. A storey the user copied shares its definition with the copies: the one
      # whose parts lie where they were drawn is the drawing, the others are the user's. A solid the plan did not draw
      # stands in groups of the user, with the groups from the model down.
      # Only the groups around the parts are read, so a stroke costs the same in a small and a large model.
      # nil when the place of the house is not known, because it is open for editing.
      def homes(model, rows)
        gathered(model, rows) { stands_of(model, rows) }
      end

      def stands_of(model, rows)
        parts = rows.filter_map { |e| (g = find_solid(model, e['entity'])) && [e, g] }
        frame = plan_frame(model)
        return nil if frame.nil?

        back = frame.inverse
        seen = {}.compare_by_identity
        free = {}.compare_by_identity
        parts.group_by { |_, g| g.parent }.each_with_object({}.compare_by_identity) do |(around, list), out|
          ours = list[0][0]['house']
          next out[around] = [[], back] if around.is_a?(Sketchup::Model) && !ours
          next unless around.is_a?(Sketchup::ComponentDefinition)

          found = ours ? routes(around, seen, model) : ways(around, free).map { |chain, tr| [chain, back * tr] }
          found = [found.max_by { |_, tr| list.first(5).count { |e, g| lies_there?(e, g, tr) } }] if found.size > 1
          out[around] = found[0] if found.any?
        end
      end

      def routes(around, seen, model)
        seen[around] ||= around.instances.flat_map do |g|
          if g.parent.is_a?(Sketchup::Model)
            next [] unless g.name == HOUSE

            frame = house_frame(model, g)
            # Nothing of an open group gives its own place, so what is in it is seen from the remembered one.
            next frame ? [[[g], frame.inverse * g.transformation]] : []
          end

          routes(g.parent, seen, model).map { |chain, tr| [chain + [g], tr * g.transformation] }
        end
      end

      def lies_there?(entry, entity, tr)
        PlanCheck.differences(entry, { box: box_of(entity, tr), openings: nil }).empty?
      end

      # Drawing into a group that has copies would change the copies. The groups of the drawing that a build touches get
      # definitions of their own first; their parts are new entities then, so the plan is told. Inside the operation.
      # Returns the entities to draw into by group path.
      def part_from_copies(model, rows, ids, paths)
        at = rows.filter_map { |e| (g = find_solid(model, e['entity'])) && [e, g] }.group_by { |_, g| g.parent }
        levels = paths.map { |path| path[0, 2] }
        into = {}
        ours = homes(model, rows).map do |around, (chain, _)|
          mine = at[around]
          { names: chain.map(&:name), like: chain.map { |g| [g.name, g.transformation.to_a] }, top: chain[0], shared: chain.any? { |g| g.definition.instances.size > 1 },
            touched: mine.any? { |e, _| ids.include?(e['ids'][0]) }, leaf: chain[-1], parts: mine.map { |e, g| [e, g.name, g.transformation.to_a] } }
        end
        levels |= ours.select { |h| h[:touched] }.map { |h| h[:names][0, 2] }
        whole = ours.any? { |h| h[:top].definition.instances.size > 1 }
        moved = {}
        ours.each do |h|
          if h[:shared] && (whole || h[:touched] || levels.include?(h[:names][0, 2]))
            h[:leaf] = h[:like].drop(1).reduce(own(h[:top])) { |g, (name, tr)| own(same_one(g.entities.grep(Sketchup::Group), name, tr)) }
            kids = h[:leaf].entities.select { |k| k.is_a?(Sketchup::Group) || k.is_a?(Sketchup::ComponentInstance) }.group_by(&:name)
            h[:parts].each { |e, name, tr| (k = same_one(kids[name] || [], name, tr)) && moved[e['ids'][0]] = k.persistent_id.to_s }
          end
          into[h[:names]] ||= h[:leaf].entities
        end
        rows.each { |e| e['entity'] = moved[e['ids'][0]] if moved[e['ids'][0]] }
        PlanCheck.renew(model, HOUSE, moved) if moved.any?
        into
      end

      def own(group)
        group.make_unique if group.definition.instances.size > 1
        group
      end

      def same_one(list, name, axes)
        list.select { |g| g.name == name }.min_by { |g| g.transformation.to_a.zip(axes).sum { |a, b| (a - b).abs } }
      end

      # Copies the 3D of a storey that stands for several floors onto the others. Copies made before are replaced.
      # Returns how many floors were filled.
      def repeat(model, doc, number)
        storey = doc['storeys'].find { |s| s['storey'] == number }
        floors, pitch = storey&.values_at('floors', 'pitch_mm')
        raise ArgumentError, 'Tầng này không phải tầng điển hình.' unless floors.to_i.between?(2, 60) && pitch.to_f >= 300

        AISketchBridge.ensure_root_editing_context(model)
        level = level_of(model, doc, number)
        raise ArgumentError, 'Tầng này chưa có 3D. Bấm Dựng 3D trước.' unless level

        model.start_operation('Copy Storey', true)
        begin
          copy_up(level, storey)
          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end
        floors - 1
      end

      # The group in the house that holds the parts of a storey.
      def level_of(model, doc, number)
        ids = doc['parts'].select { |p| p['storey'] == number }.to_h { |p| [p['id'], true] }
        homes(model, links_of(model).select { |l| l['house'] && (ids[l['ids'][0]] || ids[l['ids'][0].sub(/\.\d+\z/, '')]) }).values.filter_map { |chain, _| chain[1] }.first
      end

      def copies_of(around, number)
        around.grep(Sketchup::Group).select { |g| g.get_attribute(PlanCheck::DICT, 'copy_of') == number }
      end

      def copy_up(level, storey)
        copies_of(level.parent.entities, storey['storey']).each { |g| g.erase! unless g == level }
        (1...storey['floors']).each do |i|
          copy = level.copy
          copy.transform!(Geom::Transformation.translation([0, 0, (storey['pitch_mm'] * i).mm]))
          copy.name = "#{storey['name']} (#{i + 1})"
          { 'copy_of' => storey['storey'], 'copy_at' => heights(storey) }.each { |k, v| copy.set_attribute(PlanCheck::DICT, k, v) }
        end
      end

      def heights(storey)
        storey.values_at('base_mm', 'top_mm', 'pitch_mm', 'floors').map(&:to_f)
      end

      # A storey that moved or got another height would run into the copies over it, so they are made again.
      def follow_up(model, doc)
        around = nil
        doc['storeys'].select { |s| s['floors'].to_i > 1 }.each do |s|
          around ||= model.entities.grep(Sketchup::Group).find { |g| g.name == HOUSE }&.entities or return
          old = copies_of(around, s['storey'])
          next if old.empty? || old[0].get_attribute(PlanCheck::DICT, 'copy_at').to_a == heights(s)

          level = level_of(model, doc, s['storey'])
          copy_up(level, s) if level
        end
      end

      # Returns { changed: } when the user has to choose first, or { drawn:, erased:, kept:, notes: }.
      # mode 'live' follows every stroke: it looks only at the parts the stroke touches, leaves those changed by hand
      # as they are, draws the rest, and gives the ones that are not in kept yet as changed: too.
      # Changed by hand are solids that are not as the plan last saw them; what PlanSync has pulled into the drawing is not.
      def build(model, doc, mode = '', kept = [])
        AISketchBridge.ensure_root_editing_context(model)
        gathered(model, links_of(model)) { draw_changes(model, doc, mode, kept) }
      end

      def draw_changes(model, doc, mode, kept)
        list, notes = bodies(doc)
        by_id = list.to_h { |b| [b[:id], b] }
        prints = by_id.transform_values { |b| print_of(b) }
        built = stored(model, BUILT_KEY) || {}
        links = JSON.parse(JSON.generate(links_of(model)))
        link_of = links.flat_map { |l| l['ids'].map { |id| [id, l] } }.to_h
        # A solid that was deleted in 3D, or that stands elsewhere since, is not what the last build drew.
        built = built.merge(links.flat_map { |l| l['prints'].to_a }.to_h)
        known = link_of.transform_values { nil }.merge(built.to_h { |id, text| [id, link_of[id] ? text : nil] })
        live = mode == 'live'
        first = steps(prints, known, [], '')
        touched = first[:draw] | first[:erase]
        near = live ? links.select { |l| l['prints'] || (l['ids'] & touched).any? } : links
        now = look(model, near) or raise ArgumentError, 'Đóng group đang mở trong SketchUp rồi bấm lại.'
        changed = changed_by_hand(near, now).slice(*known.keys)
        ask = live ? changed.reject { |id, _| kept.include?(id) } : changed
        ask = ask.map { |id, what| { 'id' => id, 'what' => what } }
        return { changed: ask } if ask.any? && !live && !%w[keep replace].include?(mode)

        asked = live && ask.any? ? { changed: ask } : {}

        mode = 'keep' if live
        todo = steps(prints, known, changed.keys, mode)
        # Only what the user took out of the drawing is taken out of a model the panel did not draw.
        here = doc['parts'].to_h { |p| [p['id'], true] }
        todo[:gone] = todo[:gone].reject { |id| (l = link_of[id]) && l['house'].nil? && (here[id] || here[id.sub(/\.\d+\z/, '')]) }
        # What was moved by hand and is in the drawing since stands as it should: it is not drawn again.
        stands = todo[:draw].select do |id|
          l = link_of[id]
          l && l['ids'] == [id] && !changed.key?(id) && PlanSync.same?(PlanSync.expected(by_id[id]), now[l['entity']])
        end
        stands |= near.select { |l| l['prints'] }.flat_map { |l| l['ids'] }.select { |id| by_id[id] && !changed.key?(id) && !todo[:draw].include?(id) }
        draw = todo[:draw] - stands
        hit = links.select { |l| (l['ids'] & (draw | todo[:gone])).any? }
        # One solid may stand for several parts, a wall that turns a corner: they are drawn together.
        draw |= hit.flat_map { |l| l['ids'] }.select { |id| by_id[id] }
        stands -= draw
        # Grid lines and the like: no step to undo in SketchUp for something that does not show there.
        return { drawn: 0, erased: 0, kept: changed.keys, notes: notes, open: [], unsaved: true }.merge(asked) if live && draw.empty? && hit.empty?

        # Nothing to draw and nothing to save: an empty step would only cost the user their Redo.
        # A wall moved in 3D and moved back by Undo still carries its prints: those of the file say that it is settled.
        was = stored(model, BUILT_KEY) || {}
        idle = draw.empty? && hit.empty? && stands.all? { |id| was[id] == prints[id] } && doc == stored(model, KEY) &&
               links.map { |l| l.reject { |k, _| k == 'prints' } } == (stored(model, LINK_KEY) || {})['list']
        return { drawn: 0, erased: 0, kept: changed.keys, notes: notes, open: [] } if idle

        specs = AISketchBridge.structure_specs(draw.map { |id| by_id[id] }, [HOUSE], {}, AISketchBridge.material_tags(model))
        made = []
        @building = true
        model.start_operation('Build 2D Plan', true)
        begin
          ours, theirs = links.partition { |l| l['house'] }
          alone(model, theirs, hit - ours)
          beside = hit.select { |l| l['house'].nil? && find_solid(model, l['entity']) }.flat_map { |l| l['ids'].map { |id| [id, l] } }.to_h
          outside, inside = specs.partition { |b, _, _| beside[b[:id]] || beside[b[:id].sub(/\.\d+\z/, '')] }
          AISketchBridge.structure_tags(model, inside)
          into = part_from_copies(model, ours, hit.flat_map { |l| l['ids'] }, inside.map(&:last).uniq)
          old = hit.to_h { |l| [l, find_solid(model, l['entity'])] }.compact
          inside.group_by { |_, _, path| path }.each do |path, some|
            target = into[path] || AISketchBridge.resolve_parent_path_entities(model, path)
            some.each { |b, spec, _| made << [b, AISketchBridge.extrude_group(model, target, spec, []), spec, old[link_of[b[:id]]], HOUSE] }
          end
          AISketchBridge.tag_storeys(model, inside)
          places = homes(model, hit.reject { |l| l['house'] })
          outside.each do |b, spec, _|
            was = old[beside[b[:id]] || beside[b[:id].sub(/\.\d+\z/, '')]] or next
            around, tr = was.parent, places[was.parent].last
            group = AISketchBridge.extrude_group(model, around.entities, spec, [])
            group.transformation = tr.inverse * group.transformation unless tr.identity?
            made << [b, group, spec, was, nil]
          end
          made.each { |b, group, spec, was, house| like_before(model, group, was, spec, house ? nil : b[:id]) if was }
          swap_checks(model, hit.reject { |l| l['house'] }, made, old)
          old.each_value { |e| e.erase! if e.valid? }
          PlanCheck.forget(model, HOUSE, todo[:gone]) if todo[:gone].any?
          drawn = made.select { |m| m[4] }
          PlanCheck.remember(model, drawn.map { |b, group, spec, _, _| AISketchBridge.structure_entry(b, group, spec, HOUSE, [0, 0]) }) if drawn.any?
          settle(model, stands, link_of, now)
          links = links.reject { |l| hit.include?(l) }.map { |l| l.reject { |k, _| k == 'prints' } } + made.map { |b, group, _, _, house| PlanSync.link([b[:id]], group.persistent_id, house, PlanSync.expected(b)) }
          store(model, BUILT_KEY, built.reject { |id, _| todo[:gone].include?(id) }.merge(prints.slice(*(draw | stands))))
          store(model, LINK_KEY, { 'list' => links })
          store(model, KEY, doc)
          before = [@links, @links_for]
          @links, @links_for = links, model
          follow_up(model, doc)
          model.commit_operation
        rescue StandardError
          @links, @links_for = before if before
          model.abort_operation
          raise
        ensure
          @building = false
        end
        @links = visible? && model == @model ? links : nil
        @links_for = @links && model
        show(model) if built.empty? && made.any?
        { drawn: made.size, erased: (todo[:gone] & link_of.keys).size, kept: mode == 'keep' ? changed.keys : [], notes: notes, open: made.reject { |m| m[1].manifold? }.map { |m| m[0][:id] } }.merge(asked)
      end

      # Solids that were changed by hand and that the drawing follows are the approved ones from now on.
      def settle(model, ids, link_of, now)
        ours, theirs = ids.partition { |id| link_of[id]['house'] }
        entry = ->(id) { { 'id' => id, 'entity' => link_of[id]['entity'], 'house' => HOUSE, 'origin' => [0, 0] }.merge(now[link_of[id]['entity']].slice('box', 'openings')) }
        PlanCheck.remember(model, ours.map(&entry)) if ours.any?
        ours.each { |id| (e = find_solid(model, link_of[id]['entity'])) && e.name != id && e.name = id }
        theirs.map { |id| link_of[id]['entity'] }.uniq.each { |at| e = find_solid(model, at) and PlanCheck.swap(model, at, [e]) }
      end

      # The plan of a house built by create_walls follows when the panel draws one of its walls again.
      def swap_checks(_model, links, made, old)
        links.each do |l|
          was = old[l] or next
          PlanCheck.swap(was.model, was.persistent_id.to_s, made.select { |m| m[3] == was }.map { |m| m[1] })
        end
      end

      # A part that is drawn again keeps what the user gave the old one: tag, colours, name in their own groups, and the
      # attributes other tools left on it.
      # id: of the part, for a solid in the groups of the user.
      def like_before(model, group, was, spec, id)
        group.material = was.material if was.material
        group.layer = was.layer if id || (was.layer && was.layer != model.layers[0] && was.layer.name != spec[:tag])
        group.name = was.name if id && !was.name.empty? && !id.match?(/\.\d+\z/)
        group.visible = was.visible?
        (was.attribute_dictionaries || []).to_a.each do |dict|
          next if dict.name == 'GSU_ContributorsInfo'

          dict.each_pair { |k, v| group.set_attribute(dict.name, k, v) }
        end
        sides = ->(g) { g.definition.entities.grep(Sketchup::Face).group_by { |f| f.normal.transform(g.transformation).normalize.to_a.map { |c| c.round(1) + 0.0 } } }
        painted = sides.call(was).transform_values { |l| l.max_by(&:area) }.select { |_, f| f.material || f.back_material }
        return if painted.empty?

        sides.call(group).each do |way, faces|
          f = painted[way] or next
          faces.each { |x| x.material, x.back_material = f.material, f.back_material }
        end
      end

      # The user may have copied the groups around a solid of theirs since it was read: the one with the solid gets a
      # definition of its own before something changes in it. Inside the operation.
      def alone(model, links, hit)
        return if hit.empty?

        places = homes(model, links)
        hit.filter_map { |l| find_solid(model, l['entity'])&.parent }.uniq.each do |around|
          chain, = places[around]
          next if chain.nil? || chain.none? { |g| g.definition.instances.size > 1 }

          mine = links.select { |l| find_solid(model, l['entity'])&.parent == around }.map { |l| (e = find_solid(model, l['entity'])) && [l, e.name, e.transformation.to_a] }
          like = chain.map { |g| [g.name, g.transformation.to_a] }
          kids = ->(g) { g.definition.entities.select { |k| k.respond_to?(:definition) } }
          leaf = like.drop(1).reduce(own(chain[0])) { |g, (name, tr)| own(same_one(kids.call(g), name, tr)) }
          mine.each { |l, name, tr| (k = same_one(kids.call(leaf), name, tr)) && l['entity'] = k.persistent_id.to_s }
        end
      end

      # The first parts may lie outside of what the view shows.
      def show(model)
        house = model.entities.grep(Sketchup::Group).find { |g| g.name == HOUSE }
        model.active_view.zoom(house) if house
      end

      # ---- AI clients
      # The drawing as it is now, also what is not built yet.
      def current(model)
        @doc && model == @model && visible? ? @doc : file_doc(model)
      end

      # The drawing of the file. 1.35.0 did not mark the parts it read from the model.
      def file_doc(model)
        doc = stored(model, KEY)
        doc && PlanSync.marked(doc, links_of(model))
      end

      # File > Open often puts the next file in the same Model object, so the object alone does not tell which file it is.
      def file_of(model)
        [model.object_id, AISketchBridge.model_epoch]
      end

      def of_file?(proposal, model)
        proposal['model'] == file_of(model)
      end

      def visible?
        !@dialog.nil? && @dialog.visible?
      end

      # storey: only the parts of that one. A drawing too long for one answer comes as counts per storey.
      def read(model, storey = nil)
        doc, links, did = current(model).then { |d| (d && pulled(model, d)) || [d, links_of(model), {}] }
        raise ArgumentError, "There is no storey #{storey} in the drawing." if storey && !(doc && doc['storeys'].any? { |s| s['storey'] == storey })

        out = { 'plan' => doc && doc.slice('storeys', 'grids', 'types', 'parts'), 'group' => HOUSE, 'panel_open' => visible? }
        # origin_mm places what read_drawing finds in a DXF on the same spot as the panel does.
        under = ((doc && doc['under']) || []).map { |u| u.slice('storey', 'path', 'page', 'title').merge('origin_mm' => [-u['x'], -u['y']], 'scaled_by' => u['mm']) }
        out['underlays'] = under if under.any?
        out['section_lines'] = doc['cuts'] if doc && doc['cuts'].is_a?(Array) && doc['cuts'].any?
        out['plan_frames'] = doc['frames'] if doc && doc['frames'].is_a?(Array) && doc['frames'].any?
        if out['plan'] && (storey || doc['parts'].size > LISTED)
          out['plan']['parts'] = storey ? doc['parts'].select { |p| p['storey'] == storey } : []
          out['parts_per_storey'] = counts(doc['parts'])
        end
        by_hand = did['lost'] ? { HOUSE => 'deleted in SketchUp' } : changed_by_hand(links, look(model, links) || {})
        out['changed_in_3d'] = by_hand if by_hand.any?
        out['proposal'] = brief(@proposal).slice('status', 'note', 'added', 'changed', 'removed', 'underlays', 'read', 'left_out', 'check') if @proposal && of_file?(@proposal, model)
        out['next_step'] = doc ? 'edit_plan2d changes it by id. Sizes are mm; a beam or slab of a storey carries the floor of that storey.' : 'There is no drawing yet. edit_plan2d starts one: send storeys and add.'
        out['next_step'] = "The drawing has #{doc['parts'].size} parts, so only their number is given. Call again with storey for the parts of one storey. #{out['next_step']}" if out['parts_per_storey'] && !storey
        out
      end

      def counts(parts)
        parts.group_by { |p| p['storey'] }.sort_by(&:first).map { |n, list| { 'storey' => n }.merge(list.map { |p| p['type'] }.tally) }
      end

      # The changes wait in the panel, dashed, until the user takes them; with auto-approve on they are drawn at once.
      def edit(model, request)
        raise ArgumentError, 'The 2D plan panel belongs to another open file. Ask the user to close it first.' if visible? && @model != model

        ops = request.slice(*PlanEdit::KEYS)
        Array(ops['underlays']).each { |u| Underlay.path_of(u['path']) if u.is_a?(Hash) && !Underlay.elsewhere?(u['path']) }
        doc, did = PlanEdit.merge(visible? ? current(model) : caught_up(model, current(model)), ops)
        ops, doc, did = read_for_client(model, ops, doc, did)
        check(doc)
        @proposal = nil
        if AISketchBridge.auto_approve? && visible? && @dirty && (got = pulled(model, current(model)))
          # What was changed in 3D a moment ago first, then the edit.
          @doc, @links, = got
          @links_for = model
          @dirty = false
          doc, did = PlanEdit.merge(@doc, ops)
          check(doc)
        end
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
          forget_links
          return out.merge(brief(did))
        end

        @proposal = { 'status' => 'waiting', 'note' => request['note'].to_s[0, 400], 'ops' => ops, 'doc' => doc, 'model' => file_of(model) }.merge(did)
        visible? ? push_proposal : open
        forget_links
        { 'status' => 'waiting_for_user', 'next_step' => 'Nothing is drawn yet: the changes are shown dashed in the 2D plan panel. Ask the user to take or decline them there, then call read_plan2d: proposal.status says accepted or declined. A new edit_plan2d replaces a proposal that still waits.' }.merge(brief(did))
      end

      # A thousand ids of parts the plugin read by itself tell a client nothing: read has their number.
      def brief(did)
        did['added'] && did['added'].size > LISTED ? did.merge('added' => "#{did['added'].size} parts") : did
      end

      # underlays with read: the plugin reads the walls, columns, doors and windows of a floor itself, so that a client does
      # not have to copy a thousand parts.
      def read_for_client(model, ops, doc, did)
        reads = Array(ops['underlays']).select { |u| u['read'] }.to_h { |u| [u['storey'], u['read']] }
        return [ops, doc, did] if reads.empty?

        sizes = lambda do |item|
          r = reads[item['storey']]
          [{ 'door' => { 'height_mm' => r['door_height_mm'] }, 'window' => { 'height_mm' => r['window_height_mm'], 'base_mm' => r['window_sill_mm'] } }, r['layer_roles']]
        end
        add, merged, _, left_out, _, unclear = parts_under(model, doc, doc['under'].select { |u| reads[u['storey']] }, nil, sizes)
        ops = ops.merge('underlays' => ops['underlays'].map { |u| u.reject { |k, _| k == 'read' }.merge(u.dig('read', 'layer_roles') ? { 'layer_roles' => u['read']['layer_roles'] } : {}) }, 'add' => Array(ops['add']) + add)
        ids = add.map { |p| p['id'] }
        [ops, merged, did.merge('added' => did['added'] + ids, 'read' => counts(add), 'left_out' => left_out, 'check' => unclear.first(CHECKED) + (unclear.size > CHECKED ? ["#{unclear.size - CHECKED} more: read_drawing recognize with this region lists all of them."] : []))]
      end

      # ---- the window
      def open
        return @dialog.bring_to_front if visible?

        AISketchBridge.install_model_observer
        @doc = nil
        @links = nil
        @dirty = false
        @loaded = false
        @before_cut = nil
        @set = nil
        @kept = []
        @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_Plan2d', scrollable: false, resizable: true,
                                     width: 1100, height: 760, min_width: 640, min_height: 420, style: UI::HtmlDialog::STYLE_DIALOG)
        @dialog.add_action_callback('ready') { |_c| guard { load_plan } }
        @dialog.add_action_callback('save') { |_c, json| guard { @doc = JSON.parse(json) if same_model? } }
        @dialog.add_action_callback('build') { |_c, json, mode| guard { build_now(JSON.parse(json), mode.to_s) } }
        @dialog.add_action_callback('pull') { |_c, json, rev, after| guard { pull_asked(JSON.parse(json), rev, after) } }
        @dialog.add_action_callback('look') { |_c, json| guard { send_lines(JSON.parse(json)) } }
        @dialog.add_action_callback('took') { |_c, rev| guard { took(rev) } }
        @dialog.add_action_callback('read_model') { |_c| guard { read_model(true) } }
        @dialog.add_action_callback('accept') { |_c, json| guard { accept(JSON.parse(json)) } }
        @dialog.add_action_callback('decline') { |_c| @proposal['status'] = 'declined' if @proposal }
        @dialog.add_action_callback('save_types') { |_c, json| guard { save_types(JSON.parse(json)) } }
        @dialog.add_action_callback('pick_under') { |_c| guard { pick_under } }
        @dialog.add_action_callback('load_under') { |_c, path, page, asked| guard { load_under(path, page.to_i, asked) } }
        @dialog.add_action_callback('read_under') { |_c, json| guard { read_under(JSON.parse(json)) } }
        @dialog.add_action_callback('find_plans') { |_c, path| guard { find_plans(path, true) } }
        @dialog.add_action_callback('lay_out') { |_c, json| guard { lay_out(JSON.parse(json)) } }
        @dialog.add_action_callback('repeat') { |_c, storey| guard { repeat_now(storey.to_i) } }
        @dialog.add_action_callback('cut') { |_c, json| guard { cut(JSON.parse(json)) } }
        @dialog.add_action_callback('take_sections') { |_c, json| guard { take_sections(JSON.parse(json)) } }
        @dialog.add_action_callback('cut_set') { |_c, json| guard { cut_set(JSON.parse(json)) } }
        @dialog.add_action_callback('set_list') { |_c| guard { js('openSet', set_list) } }
        @dialog.add_action_callback('stop_set') { |_c| @set[:stop] = true if @set }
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

        # Undo of something else in the model leaves the drawing alone, but it may have moved a wall back.
        now = built_text
        if now != @seen
          @seen = now
          @doc = nil
          @links = nil
          js('follow', file_doc(@model))
        end
        model_changed
      end

      def before_save(model)
        return unless model == @model && visible? && same_file?

        list = @links && { 'list' => @links }
        return if (@doc.nil? || @doc == stored(model, KEY)) && (list.nil? || list == stored(model, LINK_KEY))

        # Part of the step before it, so Undo is not spent on something that does not show.
        # The drawing stays here as well, in case that step is undone.
        @building = true
        model.start_operation('Save 2D Plan', true, false, true)
        store(model, KEY, @doc) if @doc
        store(model, LINK_KEY, list) if list
        model.commit_operation
      ensure
        @building = false
      end

      private

      # What the last build drew, as the file has it: Undo of a build changes it, Undo of anything else does not.
      def built_text
        @model.get_attribute(PlanCheck::DICT, BUILT_KEY)
      end

      def load_plan
        watch(false)
        @model = Sketchup.active_model
        @epoch = AISketchBridge.model_epoch
        watch(true)
        @doc = nil
        @links = nil
        @gone = {}
        @frames = {}
        @pending = nil
        @dirty = false
        @kept = []
        @set = nil
        @before_cut = nil
        @seen = built_text
        doc = file_doc(@model)
        js('companyTypes', company_types) unless doc
        js('setPlan', doc)
        scene_names
        push_proposal
        @loaded = true
        return model_changed if doc && doc['parts'].to_a.any?
        return if @proposal && @proposal['status'] == 'waiting' && of_file?(@proposal, @model)

        # A file that has walls but no plan: they are offered at once.
        js('say', 'Đang xem mô hình có tường, cột, dầm, sàn nào không...')
        UI.start_timer(0.1, false) { guard { js('say', ''); read_model(false) } if visible? && same_file? }
      end

      # ---- 3D into the panel
      # The panel sends the drawing it has now; it takes the answer only if nobody drew in between, and says so.
      # after: what it was about to build.
      def pull_asked(doc, rev, after)
        same_model?
        @dirty = false
        got = pulled(@model, doc)
        unless got
          @dirty = true
          return js('pulled', { 'rev' => rev, 'after' => after })
        end
        new, links, did = got
        @pending = { rev: rev, doc: new, links: links }
        js('pulled', { 'rev' => rev, 'after' => after, 'doc' => PlanSync.any?(did) ? new : nil, 'text' => pulled_text(did), 'bad' => did['lost'] || did['odd'].any? }.compact)
      end

      def took(rev)
        return unless @pending && @pending[:rev] == rev

        @doc = @pending[:doc] if @pending[:doc] != stored(@model, KEY)
        @links = @pending[:links]
        @links_for = @model
        @pending = nil
      end

      def pulled_text(did)
        return 'Nhóm PLAN-2D trong SketchUp đã bị xóa hoặc tách. Bảng giữ nguyên, bấm Dựng 3D để dựng lại.' if did['lost']

        names = ->(list) { list.uniq.first(5).join(', ') + (list.uniq.size > 5 ? " và #{list.uniq.size - 5} phần khác" : '') }
        out = { 'changed' => 'sửa', 'added' => 'thêm', 'removed' => 'xóa' }.filter_map { |k, word| "#{word} #{names.(did[k])}" if did[k].any? }
        text = out.any? ? "Bảng đã theo 3D: #{out.join('; ')}." : ''
        text += " #{names.(did['odd'])} đã thành hình bảng chưa vẽ được, giữ nguyên trong 3D." if did['odd'].any? && did['odd'] - @kept.to_a != []
        text.strip
      end

      # What an AI client changed outside of the panel is in the file; the panel keeps its own.
      def forget_links
        return if visible?

        @links = nil
        @links_for = nil
      end

      def same_file?
        @model && @model.valid? && @model == Sketchup.active_model && @epoch == AISketchBridge.model_epoch
      end

      def push_proposal
        return unless @proposal && @proposal['status'] == 'waiting' && of_file?(@proposal, @model)

        js('propose', @proposal.slice('title', 'note', 'doc', 'added', 'changed', 'removed', 'underlays'))
      end

      # Merged again with what the user has drawn since the AI sent it.
      def accept(doc)
        same_model?
        return unless @proposal && @proposal['status'] == 'waiting'
        raise ArgumentError, 'Đề xuất này của file khác, không nhận vào file đang mở. Bấm Bỏ để đóng.' unless of_file?(@proposal, @model)

        ops = PlanEdit.still_there(doc, @proposal['ops'])
        # The sheet starts with two storeys nobody asked for; the model has its own.
        doc = doc.merge('storeys' => []) if @proposal['links'] && doc['parts'].empty? && ops['storeys']
        raise ArgumentError, 'Các phần AI muốn sửa đã bị xóa khỏi bảng. Bấm Bỏ để đóng đề xuất.' if ops.values.all?(&:empty?)

        doc, = PlanEdit.merge(doc, ops)
        check(doc)
        @proposal['status'] = 'accepted'
        return take_links(doc, @proposal['links']) if @proposal['links']

        js('take', { 'doc' => doc })
      end

      def store_only(model, doc)
        @building = true
        model.start_operation('Save 2D Plan', true)
        store(model, KEY, doc)
        store(model, LINK_KEY, { 'list' => @links }) if @links && @links_for.equal?(model)
        model.commit_operation
      ensure
        @building = false
      end

      # ---- the drawing under the sheet
      def pick_under
        same_model?
        at = Sketchup.read_default('AISketchBridge', UNDER_PREF, '').to_s
        path = UI.openpanel('Chọn bản vẽ lót', File.directory?(at) ? at : '', 'Bản vẽ|*.dxf;*.dwg;*.pdf;*.png;*.jpg;*.jpeg||')
        return unless path

        path = path.tr('\\', '/')
        Sketchup.write_default('AISketchBridge', UNDER_PREF, File.dirname(path))
        slowly(path) do
          send_under(path, 1, true)
          find_plans(path, false) if Underlay::LINES.include?(File.extname(path).downcase)
        end
      end

      # SketchUp stands still while a drawing is read, so the panel says first what it is waiting for.
      def slowly(path)
        return yield unless Underlay::LINES.include?(File.extname(path).downcase)

        js('say', File.extname(path).casecmp('.dwg').zero? && Underlay.autocad ? 'Đang nhờ AutoCAD đọc file DWG để giữ chữ. File lớn có thể mất một hai phút, SketchUp sẽ đứng yên.' : 'Đang đọc bản vẽ, SketchUp có thể đứng yên một lúc...')
        UI.start_timer(0.1, false) { guard { yield } }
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
        js('plansPlaced', Underlay.lay_out(@model, *request.values_at('path', 'rows', 'doc')).merge('path' => request['path']))
      end

      # asked: the user pressed the button for a file on another computer.
      def load_under(path, page, asked)
        return js('noUnder', { 'path' => path, 'page' => page, 'ask' => true }) if Underlay.elsewhere?(path) && !asked

        slowly(path) do
          send_under(path, page, false)
          js('say', '')
        rescue ArgumentError => e
          js('noUnder', { 'path' => path, 'page' => page, 'why' => e.message })
        end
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

        add, merged, did, left_out, unclear = parts_under(@model, doc, items, request['region'], ->(u) { [request['sizes'], u['roles']] })
        count = add.group_by { |p| p['type'] }.transform_values(&:size)
        named = { 'wall' => 'tường', 'column' => 'cột', 'door' => 'cửa đi', 'window' => 'cửa sổ' }
        notes = ["Đọc được #{named.filter_map { |k, v| "#{count[k]} #{v}" if count[k] }.join(', ')}."]
        notes << 'Mặt bằng không ghi chiều cao nên cửa lấy cao, bậu của loại đang chọn. Xem lại sau khi nhận.' if count['door'] || count['window']
        notes << "Chưa đặt được #{left_out.join(', ')}, cần vẽ tay." if left_out.any?
        @proposal = { 'status' => 'waiting', 'title' => 'Đọc từ bản vẽ lót', 'note' => (notes + unclear.first(6)).join(' '), 'ops' => { 'add' => add }, 'doc' => merged, 'model' => file_of(@model) }.merge(did)
        push_proposal
      end

      # What the drawings under some storeys show, fitted into doc: [parts, doc with them, what was added, ids that would
      # not fit, notes for the panel, notes for an AI client]. sizes_of gives for an underlay the heights of its doors and windows and the roles of its layers.
      def parts_under(model, doc, items, region, sizes_of)
        add = []
        unclear = []
        full = []
        failed = {}
        items.sort_by { |u| u['storey'] }.each do |item|
          more, notes, all = Underlay.walls(model, item, doc.merge('parts' => doc['parts'] + add), region, *sizes_of.(item))
          add += more
          name = items.size > 1 ? "Tầng #{item['storey']}: " : ''
          unclear += notes.map { |t| name + t }
          full += all.map { |t| name + t }
        rescue ArgumentError => e
          raise if items.size == 1

          failed[item['storey']] = e.message
        end
        raise ArgumentError, failed.map { |n, why| "Tầng #{n}: #{why}" }.join(' ') if add.empty?

        unclear = failed.map { |n, why| "Tầng #{n} chưa đọc được: #{why}" }.tap { |list| full = list + full } + unclear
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
        [add, merged, did, left_out, unclear, full]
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
        return true if same_file?

        raise ArgumentError, 'Bảng này thuộc file khác. Đóng bảng rồi mở lại để vẽ cho file đang mở.'
      end

      def build_now(doc, mode)
        same_model?
        # A wall moved in 3D a moment ago goes into the drawing first.
        return js('stale', { 'after' => mode }) if @dirty && plan_frame(@model)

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

      def repeat_now(number)
        same_model?
        doc = @doc || stored(@model, KEY)
        raise ArgumentError, 'Tầng này chưa có 3D. Bấm Dựng 3D trước.' unless doc

        count = repeat(@model, doc, number)
        js('told', { 'text' => "Đã chép 3D lên #{count} tầng phía trên. Sửa tầng này xong thì bấm chép lại." })
      end

      def live_text(result)
        return "Khối hở: #{result[:open].first(5).join(', ')}." if result[:open].any?

        return "Cần xem lại: #{said(result[:notes].first(2).join(' '))}" if result[:notes].any?

        result[:kept].any? ? "Giữ nguyên #{result[:kept].first(5).join(', ')} đã sửa tay trong 3D. Bấm Dựng 3D để chọn lại." : ''
      end

      # ---- section lines
      # A line or a frame of the panel becomes a section plane with hatched faces; pressed again it moves there. Its scene is
      # a button of its own.
      def cut(line)
        text, bad = cut_line(line)
        js('told', { 'text' => text, 'bad' => bad })
      end

      # All plans and sections of a drawing set, each with its scene, one at a time so that SketchUp answers in between.
      # One that fails does not stop the others.
      def cut_set(list)
        same_model?
        raise ArgumentError, 'Chưa chọn mặt bằng, mặt cắt nào.' if list.empty?

        raise ArgumentError, 'Đang tạo một bộ rồi.' if @set && @set[:lines].any?

        # A cut on show hides storeys: the view to come back to is the one before it.
        uncut if @before_cut
        view = view_now
        like = list.filter_map { |l| l['like'] }.uniq.to_h { |n| [n, tags_of(n)] }
        @set = { lines: list, size: list.size, made: [], renewed: [], notes: [], view: view, stairs: stairs, like: like }
        js('setRuns', 1)
        js('say', "Đang tạo 1/#{list.size}...")
        UI.start_timer(0.05, false) { visible? && guard { cut_next } }
      end

      def cut_next
        set = @set or return
        return end_set(set) if set[:stop] || set[:lines].empty?

        line = set[:lines].shift
        label = line['title'] || (line['size'] ? line['name'] : "Mặt cắt #{line['name']}-#{line['name']}")
        begin
          plane = section_of(line['id'])
          known = cut_page(line['id'], plane)
          # A scene made before keeps its tags unless the user chose others for it. One from the file is never touched.
          dress = set[:view] && !line['title'] && !line['scene'] && (known.nil? || line['like'])
          wear(set, line) if dress
          plane.set_attribute(SECTION_DICT, 'hide_tags', tags_off(false).map(&:name)) if dress && plane
          text, bad = cut_line(line)
          redress(set, line, known) if dress && known && !bad
          if bad
            set[:notes] << text
          elsif known || line['scene']
            set[:renewed] << label
          else
            make_scene(line['id'])
            set[:made] << label
          end
        rescue StandardError => e
          raise unless same_file?

          set[:notes] << "#{label}: #{said(e.message)}"
        end
        if set[:lines].any?
          js('say', "Đang tạo #{set[:size] - set[:lines].size + 1}/#{set[:size]}...")
          return UI.start_timer(0.05, false) { visible? && guard { cut_next } }
        end
        end_set(set)
      rescue StandardError
        @set = nil
        js('setRuns', 0)
        raise
      end

      def end_set(set)
        left = set[:lines].size
        @set = nil
        js('setRuns', 0)
        uncut
        view_back(set[:view]) if set[:view]
        text = [("Đã tạo #{set[:made].size} scene" if set[:made].any?), ("cập nhật #{set[:renewed].size} scene" if set[:renewed].any?)].compact.join(', ')
        text = "#{text[0].upcase}#{text[1..]}. Từ đây đừng Ctrl+Z lùi qua lúc cắt." unless text.empty?
        set[:notes] << "Đã dừng, còn #{left} bản chưa tạo." if left.positive?
        js('told', { 'text' => [text, *set[:notes]].reject(&:empty?).join(' '), 'bad' => set[:notes].any? })
      end

      # What the list of the drawing set needs: where the stair is, the scenes to take tags from, and the one for sections
      # when the view on screen leaves the solids of the stair out, as a scene with 2D symbols does.
      def set_list
        return {} unless same_file?

        found = stairs
        mine = @model.entities.grep(Sketchup::SectionPlane).select { |s| s.get_attribute(SECTION_DICT, 'panel_cut') }.map { |s| s.get_attribute(SECTION_DICT, 'scene') }
        pages = @model.pages.reject { |p| mine.include?(p.name) || !p.use_hidden_layers? }
        { 'stair' => stair_box(found), 'scenes' => pages.map(&:name), 'solid' => solid_scene(found, pages)&.name }
      end

      def solid_scene(found, pages)
        stair = found.max_by { |f| f[:size] } or return nil
        needs = Hash.new(0)
        walk = lambda do |definition, tags, depth|
          faces = definition.bounds.depth > 100.mm ? definition.entities.grep(Sketchup::Face) : []
          faces.group_by(&:layer).each { |l, list| needs[(tags + [l]).uniq] += list.size }
          next if depth > 3

          definition.entities.each { |e| walk.call(e.definition, tags + [e.layer], depth + 1) if e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
        end
        walk.call(stair[:entity].definition, stair[:tags], 0)
        # Sections show every storey anyway.
        needs = needs.map { |tags, n| [tags.reject { |l| PlanSync.storey?(l.name) }, n] }
        count = ->(on) { needs.sum { |tags, n| tags.all?(&on) ? n : 0 } }
        now = count.call(->(l) { shown_now?(l) })
        best = pages.map { |p| [p, count.call(->(l) { shown_in?(p, l) })] }.max_by { |p, n| [n, p.name.match?(/3d/i) ? 1 : 0] }
        best && best[1] > now * 2 ? best[0] : nil
      end

      def shown_now?(layer)
        folder = layer.folder
        folder = folder.folder while folder&.visible?
        layer.visible? && folder.nil?
      end

      # A scene lists the tags it switches from their default, and the folders it hides.
      def shown_in?(page, layer)
        on = listed_on?(page, layer)
        folders = @page_tags[:folders] ||= page.layer_folders || []
        folder = layer.folder
        folder = folder.folder while folder && !folders.include?(folder)
        folder.nil? && on
      end

      def listed_on?(page, layer)
        @page_tags = { of: page } unless @page_tags && @page_tags[:of] == page
        turned = @page_tags[:layers] ||= (page.layers || []).to_h { |l| [l, true] }
        turned.key?(layer) == ((layer.page_behavior & 1) == 1)
      end

      # Tags and their folders as a scene shows them. Read without going there, which would bring its sun and style along.
      def tags_of(name)
        page = @model.pages[name] or raise ArgumentError, "Không còn scene #{name}. Mở lại danh sách."
        @page_tags = nil
        off = page.layer_folders || []
        tags_now.to_h { |l, _on| [l, l.is_a?(Sketchup::Layer) ? listed_on?(page, l) : !off.include?(l)] }
      end

      def tags_now
        folders = []
        @model.layers.each { |l| f = l.folder; (folders << f; f = f.folder) while f }
        (@model.layers.to_a + folders.uniq).to_h { |l| [l, l.visible?] }
      end

      def put_tags(tags)
        tags.each { |l, on| l.visible = on if l.valid? && !l.name.start_with?(SECTION_TAG_PREFIX) && l.visible? != on }
      end

      # The tags a new drawing starts from: those of the scene chosen for it, or those on screen before the set.
      def wear(set, line)
        @model.start_operation('Create Section', true, false, true)
        put_tags(line['like'] ? set[:like][line['like']] : set[:view][:tags])
        @model.commit_operation
      end

      def redress(set, line, page)
        at_once { @model.pages.selected_page = page }
        wear(set, line)
        show_storeys(line)
        page.update(PAGE_USE_LAYER_VISIBILITY)
      end

      def at_once
        options = @model.options['PageOptions']
        slide = options['ShowTransition']
        options['ShowTransition'] = false
        yield
      ensure
        options['ShowTransition'] = slide
      end

      SUN = %w[DisplayShadows ShadowTime Light Dark UseSunForAllShading DisplayOnAllFaces DisplayOnGroundPlane DisplayFromEdges].freeze unless const_defined?(:SUN, false)

      # New scenes leave SketchUp on the last of them: the scene, tags, section and camera of before come back.
      def view_now
        { page: @model.pages.selected_page, tags: tags_now, style: @model.styles.selected_style, sun: SUN.to_h { |k| [k, @model.shadow_info[k]] }, plane: @model.entities.active_section_plane, camera: copy_of(@model.active_view.camera) }
      end

      def view_back(view)
        @model.start_operation('Hide Section', true, false, true)
        at_once do
          @model.pages.selected_page = view[:page] if view[:page]&.valid?
          view[:tags].each { |l, on| l.visible = on if l.valid? && l.visible? != on }
          @model.styles.selected_style = view[:style] if view[:style] && @model.styles.include?(view[:style]) && @model.styles.selected_style != view[:style]
          view[:sun].each { |k, v| @model.shadow_info[k] = v unless @model.shadow_info[k] == v }
          @model.entities.active_section_plane = view[:plane] if view[:plane].nil? || view[:plane].valid?
          @model.active_view.camera = view[:camera]
        end
        @model.commit_operation
      end

      # [what to say, true when nothing was cut]
      def cut_line(line)
        same_model?
        house = house_group
        raise ArgumentError, 'Chưa có 3D để cắt. Bấm Dựng 3D trước.' unless house || line['title'] || solids_there?

        AISketchBridge.ensure_root_editing_context(@model)
        # The house may have been moved or turned in SketchUp.
        ask = cut_request(line, house ? house.transformation : Geom::Transformation.new)
        planes = @model.entities.grep(Sketchup::SectionPlane)
        old = section_of(line['id'])
        name = line['title'] || (line['size'] ? line['name'] : "Mặt cắt #{line['name']}-#{line['name']}")
        chosen = line['scene'] && @model.pages[line['scene']]
        page = chosen || cut_page(line['id'], old)
        taken = @model.pages[name] && (old.nil? || @model.pages[name] != page) && !line['title']
        raise ArgumentError, "Trong file đã có section hoặc scene khác tên #{name}. Đổi tên ở đây." if planes.any? { |s| s != old && s.name == name } || taken

        @before_cut ||= { camera: copy_of(@model.active_view.camera), style: @model.styles.selected_style, tags: {} }
        ask.update('model_token' => AISketchBridge.model_token(@model), 'deadline' => Time.now.to_f + 60, 'name' => name)
        ask['hide_tags'] = tags_off(false).map(&:name) unless page || line['title']
        result = old ? move_cut(old, page, ask, !chosen.nil?) : AISketchBridge.create_section(@model, ask, panel_cut: line['id'])
        show_storeys(line) unless page || line['title']
        page ||= @model.pages[name]
        (@cut_pages ||= {})[[file_of(@model), line['id']]] = page
        scene_names
        text = result['empty_cut'] ? "#{name} không cắt qua khối nào." : "Đã cắt #{name}.#{" Scene #{page.name} đã cập nhật." if page}"
        text += " #{result['open_parts_skipped']} khối hở không tô hatch được." if result['open_parts_skipped'].to_i.positive?
        [text, result['empty_cut'] == true]
      end

      # A house the plan did not draw can be cut as well.
      def solids_there?
        @model.entities.any? { |e| (e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)) && !e.get_attribute(SECTION_DICT, 'section_faces') }
      end

      # Tags that are off now, those of storeys or the others. What is off is neither drawn nor hatched, except a storey:
      # the view on screen shows one of them, and the cut may go through another.
      def tags_off(storeys)
        open = ->(folder) { folder.nil? || (folder.visible? && open.call(folder.folder)) }
        @model.layers.select { |l| (!l.visible? || !open.call(l.folder)) && !l.name.start_with?(SECTION_TAG_PREFIX) && PlanSync.storey?(l.name) == storeys }
      end

      # A plan shows the storeys it goes through, a section all of them. Part of the same Undo step as the cut; as they were
      # again with "Hiện lại cả nhà".
      def show_storeys(line)
        storeys = @model.layers.select { |l| PlanSync.storey?(l.name) }
        wanted = line['size'] ? storeys_at(section_of(line['id']), line['cut']) : storeys
        wanted = storeys if wanted.empty?
        turn = storeys.reject { |l| l.visible? == wanted.include?(l) }
        return if turn.empty?

        turn.each { |l| @before_cut[:tags][l] = l.visible? unless @before_cut[:tags].key?(l) }
        @model.start_operation('Create Section', true, false, true)
        turn.each { |l| l.visible = !l.visible? }
        @model.commit_operation
      end

      # Tags of storeys with something on both sides of a level plane. Where no stair goes on up, the storey whose stair
      # arrives here as well: that stair belongs to the plan.
      def storeys_at(plane, cut)
        level = AISketchBridge.plane_of(plane)[0].z
        found = []
        walk = lambda do |entities, tr, depth|
          entities.each do |e|
            next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)

            world = tr * e.transformation
            if PlanSync.storey?(e.layer.name)
              low, high = (0..7).map { |i| e.definition.bounds.corner(i).transform(world).z }.minmax
              found << e.layer if low < level && high > level
            elsif depth < 2
              walk.call(e.definition.entities, world, depth + 1)
            end
          end
        end
        walk.call(@model.entities, IDENTITY, 0)
        steps = (@set && @set[:stairs]) || stairs
        unless steps.any? { |f| f[:low] < level && f[:high] > level }
          floor = level - cut.mm
          steps.each { |f| found << f[:storey] if f[:storey] && f[:low] < floor - 1000.mm && f[:high].between?(floor - 400.mm, floor + 1500.mm) }
        end
        found.uniq
      end

      # Stairs of the model: corners and heights in the world, tags from the top down to the stair, the storey it is on.
      def stairs
        found = []
        nodes = 0
        walk = lambda do |entities, tr, tags|
          entities.each do |e|
            next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
            return if (nodes += 1) > 20_000

            world = tr * e.transformation
            chain = tags + [e.layer]
            if [e.layer.name, e.name.to_s, e.definition.name].any? { |t| PlanSync.stair?(t) }
              pts = (0..7).map { |i| e.definition.bounds.corner(i).transform(world) }
              x, y, z = %i[x y z].map { |k| pts.map(&k).minmax }
              found << { entity: e, pts: pts, low: z[0], high: z[1], tags: chain, storey: chain.reverse.find { |l| PlanSync.storey?(l.name) }, size: (x[1] - x[0]) * (y[1] - y[0]) }
            elsif tags.size < 4
              walk.call(e.definition.entities, world, chain)
            end
          end
        end
        walk.call(@model.entities, IDENTITY, [])
        found
      end

      # The stair of the house in the axes of the panel, [x0, y0, x1, y1] in mm, so that a section can go through it.
      def stair_box(found)
        frame = plan_frame(@model) or return nil
        back = frame.inverse
        boxes = found.map do |f|
          pts = f[:pts].map { |q| q.transform(back) }
          [pts.map(&:x).min, pts.map(&:y).min, pts.map(&:x).max, pts.map(&:y).max].map { |v| v.to_mm.round }
        end
        boxes.select { |x0, y0, x1, y1| [x1 - x0, y1 - y0].min >= 700 && [x1 - x0, y1 - y0].max <= 12_000 }.max_by { |x0, y0, x1, y1| (x1 - x0) * (y1 - y0) }
      end

      def house_group
        @model.entities.grep(Sketchup::Group).find { |g| g.name == HOUSE }
      end

      # What create_section takes, for a line ({a, b, look, low, high}) or a frame ({at, size, angle, base, cut}) of the panel.
      def cut_request(line, move)
        place = ->(x, y, z) { Geom::Point3d.new(x.mm, y.mm, z.mm).transform(move).to_a.map { |v| v * 25.4 } }
        out = line['scale'] ? { 'scale' => line['scale'] } : {}
        if line['size']
          x, y, z = place.call(*line['at'], line['base'] + line['cut'])
          turned = Geom::Vector3d.new(Math.cos(line['angle'] * Math::PI / 180), Math.sin(line['angle'] * Math::PI / 180), 0).transform(move)
          out.update('kind' => 'plan', 'elevation_mm' => z - line['cut'], 'cut_height_mm' => line['cut'])
          # A plane from the file whose frame nobody touched: hatched only, its scene keeps its view.
          return out if line['keep_view']

          half = line['size'].map { |n| n / 2.0 }
          return out.merge('rotate_deg' => (Math.atan2(turned.y, turned.x) * 180 / Math::PI).round(4),
                           'crop_mm' => [[x - half[0], y - half[1]], [x + half[0], y + half[1]]])
        end
        a, b = line.values_at('a', 'b').map { |p| place.call(p[0], p[1], 0) }
        out.update('kind' => 'section', 'line_mm' => [a.first(2), b.first(2)], 'look' => line['look'])
        out['crop_mm'] = [[0, line['low'] + a[2]], [Math.hypot(b[0] - a[0], b[1] - a[1]), line['high'] + a[2]]] if line['low'] && line['high']
        out
      end

      # The scene of a section line. Undo gives a section its old name back, not its scene, so the scene is kept in mind.
      def cut_page(id, plane)
        known = (@cut_pages || {})[[file_of(@model), id]]
        known = nil unless known && known.valid? && @model.pages.include?(known)
        known || (plane && (@model.pages[plane.get_attribute(SECTION_DICT, 'scene').to_s] || @model.pages[plane.name]))
      end

      # chosen: the user said which scene this section belongs to.
      def move_cut(plane, page, ask, chosen)
        name = ask['name']
        # The plane was there before the panel took it, so its scene keeps its name.
        own_scene = plane.get_attribute(SECTION_DICT, 'own') == true
        if ask['kind'] == 'plan'
          origin = Geom::Point3d.new(0, 0, (ask['elevation_mm'] + ask['cut_height_mm']).mm)
          normal = Z_AXIS.reverse
          crop = AISketchBridge.section_crop(ask['crop_mm'], ORIGIN, X_AXIS, Y_AXIS, ask['rotate_deg'])
        else
          origin, normal, along = AISketchBridge.section_line(*ask['line_mm'], ask['look'])
          crop = AISketchBridge.section_crop(ask['crop_mm'], origin, along, Z_AXIS)
        end
        @model.start_operation('Move Section', true)
        begin
          plane.set_plane([origin, normal])
          plane.name = name
          plane.set_attribute(SECTION_DICT, 'hide_tags', ask['hide_tags']) if ask['hide_tags'] && !own_scene
          plane.set_attribute(SECTION_DICT, 'scene', own_scene && page ? page.name : name)
          AISketchBridge.store_crop(plane, crop)
          AISketchBridge.store_section_pen(plane, AISketchBridge.section_pen(ask, plane))
          faces = @model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
          tag = "#{SECTION_TAG_PREFIX}#{name}"[0, 64]
          faces.layer.name = tag if faces && faces.layer.name.start_with?(SECTION_TAG_PREFIX) && @model.layers[tag].nil?
          plane.activate
          # Hatched for the first time: only in its own scene, never in the scene that happens to be on screen.
          shown = faces && !chosen ? nil : [page&.name].compact
          result = AISketchBridge.rebuild_section(@model, plane, AISketchBridge.section_fill_of({}, plane), shown)
          AISketchBridge.show_only_tag(@model, result['faces_tag'])
          @model.commit_operation
        rescue StandardError
          @model.abort_operation
          raise
        end
        # Outside of the step: a scene must not hold what Undo can take away.
        AISketchBridge.use_cut_style(@model, result['cut_line_mm'])
        AISketchBridge.aim_section(@model, plane)
        if page
          page.name = name if page.name != name && !own_scene
          # Without a crop the scene of the user keeps its own view; its style has to be one that shows hatches.
          flags = PAGE_USE_SECTION_PLANES
          flags |= PAGE_USE_RENDERING_OPTIONS if own_scene
          flags |= PAGE_USE_CAMERA unless own_scene && crop.nil?
          page.update(flags)
          AISketchBridge.watch_section(@model, plane, [page])
        end
        result
      end

      # Section planes already in the file come into the panel as lines and frames, so they can be moved, cropped and hatched
      # there. known: the ids the panel has.
      def take_sections(known)
        same_model?
        house = house_group
        back = house ? house.transformation.inverse : Geom::Transformation.new
        # Corners of the house itself, not of its box in the model, which grows when the house is turned.
        corners = house ? (0..7).map { |i| house.definition.bounds.corner(i).transform(house.transformation) } : []
        @model.entities.each { |e| corners.concat((0..7).map { |i| e.bounds.corner(i) }) unless e.is_a?(Sketchup::SectionPlane) || e.get_attribute(SECTION_DICT, 'section_faces') } unless house
        planes = @model.entities.grep(Sketchup::SectionPlane).reject { |s| known.include?(s.get_attribute(SECTION_DICT, 'panel_cut')) }
        raise ArgumentError, planes.empty? ? 'Không có section nào khác trong file. Section nằm trong group thì chưa lấy được.' : 'File chưa có mô hình.' if planes.empty? || corners.empty?

        all = @model.entities.grep(Sketchup::SectionPlane)
        linked = all.filter_map { |s| s.get_attribute(SECTION_DICT, 'panel_cut') }
        # The panel tells sections apart by name: the second one of a name gets a number, in SketchUp as well.
        taken = (all - planes).map(&:name)
        names = all.map(&:name)
        rows = planes.each_with_index.filter_map do |sp, i|
          row = section_row(sp, corners, back)
          next unless row

          title = sp.name
          title = (1..).lazy.map { |n| "Section #{n}" }.find { |n| !names.include?(n) } if title.empty?
          title = (2..).lazy.map { |n| "#{sp.name} #{n}" }.find { |n| !names.include?(n) } if taken.include?(title)
          names << title
          taken << title
          [sp, row.merge('id' => "#{row['size'] ? 'VIEW' : 'CUT'}-#{(Time.now.to_f * 1000).to_i.to_s(36)}#{i}", 'title' => title, 'scale' => sp.get_attribute(SECTION_DICT, 'scale'),
                         'own' => sp.get_attribute(SECTION_DICT, 'section_kind').nil? || nil, 'scene' => scene_of(sp, title)).compact]
        end
        if rows.any?
          @model.start_operation('Link Sections', true)
          rows.each do |sp, row|
            sp.name = row['title'] if !sp.name.empty? && sp.name != row['title']
            sp.set_attribute(SECTION_DICT, 'panel_cut', row['id'])
            sp.set_attribute(SECTION_DICT, 'own', true) if row['own']
          end
          @model.commit_operation
        end
        scene_names
        js('sectionsTaken', { 'list' => rows.map(&:last), 'skipped' => planes.size - rows.size, 'linked' => linked })
      end

      # SketchUp does not tell which section a scene shows, so it is found by name, else the user picks it in the panel.
      def scene_of(plane, title)
        [plane.get_attribute(SECTION_DICT, 'scene').to_s, title].find { |n| @model.pages[n] }
      end

      def scene_names
        js('sceneNames', @model.pages.map(&:name))
      end

      # nil for a plane that slopes or looks up.
      def section_row(plane, corners, back)
        origin, normal = AISketchBridge.plane_of(plane)
        crop = AISketchBridge.stored_crop(plane)
        mm = ->(p) { p.transform(back).to_a.map { |v| (v * 25.4).round(1) } }
        if normal.z < -0.999
          across = crop ? Geom::Vector3d.new(*crop['across']) : X_AXIS.transform(back.inverse)
          up = crop ? Geom::Vector3d.new(*crop['up']) : Z_AXIS.cross(across)
          spans = crop ? (0..1).map { |i| [crop['min'][i].mm, crop['max'][i].mm] } : [across, up].map { |v| spread(corners, ORIGIN, v, 1000.mm) }
          mid = spans.map { |low, high| (low + high) / 2 }
          at = mm.call(Geom::Point3d.new(across.x * mid[0] + up.x * mid[1], across.y * mid[0] + up.y * mid[1], origin.z))
          turned = across.transform(back)
          return { 'at' => at.first(2), 'z' => at[2], 'cropped' => crop ? true : nil, 'size' => spans.map { |low, high| ((high - low) * 25.4).round(1) }, 'angle' => (Math.atan2(turned.y, turned.x) * 180 / Math::PI).round(1) }
        end
        return nil if normal.z.abs > 0.001

        along = crop ? Geom::Vector3d.new(*crop['across']) : Geom::Vector3d.new(normal.y, -normal.x, 0)
        from = crop ? Geom::Point3d.new(*crop['origin'].map(&:mm)) : origin
        low, high = crop ? [crop['min'][0].mm, crop['max'][0].mm] : spread(corners, from, along, 500.mm)
        a, b = [low, high].map { |n| mm.call(from.offset(along, n)) }
        out = { 'a' => a.first(2), 'b' => b.first(2), 'look' => (along.x * normal.y - along.y * normal.x).positive? ? 'left' : 'right' }
        out.update('low' => (crop['min'][1] + a[2]).round(1), 'high' => (crop['max'][1] + a[2]).round(1)) if crop
        out
      end

      def spread(corners, from, along, more)
        ends = corners.map { |p| (p - from).dot(along) }
        [ends.min - more, ends.max + more]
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
        make_scene(id)
        js('told', { 'text' => "Đã tạo scene #{name}. Từ đây đừng Ctrl+Z lùi qua lúc cắt." })
      end

      def make_scene(id)
        plane = section_of(id)
        name = plane.name
        faces = @model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
        layer = faces ? faces.layer : AISketchBridge.section_tag(@model, name)
        (@cut_pages ||= {})[[file_of(@model), id]] = AISketchBridge.section_scenes(@model, plane, name, layer, []).first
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
          @before_cut[:tags].each { |l, on| l.visible = on if l.valid? }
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
        own = plane.get_attribute(SECTION_DICT, 'own') == true
        uncut if @model.entities.active_section_plane == plane
        @model.start_operation('Delete Section', true)
        begin
          faces = @model.entities.grep(Sketchup::Group).find { |g| g.get_attribute(SECTION_DICT, 'section_faces') == plane.persistent_id.to_s }
          tag = faces&.layer
          AISketchBridge.erase_section_faces(@model, plane)
          # What the user placed stays: only the hatch goes.
          plane.erase! unless own
          @model.pages.erase(page) if page && !own
          @model.layers.remove(tag) if tag && tag.name.start_with?(SECTION_TAG_PREFIX)
          @model.commit_operation
        rescue StandardError
          @model.abort_operation
          raise
        end
        js('told', { 'text' => own ? 'Đã gỡ hatch. Section và scene đặt sẵn vẫn còn.' : 'Đã xóa section. Đường cắt vẫn còn trên bảng.' })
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
        if same_file? && @dirty && (doc || stored(@model, KEY)) && (got = pulled(@model, doc || stored(@model, KEY)))
          doc, @links, = got
          @links_for = @model
        end
        watch(false)
        @doc = nil
        @dialog = nil
        store_only(@model, doc) if doc && same_file? && doc != stored(@model, KEY)
      ensure
        @links = nil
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
