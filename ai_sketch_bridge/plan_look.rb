module AISketchBridge
  # The SketchUp half of PlanLines: goes through what shows in a storey and gives its lines to the 2D panel.
  module Plan2d
    %i[LOOK_PIECE LOOK_SLICE_MS].each { |c| remove_const(c) if const_defined?(c, false) }
    LOOK_PIECE = 1500
    LOOK_SLICE_MS = 25.0

    class << self
      # { 'cut' => mm, 'cuts' => [[matter, [ring], [open piece]]], 'faces' => [[z, [ring, hole, ...]]], 'lines' => [[z, x1, y1, x2, y2, dashed]], 'left' => number }
      # A ring is flat: x, y, edge shown, x, y, ... nil while a group is open: nothing tells its place then.
      def plan_lines(model, storey, over = nil)
        job = look_job(model, storey, over) or return nil
        look_step(job) until job[:todo].empty?
        look_result(job)
      end

      private

      # What is still to be gone through, so that it can be done a little at a time.
      def look_job(model, storey, over)
        frame = plan_frame(model)
        return nil unless frame && model.active_path.nil?

        back = frame.inverse
        base = storey['base_mm'].to_f
        planes = model.entities.grep(Sketchup::SectionPlane).filter_map do |sp|
          at, normal = AISketchBridge.plane_of(sp)
          at.transform(back).z.to_mm if normal.z.abs > 0.999
        end
        cut = over ? base + over : PlanLines.height(base, storey['top_mm'].to_f, planes, storey['next_mm'])
        { todo: [[model.entities, back, []]], cut: cut, low: base - PlanLines::DEEP, out: { 'cut' => cut.round, 'cuts' => [], 'faces' => [], 'lines' => [], 'left' => 0 } }
      end

      # Symbols drawn on a floor are faces at its height: of two at one height the larger lies under the smaller.
      def look_result(job)
        job[:out]['faces'].sort_by! { |z, rings| [z, -flat_area(rings[0].each_slice(3).to_a)] }
        job[:out]
      end

      # One group or component: its own lines now, those in it later.
      def look_step(job)
        entities, tr, names = job[:todo].pop
        cut, low = job.values_at(:cut, :low)
        entities.each do |e|
          next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
          next if e.definition.behavior.always_face_camera?
          next if e.hidden? || !shown?(e.layer) || %w[section_faces key_board plan_notes].any? { |k| e.get_attribute(SECTION_DICT, k) }

          world = tr * e.transformation
          bounds = e.definition.bounds
          heights = (0..7).map { |i| bounds.corner(i).transform(world).z.to_mm }.minmax
          next if heights[0] >= cut || heights[1] <= low

          job[:todo] << [e.definition.entities, world, [e.layer.name, e.name.to_s, *names].reject(&:empty?)]
        end
        draw_faces(entities, tr, names, cut, low, job[:out])
      end

      # Storeys are told apart by their height here, whichever of them the view shows now.
      def shown?(layer)
        layer.visible? || PlanSync.storey?(layer.name)
      end

      def dashed?(layer)
        style = layer.respond_to?(:line_style) && layer.line_style
        style ? !style.name.match?(/solid/i) : false
      end

      def draw_faces(entities, tr, names, cut, low, out)
        faces = entities.grep(Sketchup::Face)
        # A dashed edge is drawn once, as a line: two faces that share it would fill each other's gaps.
        dashed = Hash.new { |h, layer| h[layer] = dashed?(layer) }
        loose = entities.grep(Sketchup::Edge).select { |e| e.faces.empty? || dashed[e.layer] }
        return if faces.empty? && loose.empty?
        return out['left'] += 1 if faces.size > PlanLines::MAX_IN_ONE || out['faces'].size > PlanLines::MAX_FACES

        places = Hash.new { |h, v| h[v] = v.position.transform(tr).to_a.map(&:to_mm) }
        segs = []
        faces.each do |f|
          next if f.hidden? || !shown?(f.layer)

          rings = f.loops.sort_by { |l| l.outer? ? 0 : 1 }.map { |l| ring_of(l, places, dashed) }
          zs = rings[0].map { |p| p[2] }.minmax
          next if zs[0] >= cut || zs[1] <= low

          segs.concat(PlanLines.through(rings, cut)) if zs[1] > cut
          next if flat_area(rings[0]) < 25

          rings = zs[1] > cut ? [PlanLines.below(rings[0], cut)].compact : rings
          next if rings.empty?

          out['faces'] << [[zs[1], cut].min.round, rings.map { |r| r.flat_map { |x, y, _, line| [x.round, y.round, line ? 1 : 0] } }]
        end
        loose.each do |e|
          next if e.hidden? || e.soft? || e.smooth? || !shown?(e.layer)

          a, b = [e.start, e.end].map { |v| places[v] }
          z = [a[2], b[2]].max
          out['lines'] << [z.round + 1, *a.first(2).map(&:round), *b.first(2).map(&:round), dashed[e.layer] ? 1 : 0] if z < cut && z > low
        end
        return if segs.empty?

        closed, open = PlanLines.rings(segs)
        out['cuts'] << [PlanLines.matter(names), closed, open]
      end

      def ring_of(loop, places, dashed)
        points = loop.vertices
        edges = loop.edges
        from = edges.index { |e| (e.start == points[0] && e.end == points[1]) || (e.end == points[0] && e.start == points[1]) } || 0
        points.each_with_index.map do |v, i|
          e = edges[(from + i) % edges.size]
          places[v].dup << !(e.soft? || e.smooth? || e.hidden? || dashed[e.layer])
        end
      end

      def flat_area(ring)
        ring.each_with_index.sum { |a, i| b = ring[(i + 1) % ring.size]; a[0] * b[1] - b[0] * a[1] }.abs / 2
      end

      # asked: { 'storey', 'base_mm', 'top_mm', 'next_mm' => floor of the storey above, 'over' => cut over the floor or nil }
      # A large model takes a second to go through. It is done in slices, so that SketchUp answers in between.
      def send_lines(asked)
        storey = asked['storey']
        @look_turn = @look_turn.to_i + 1
        job = same_file? ? look_job(@model, asked, asked['over']) : nil
        # The page waits for an answer before it asks for this storey again.
        return js('lookDone', { 'storey' => storey, 'busy' => true }) unless job

        slice(job.merge(asked: asked, turn: @look_turn, ms: 0.0, longest: 0.0))
      end

      def slice(job)
        storey = job[:asked]['storey']
        return unless visible?
        # Something changed meanwhile, or another storey was asked for: what was read so far may be wrong.
        return js('lookDone', { 'storey' => storey, 'busy' => true, 'again' => true }) unless job[:turn] == @look_turn && same_file?

        began = Time.now.to_f
        spent = -> { (Time.now.to_f - began) * 1000 }
        job[:send] ? js(*job[:send].shift) : look_step(job) while (job[:send] || job[:todo]).any? && spent.call < LOOK_SLICE_MS
        job[:send] ||= pieces_of(job) if job[:todo].empty?
        job[:ms] += spent.call
        job[:longest] = [job[:longest], spent.call].max
        @look_took = job.slice(:ms, :longest)
        if job[:send]&.empty?
          js('lookDone', { 'storey' => storey, 'ms' => job[:ms].round })
        else
          UI.start_timer(0.01, false) { visible? && guard { slice(job) } }
        end
      rescue StandardError
        js('lookDone', { 'storey' => storey, 'busy' => true }) if visible?
        raise
      end

      def pieces_of(job)
        found = look_result(job)
        storey = job[:asked]['storey']
        built = stored(@model, BUILT_KEY) || {}
        shown = ((stored(@model, KEY) || {})['parts'] || []).select { |p| p['storey'] == storey && built.key?(p['id']) }
        head = { 'storey' => storey, 'shown' => shown.map { |p| p.slice('id', 'type', 'storey', 'x_from', 'y_from', 'x_to', 'y_to') }, 'cut' => found['cut'], 'cuts' => found['cuts'], 'left' => found['left'] }
        [['lookStart', head]] + %w[faces lines].flat_map { |k| found[k].each_slice(LOOK_PIECE).map { |part| ['lookMore', { 'storey' => storey, k => part }] } }
      end
    end
  end
end
