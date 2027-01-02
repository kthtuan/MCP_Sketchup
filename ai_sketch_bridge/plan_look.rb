module AISketchBridge
  # The SketchUp half of PlanLines: goes through what shows in a storey and gives its lines to the 2D panel.
  module Plan2d
    remove_const(:LOOK_PIECE) if const_defined?(:LOOK_PIECE, false)
    LOOK_PIECE = 4000

    class << self
      # { 'cut' => mm, 'cuts' => [[matter, [ring], [open piece]]], 'faces' => [[z, [ring, hole, ...]]], 'lines' => [[z, x1, y1, x2, y2]], 'left' => number }
      # A ring is flat: x, y, edge shown, x, y, ... nil while a group is open: nothing tells its place then.
      def plan_lines(model, storey, over = nil)
        frame = plan_frame(model)
        return nil unless frame && model.active_path.nil?

        back = frame.inverse
        base = storey['base_mm'].to_f
        planes = model.entities.grep(Sketchup::SectionPlane).filter_map do |sp|
          at, normal = AISketchBridge.plane_of(sp)
          at.transform(back).z.to_mm if normal.z.abs > 0.999
        end
        cut = over ? base + over : PlanLines.height(base, storey['top_mm'].to_f, planes)
        out = { 'cut' => cut.round, 'cuts' => [], 'faces' => [], 'lines' => [], 'left' => 0 }
        gather(model.entities, back, [], cut, base - PlanLines::DEEP, out)
        out['faces'].sort_by!(&:first)
        out
      end

      private

      def gather(entities, tr, names, cut, low, out)
        entities.each do |e|
          next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
          next if e.definition.behavior.always_face_camera?
          next if e.hidden? || !shown?(e.layer) || %w[section_faces key_board plan_notes].any? { |k| e.get_attribute(SECTION_DICT, k) }

          world = tr * e.transformation
          bounds = e.definition.bounds
          heights = (0..7).map { |i| bounds.corner(i).transform(world).z.to_mm }.minmax
          next if heights[0] >= cut || heights[1] <= low

          gather(e.definition.entities, world, [e.layer.name, e.name.to_s, *names].reject(&:empty?), cut, low, out)
        end
        draw_faces(entities, tr, names, cut, low, out)
      end

      # Storeys are told apart by their height here, whichever of them the view shows now.
      def shown?(layer)
        layer.visible? || PlanSync.storey?(layer.name)
      end

      def draw_faces(entities, tr, names, cut, low, out)
        faces = entities.grep(Sketchup::Face)
        loose = entities.grep(Sketchup::Edge).select { |e| e.faces.empty? }
        return if faces.empty? && loose.empty?
        return out['left'] += 1 if faces.size > PlanLines::MAX_IN_ONE || out['faces'].size > PlanLines::MAX_FACES

        places = Hash.new { |h, v| h[v] = v.position.transform(tr).to_a.map(&:to_mm) }
        segs = []
        faces.each do |f|
          next if f.hidden? || !shown?(f.layer)

          rings = f.loops.sort_by { |l| l.outer? ? 0 : 1 }.map { |l| ring_of(l, places) }
          zs = rings[0].map { |p| p[2] }.minmax
          next if zs[0] >= cut || zs[1] <= low

          segs.concat(PlanLines.through(rings, cut)) if zs[1] > cut
          next if flat_area(rings[0]) < 25

          rings = zs[1] > cut ? [PlanLines.below(rings[0], cut)].compact : rings
          next if rings.empty?

          out['faces'] << [[zs[1], cut].min.round, rings.map { |r| r.flat_map { |x, y, _, line| [x.round, y.round, line ? 1 : 0] } }]
        end
        loose.each do |e|
          next if e.hidden? || !shown?(e.layer)

          a, b = [e.start, e.end].map { |v| places[v] }
          z = [a[2], b[2]].max
          out['lines'] << [z.round + 1, *a.first(2).map(&:round), *b.first(2).map(&:round)] if z < cut && z > low
        end
        return if segs.empty?

        closed, open = PlanLines.rings(segs)
        out['cuts'] << [PlanLines.matter(names), closed, open]
      end

      def ring_of(loop, places)
        points = loop.vertices
        edges = loop.edges
        from = edges.index { |e| (e.start == points[0] && e.end == points[1]) || (e.end == points[0] && e.start == points[1]) } || 0
        points.each_with_index.map do |v, i|
          e = edges[(from + i) % edges.size]
          places[v].dup << !(e.soft? || e.smooth? || e.hidden?)
        end
      end

      def flat_area(ring)
        ring.each_with_index.sum { |a, i| b = ring[(i + 1) % ring.size]; a[0] * b[1] - b[0] * a[1] }.abs / 2
      end

      # asked: { 'storey', 'base_mm', 'top_mm', 'over' => cut over the floor or nil }
      def send_lines(asked)
        # The page waits for an answer before it asks for this storey again.
        return js('lookDone', { 'storey' => asked['storey'], 'busy' => true }) unless same_file?

        began = Time.now.to_f
        found = plan_lines(@model, asked, asked['over'])
        return js('lookDone', { 'storey' => asked['storey'], 'busy' => true }) unless found

        built = stored(@model, BUILT_KEY) || {}
        shown = ((stored(@model, KEY) || {})['parts'] || []).select { |p| p['storey'] == asked['storey'] && built.key?(p['id']) }
        js('lookStart', { 'storey' => asked['storey'], 'shown' => shown.map { |p| p.slice('id', 'type', 'storey', 'x_from', 'y_from', 'x_to', 'y_to') }, 'cut' => found['cut'], 'cuts' => found['cuts'], 'left' => found['left'] })
        %w[faces lines].each { |k| found[k].each_slice(LOOK_PIECE) { |part| js('lookMore', { 'storey' => asked['storey'], k => part }) } }
        js('lookDone', { 'storey' => asked['storey'], 'ms' => ((Time.now.to_f - began) * 1000).round })
      end
    end
  end
end
