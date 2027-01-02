module AISketchBridge
  # The SketchUp half of PlanSync: reads the solids that stand for parts of the 2D plan, notices when they were changed,
  # and finds walls, columns, beams and slabs in a model that has no plan yet.
  module Plan2d
    %i[LINK_KEY MAX_NODES SCAN_SECONDS].each { |c| remove_const(c) if const_defined?(c, false) }
    LINK_KEY = 'plan2d_links'
    MAX_NODES = 20_000
    SCAN_SECONDS = 20.0

    class << self
      # ---- links
      # Those the panel works with, else those of the file. A file of an older version has none: they are made from its last build.
      def links_of(model)
        return @links if @links && @links_for.equal?(model)

        built = stored(model, BUILT_KEY) || {}
        rows = PlanCheck.stored(model).select { |e| e['house'] == HOUSE && built.key?(e['id']) }.to_h { |e| [e['id'], e] }
        list = (stored(model, LINK_KEY) || {})['list']
        unless list.is_a?(Array)
          return rows.map { |id, e| PlanSync.link([id], e['entity'], HOUSE, PlanSync.expected(body_of(built[id]))) }
        end
        # An older version of the plugin may have built in between.
        other = list.select { |l| (e = l['house'] && rows[l['ids'][0]]) && l['entity'] != e['entity'] }
        gathered(model, other) { other.each { |l| l['entity'] = rows[l['ids'][0]]['entity'] unless find_solid(model, l['entity']) } }
        list
      end

      def body_of(text)
        JSON.parse(text).to_h.transform_keys(&:to_sym)
      end

      def find_solid(model, id)
        id = id.to_i
        found = @at_hand&.fetch(id, false)
        return nil if found.nil? && @at_hand
        # A group that got a definition of its own in between has new entities.
        found = model.find_entity_by_persistent_id(id) unless found && found.valid?
        found if found&.valid? && found.respond_to?(:definition)
      end

      # SketchUp goes through the whole model for each call, however many ids it is asked for: 290 solids one by one take
      # 0.9 s, at once 5 ms. So the solids of these links are looked up together for as long as the block runs.
      def gathered(model, links)
        outer = @at_hand
        ids = links.map { |l| l['entity'].to_i }.uniq
        ids -= outer.keys if outer
        found = ids.empty? ? [] : Array(model.find_entity_by_persistent_id(ids))
        @at_hand = (outer || {}).merge(ids.zip(found).to_h)
        yield
      ensure
        @at_hand = outer
      end

      # A box around a box that is turned is too large, so a solid that is not square to the axes is measured by its corners.
      def box_of(entity, tr)
        world = tr * entity.transformation
        square = [tr, world].all? { |t| [t.xaxis, t.yaxis].all? { |v| v.to_a.count { |c| c.abs < 1e-6 } == 2 } }
        inside = entity.definition.entities
        return AISketchBridge.world_bounds_mm(entity, tr).values_at('min', 'max').flatten if square || inside.any? { |e| e.respond_to?(:definition) }

        box = Geom::BoundingBox.new
        inside.grep(Sketchup::Face).flat_map(&:vertices).uniq.each { |v| box.add(v.position.transform(world)) }
        return AISketchBridge.world_bounds_mm(entity, tr).values_at('min', 'max').flatten if box.empty?

        [box.min, box.max].flat_map { |p| AISketchBridge.round_pt_mm(p) }
      end

      # ---- frames
      # Where the house stands. An open group gives its own place as none, so it is remembered from before it was opened.
      def house_frame(model, group)
        @frames ||= {}
        open = model.active_path.to_a.include?(group)
        return @frames[group.persistent_id] if open

        @frames[group.persistent_id] = group.transformation
      end

      # The house of the plan, when its place is known now.
      def plan_frame(model)
        group = model.entities.grep(Sketchup::Group).find { |g| g.name == HOUSE }
        group ? house_frame(model, group) : IDENTITY
      end

      # The ways from the model down to a definition: [[groups, axes]], for solids the plan did not draw.
      def ways(around, seen)
        seen[around] ||= around.instances.flat_map do |g|
          next [[[g], g.transformation]] if g.parent.is_a?(Sketchup::Model)

          ways(g.parent, seen).map { |chain, tr| [chain + [g], tr * g.transformation] }
        end
      end

      # ---- solids
      # entity => solid as PlanSync takes it, nil for one that is gone. nil instead of the list when the place of the house is not known.
      def look(model, links)
        return {} if links.empty?

        gathered(model, links) do
          homes = homes(model, links)
          homes && links.to_h do |l|
            entity = find_solid(model, l['entity'])
            tr = entity && homes[entity.parent]&.last
            [l['entity'], tr && solid_of(entity, tr, l)]
          end
        end
      end

      # was: the link, to leave out reading what is plainly as it was.
      def solid_of(entity, tr, was = nil)
        box = box_of(entity, tr)
        faces = entity.definition.entities.grep(Sketchup::Face)
        return was.slice(*PlanSync::SHAPE) if was && faces.size == 6 && plain?(was) && was['box'].zip(box).all? { |a, b| (a - b).abs <= 0.2 }

        return { 'box' => box, 'odd' => 'có group con bên trong' } if entity.definition.entities.any? { |e| e.respond_to?(:definition) }
        return { 'box' => box, 'odd' => 'không có mặt' } if faces.empty?
        return { 'box' => box, 'odd' => 'quá nhiều mặt' } if faces.size > BentWalls::FACES.max

        wall = AISketchBridge.read_wall(entity, tr)
        if wall
          way = wall[:along].x.abs > 0.99999 ? 'x' : wall[:along].y.abs > 0.99999 ? 'y' : nil
          return { 'box' => box, 'odd' => 'nghiêng so với trục X, Y' } unless way

          return PlanSync.upright(box, way, wall[:state])
        end
        flat_solid(entity, tr, faces, box) || bent_solid(entity, tr, faces, box) || { 'box' => box, 'odd' => 'không phải khối hộp' }
      end

      def plain?(link)
        link['openings'].to_a.empty? && %w[contour points holes stretches odd].none? { |k| link[k] }
      end

      # One level top, one level underside, everything else upright: a slab of any outline, a beam, a column.
      def flat_solid(entity, tr, faces, box)
        world = tr * entity.transformation
        up = faces.map { |f| f.normal.transform(world).normalize.z }
        return nil unless up.all? { |z| z.abs < 0.001 || z.abs > 0.999 }

        level = faces.zip(up).select { |_, z| z.abs > 0.999 }.map(&:first)
        return nil unless level.size == 2

        top = level.max_by { |f| f.vertices[0].position.transform(world).z }
        flat = ->(loop) { loop.vertices.map { |v| v.position.transform(world).to_a.first(2).map { |c| PlanSync.num(c.to_mm) } } }
        ring = WallOpenings.send(:drop_straight, flat.call(top.outer_loop))
        return nil if ring.size > 200

        holes = (top.loops - [top.outer_loop]).map { |l| WallOpenings.send(:drop_straight, flat.call(l)) }
        out = { 'box' => box.map { |v| PlanSync.num(v) }, 'openings' => [] }
        out['points'] = ring unless PlanSync.rectangle?(ring)
        # A parapet is too low for read_wall.
        out['along'] = box[3] - box[0] >= box[4] - box[1] ? 'x' : 'y' if out['points'].nil? && holes.empty?
        out['holes'] = holes if holes.any?
        # An L of walls is a flat solid too; as high as a storey it is walls.
        box[5] - box[2] >= BentWalls::MIN_HEIGHT && (out['points'] || out['holes']) ? nil : out
      end

      def bent_solid(entity, tr, faces, box)
        return nil unless BentWalls::FACES.cover?(faces.size) && box[5] - box[2] >= BentWalls::MIN_HEIGHT

        rings = AISketchBridge.face_rings(faces, tr * entity.transformation)
        found = BentWalls.stretches(rings)
        doors = found.sum { |s| s[:state][:openings].select { |o| o[:kind] == 'door' }.sum { |o| (o[:to] - o[:from]) * s[:thickness] } }
        area = ->(r) { r.zip(r.rotate).sum { |a, b| a[0] * b[1] - b[0] * a[1] }.abs / 2.0 }
        under = rings.select { |f| f[:normal][2] < -0.999 && (f[:ring][0][2] - box[2]).abs < 1 }.sum { |f| area.call(f[:ring]) - f[:holes].sum(&area) }
        list = PlanSync.bent(found, under + doors)
        list && { 'box' => box.map { |v| PlanSync.num(v) }, 'openings' => [], 'stretches' => list }
      rescue ArgumentError
        nil
      end

      # Solids the user copied or drew in the groups the plan draws into, and copies of linked solids beside them.
      def strays(model, links)
        homes = homes(model, links) or return []
        known = links.to_h { |l| [l['entity'].to_i, true] }
        kinds = (@doc || stored(model, KEY) || {})['parts'].to_a.to_h { |p| [p['id'], p['type']] }
        likes = {}.compare_by_identity
        linked = links.filter_map { |l| (e = find_solid(model, l['entity'])) && [l, e] }
        linked.each { |l, e| likes[e.definition] = kinds[l['ids'][0].sub(/\.\d+\z/, '')] || kinds[l['ids'][0]] }
        around = linked.group_by { |_, e| e.parent }.map { |parent, list| [parent, homes[parent], list[0][0]['house']] }.select { |_, home, _| home }
        # A wall drawn in a storey whose walls are all gone or not there yet still lies in a group of the plan.
        around.select { |_, _, house| house }.map { |_, (chain, _), _| chain[1] }.compact.uniq.each do |level|
          level.definition.entities.grep(Sketchup::Group).each do |g|
            next if around.any? { |parent, _, _| parent == g.definition } || g.definition.instances.size > 1

            home = routes(g.definition, {}.compare_by_identity, model).find { |chain, _| chain[1] == level }
            around << [g.definition, home, HOUSE] if home
          end
        end
        around.flat_map do |parent, (chain, tr), house|
          type = chain.last && KIND_TAGS.key(chain.last.name)
          parent.entities.select { |e| e.respond_to?(:definition) && !known[e.persistent_id] && !e.hidden? }.filter_map do |e|
            sort = likes[e.definition] || (house && type)
            next unless %w[wall column beam slab].include?(sort)

            solid = solid_of(e, tr)
            { 'entity' => e.persistent_id.to_s, 'name' => e.name.to_s, 'type' => sort, 'house' => house, 'solid' => solid } unless solid['odd']
          end
        end
      end

      # ---- 3D into the plan
      # [doc, links, what was done], or nil when it cannot be told now.
      def pulled(model, doc)
        links = links_of(model)
        doc, links, back = came_back(model, doc, links)
        now, more = gathered(model, links) { [look(model, links), strays(model, links)] }
        return nil unless now

        before = [doc, links]
        doc, links, did = PlanSync.pull(doc, links, now, more)
        (@gone ||= {}).merge!(PlanSync.lost(before, [doc, links], now)) unless did['lost']
        did['added'] |= back
        remember_prints(doc, links, now) if PlanSync.any?(did)
        [doc, links, did]
      end

      # Undo in SketchUp may bring back what was deleted there: it is the same part again, with its type and its doors.
      def came_back(model, doc, links)
        here = links.to_h { |l| [l['entity'], true] }
        away = (@gone || {}).reject { |id, _| here[id] }
        return [doc, links, []] if away.empty?

        alive = gathered(model, away.keys.map { |id| { 'entity' => id } }) { away.select { |id, _| find_solid(model, id) } }
        alive.empty? ? [doc, links, []] : PlanSync.returned(doc, links, alive)
      end

      # The drawing follows these solids, so the next build leaves them as they are. One of the plan that runs into a
      # column now is cut there, as if it had been drawn so.
      def remember_prints(doc, links, now)
        fresh = links.select { |l| l.delete('fresh') }
        made = begin
          bodies(doc)[0].to_h { |b| [b[:id], b] }
        rescue ArgumentError
          {}
        end
        fresh.each do |l|
          own = l['ids'].map { |id| id.sub(/\.\d+\z/, '') }
          l['ids'] |= made.keys.select { |id| l['ids'].include?(id.sub(/\.\d+\z/, '')) && links.none? { |o| o != l && o['ids'].include?(id) } } unless l['house'] || own.empty?
          l['prints'] = l['ids'].to_h do |id|
            good = made[id] && (l['house'].nil? || PlanSync.same?(PlanSync.expected(made[id]), now[l['entity']] || l))
            [id, good ? print_of(made[id]) : nil]
          end
        end
      end

      # The drawing with what was changed in 3D, for a caller outside of the panel. The next build in this call knows the links.
      def caught_up(model, doc)
        return doc unless doc

        found, links, = pulled(model, doc)
        return doc unless found

        @links = links
        @links_for = model
        found
      end

      # Something in the model changed. SketchUp may tell it several times for one move.
      def model_changed
        # Lines of a section that are still being read are of the model before.
        @look_turn = @look_turn.to_i + 1
        return if @building

        @dirty = true
        return if @asking || !visible?

        @asking = UI.start_timer(0.25, false) do
          @asking = nil
          js('stale', {}) if visible? && @dirty && @loaded
        end
      end

      # Another file took the place of this one, often in the same Model object.
      def file_changed
        @gone = nil
        forget_links
        return unless visible? && @loaded

        UI.start_timer(0, false) { guard { load_plan } if visible? && @epoch != AISketchBridge.model_epoch }
      end

      # ---- a model without a plan
      # Everything in the model that may be a part: [found, what was left out].
      def solids_in(model, links)
        known = links.to_h { |l| [l['entity'].to_i, true] }
        frame = plan_frame(model)
        raise ArgumentError, 'Đóng group đang mở trong SketchUp rồi bấm lại.' unless frame && model.active_path.nil?

        back = frame.inverse
        found = []
        left = Hash.new(0)
        doors = Hash.new(0)
        nodes = 0
        stop = Time.now.to_f + SCAN_SECONDS
        walk = lambda do |entities, tr, names, level, depth|
          entities.each do |e|
            next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)

            raise ArgumentError, 'Mô hình quá nhiều khối để đọc cả. Ẩn bớt nội thất, cây, xe rồi bấm lại.' if (nodes += 1) > MAX_NODES || Time.now.to_f > stop
            next if e.hidden? || known[e.persistent_id] || e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(PlanCheck::DICT, 'copy_of') || e.get_attribute('AISketchBridge', 'lintel')

            layer = e.layer.name
            own = [layer, e.name.to_s, e.definition.group? ? '' : e.definition.name].reject(&:empty?)
            next if own.any? { |t| PlanSync.never?(t) }

            inside = e.definition.entities
            whole = inside.any? { |k| k.respond_to?(:definition) }
            floor = [layer, e.name.to_s].find { |t| PlanSync.storey?(t) } if whole
            sorts = own.reject { |t| PlanSync.storey?(t) }.map { |t| PlanSync.named(t) }.compact
            if PlanSync.door?(layer) || (!e.definition.group? && own.any? { |t| PlanSync.door?(t) })
              # The units themselves, not the group that holds those of a storey.
              units = e.definition.group? ? inside.count { |k| k.respond_to?(:definition) } : 1
              next doors[level] += [units, 1].max
            end
            # A house named after its roof still has walls in it; a tag says what all of it is.
            next if whole && PlanSync.named(layer) == false && !PlanSync.storey?(layer)

            here = sorts.find { |t| t } || (sorts.empty? ? names : false)
            if whole
              # Changing one of several copies would change them all.
              next left['nằm trong component dùng nhiều chỗ'] += 1 if e.definition.instances.size > 1 && depth < 8

              walk.call(inside, tr * e.transformation, here, floor || level, depth + 1) if depth < 8
            elsif here != false
              solid = solid_of(e, tr)
              found << { 'entity' => e.persistent_id.to_s, 'name' => e.name.to_s, 'type' => here, 'level' => level, 'solid' => solid }
            end
          end
        end
        walk.call(model.entities, back, nil, nil, 0)
        # Where storeys have names, doors outside of them are copies in groups for drawings.
        count = doors.size > 1 ? doors.reject { |level, _| level.nil? }.values.sum : doors.values.sum
        left['là cửa dựng sẵn'] = count if count.positive?
        [found, left]
      end

      # A plan made from the model, as a proposal the user takes or declines. asked: the user pressed the button.
      def read_model(asked)
        same_model?
        doc = @doc || stored(@model, KEY)
        doc = nil if doc && doc['parts'].to_a.empty?
        links = links_of(@model)
        found, left = solids_in(@model, links)
        got = PlanSync.recognise(found, doc)
        left = left.merge(got['left_out']) { |_, a, b| a + b }
        if got['ops'].empty?
          return unless asked

          loose = @model.entities.grep(Sketchup::Face).size
          text = doc ? 'Không còn tường, cột, dầm, sàn nào trong mô hình mà bảng chưa có.' : 'Chưa thấy tường, cột, dầm, sàn nào đọc được trong mô hình.'
          text += " Có #{loose} mặt vẽ rời: gom mỗi bức tường thành một group rồi bấm lại." if loose > 10
          text += " #{left_said(left)}" if left.any?
          return js('told', { 'text' => text, 'bad' => doc.nil? })
        end
        ops, merged, did, out = fitted(doc, got['ops'])
        # As the user finds it in the model, when it has a name there.
        names = found.to_h { |f| [f['entity'], f['name']] }
        from = got['links'].flat_map { |l| l['ids'].map { |id| [id, names[l['entity']].to_s] } }.to_h
        out = out.map { |id| (n = from[id] || from[ops_wall(got['ops'], id)]).to_s.empty? ? id : n }.uniq
        count = ops['add'].group_by { |p| p['type'] }.transform_values(&:size)
        named = { 'wall' => 'tường', 'column' => 'cột', 'beam' => 'dầm', 'slab' => 'sàn', 'door' => 'cửa đi', 'window' => 'cửa sổ' }
        note = "Đọc được #{named.filter_map { |k, v| "#{count[k]} #{v}" if count[k] }.join(', ')}. Bấm Nhận thì bảng theo các khối này, khối trong SketchUp giữ nguyên, không vẽ chồng lên."
        note += " #{left_said(left)}" if left.any?
        note += " Bảng chưa vẽ được #{out.first(8).join(', ')}#{out.size > 8 ? '...' : ''} (thường do lỗ cửa sát đầu tường), các khối này giữ nguyên trong 3D." if out.any?
        here = ops['add'].to_h { |p| [p['id'], true] }
        @proposal = { 'status' => 'waiting', 'title' => 'Đọc từ mô hình 3D', 'note' => note, 'ops' => ops, 'doc' => merged, 'model' => file_of(@model),
                      'links' => got['links'].select { |l| l['ids'].all? { |id| here[id] } } }.merge(did)
        push_proposal
      end

      # The wall a door that was read lies in.
      def ops_wall(ops, id)
        ops['add'].find { |p| p['id'] == id }&.fetch('in', nil)
      end

      def left_said(left)
        "Chưa đọc: #{left.map { |why, n| "#{n} khối #{why}" }.join(', ')}."
      end

      # One door on a column must not cost the user the whole house: what does not fit is left out and named.
      def fitted(doc, ops)
        out = []
        base = doc || { 'version' => 1, 'storeys' => [], 'types' => {}, 'grids' => [], 'parts' => [] }
        begin
          merged, did = PlanEdit.merge(base, ops)
          check(merged)
        rescue ArgumentError => e
          bad = ops['add'].map { |p| p['id'] }.select { |id| e.message.match?(/(?<![\w.-])#{Regexp.escape(id)}(?![\w-])/) }
          # The door, not the wall it is in, when the message names both.
          doors = bad.select { |id| ops['add'].any? { |p| p['id'] == id && p['in'] } }
          bad = doors if doors.any?
          raise if bad.empty?

          out.concat(bad)
          ops = ops.merge('add' => ops['add'].reject { |p| bad.include?(p['id']) || bad.include?(p['in']) })
          raise if ops['add'].empty?
          retry
        end
        [ops, merged, did, out]
      end

      # The solids of the model stand for the parts from now on. Nothing is drawn: they count as built as they are.
      def take_links(doc, links)
        gathered(@model, links_of(@model) + links) { taken_over(doc, links) }
      end

      def taken_over(doc, links)
        here = doc['parts'].to_h { |p| [p['id'], true] }
        links = links.select { |l| l['ids'].all? { |id| here[id] } }
        made = bodies(doc)[0]
        mine = links.flat_map { |l| l['ids'] }.to_h { |id| [id, true] }
        bodies_of = made.select { |b| mine[b[:id]] || mine[b[:id].sub(/\.\d+\z/, '')] }
        by_part = bodies_of.group_by { |b| mine[b[:id]] ? b[:id] : b[:id].sub(/\.\d+\z/, '') }
        links = links.map { |l| l.merge('ids' => l['ids'] | l['ids'].flat_map { |id| by_part[id].to_a.map { |b| b[:id] } }) }
        now = look(@model, links) or raise ArgumentError, 'Đóng group đang mở trong SketchUp rồi bấm lại.'
        # Columns may cut a wall the panel sees as one; the heights the storey gives stay open.
        PlanSync.sizes_back(doc, links, now, mine.keys)
        made = bodies(doc)[0].select { |b| links.any? { |l| l['ids'].include?(b[:id]) } }
        @building = true
        @model.start_operation('Read 3D Into Plan', true)
        begin
          store(@model, KEY, doc)
          store(@model, BUILT_KEY, (stored(@model, BUILT_KEY) || {}).merge(made.to_h { |b| [b[:id], print_of(b)] }))
          @links = links_of(@model) + links
          @links_for = @model
          store(@model, LINK_KEY, { 'list' => @links })
          @model.commit_operation
        rescue StandardError
          @model.abort_operation
          raise
        ensure
          @building = false
        end
        @doc = nil
        @seen = built_text
        js('take', { 'doc' => doc, 'built' => true, 'said' => 'Bảng đã theo mô hình 3D. Sửa bên nào thì bên kia theo.' })
      end
    end
  end
end
