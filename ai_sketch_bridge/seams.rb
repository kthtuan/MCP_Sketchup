module AISketchBridge
  # The lines between a column, a beam, a slab and a wall that lie in one plane: on the building they are one surface,
  # so they do not belong in a picture. Finds the stretches of edges where the surface goes on in the next part.
  # Plain Ruby on points in mm: tests/test_seams.rb.
  module SeamPlan
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[STEP FLAT SHORT CELL SUNK].each { |c| remove_const(c) if const_defined?(c, false) }
    STEP = 0.5   # mm past the edge where the next surface is looked for
    FLAT = 0.3   # mm two surfaces may differ and still be one
    SUNK = 1.5   # mm a wall may run into the column it stands against
    CELL = 4000  # mm, faces are looked up by the cells of space they lie in
    SHORT = 2.0  # mm, a stretch or a rest shorter than this is not told apart

    class << self
      # parts: [{ faces: [{ normal: [x, y, z], rings: [outer, *holes] of points, look: anything, skin: true for a finish }], edges: [{ id:, a:, b:, faces: [index into faces] }] }]
      # Returns { id => [[from, to], ...] }, in mm from a, of the edges with a seam. An id that comes several times (a copied
      # storey) has a seam only where all of its copies have one.
      def find(parts)
        planes = Hash.new { |h, k| h[k] = [] }
        parts.each_with_index do |p, i|
          p[:faces].each do |f|
            room = f[:rings][0].transpose.map(&:minmax)
            row = [i, f, room]
            key = plane_key(f[:normal], f[:rings][0][0])
            cells(room) { |c| planes[key + c] << row }
          end
        end
        out = {}
        parts.each_with_index do |p, i|
          p[:edges].each do |e|
            runs = e[:faces].flat_map { |k| beyond(e, p[:faces][k], i, planes) }
            runs = join(runs, dist(e[:a], e[:b]))
            out[e[:id]] = out.key?(e[:id]) ? common(out[e[:id]], runs) : runs
          end
        end
        out.reject { |_, runs| runs.empty? }
      end

      private

      # Stretches of an edge past which another part continues this face.
      def beyond(edge, face, own, planes)
        n = face[:normal]
        length = dist(edge[:a], edge[:b])
        return [] if length < SHORT

        d = edge[:a].zip(edge[:b]).map { |a, b| (b - a) / length }
        w = cross(n, d)
        flat = ->(p) { v = p.zip(edge[:a]).map { |x, y| x - y }; [dot(v, d), dot(v, w)] }
        w = w.map(&:-@) if face[:rings].map { |r| r.map(&flat) }.then { |rings| spans(rings, STEP).any? { |a, b| a <= length / 2 && b >= length / 2 } }
        near = edge.values_at(:a, :b).then { |a, b| a.zip(b).map(&:minmax) }
        key = plane_key(n, edge[:a])
        around = []
        cells(near) { |c| [-1, 0, 1].each { |s| around.concat(planes.fetch(key[0..2] + [key[3] + s] + c, [])) } }
        # A part that stands against this plane beside the edge covers it: the line is an inner corner, not a seam. A finish
        # is no such part, thin paint would let the line shine through; and the back of a finish lies on the wall anyway.
        back = plane_key(n.map(&:-@), edge[:a])
        shut = []
        cells(near) { |c| (-2..2).each { |s| shut.concat(planes.fetch(back[0..2] + [back[3] + s] + c, [])) } }
        shut = shut.uniq(&:object_id).select { |_, f, _| !f[:skin] && on_plane?(f, edge[:a], n, SUNK) }
        shut = [STEP, -STEP].map do |h|
          at = ->(f) { spans(f[:rings].map { |r| r.map(&flat) }, h) }
          shut.flat_map do |i, f, _|
            next at.(f) if on_plane?(f, edge[:a], n)

            # The end of a wall sunk into its neighbour does not cover the jamb of its own window, 1 mm before it.
            jambs = around.uniq(&:object_id).select { |k, o, _| k == i && dot(o[:normal], n) > 0.99999 && on_plane?(o, edge[:a], n) }
            less(at.(f), jambs.flat_map { |_, o, _| at.(o) })
          end
        end
        shut = face[:skin] ? less(shut[0], shut[1]) + less(shut[1], shut[0]) : shut.flatten(1)
        found = around.uniq(&:object_id).flat_map do |i, other, room|
          next [] if i == own || other[:look] != face[:look] || dot(other[:normal], n) < 0.99999
          next [] if near.zip(room).any? { |(lo, hi), (from, to)| lo > to + 1 || hi < from - 1 }
          next [] unless on_plane?(other, edge[:a], n)

          spans(other[:rings].map { |r| r.map(&flat) }, STEP)
        end
        less(found, shut)
      end

      def less(runs, cuts)
        cuts.reduce(runs) { |left, (from, to)| left.flat_map { |a, b| [[a, [b, from].min], [[a, to].max, b]].select { |x, y| y - x > 0 } } }
      end

      def on_plane?(face, point, normal, off = FLAT)
        dot(face[:rings][0][0].zip(point).map { |x, y| x - y }, normal).abs <= off
      end

      # Where a line beside the edge runs through a face: [[from, to], ...].
      def spans(rings, height)
        cuts = rings.flat_map do |ring|
          ring.each_index.filter_map do |i|
            a, b = ring[i - 1], ring[i]
            a[0] + (b[0] - a[0]) * (height - a[1]) / (b[1] - a[1]) if (a[1] > height) != (b[1] > height)
          end
        end
        cuts.sort.each_slice(2).select { |s| s.size == 2 }
      end

      def join(runs, length)
        runs = runs.map { |a, b| [a.clamp(0.0, length), b.clamp(0.0, length)] }.select { |a, b| b - a > SHORT }.sort
        runs = runs.each_with_object([]) { |(a, b), out| out.any? && a <= out.last[1] + SHORT ? out.last[1] = [out.last[1], b].max : out << [a, b] }
        runs.map { |a, b| [a < SHORT ? 0.0 : a, b > length - SHORT ? length : b] }
      end

      def common(one, two)
        one.product(two).map { |a, b| [[a[0], b[0]].max, [a[1], b[1]].min] }.select { |a, b| b - a > SHORT }.sort
      end

      def plane_key(normal, point)
        n = normal.map { |v| v.round(3) + 0.0 }
        n + [dot(normal, point).round]
      end

      def cells(room)
        xs, ys, zs = room.map { |lo, hi| (((lo - 1) / CELL).floor..((hi + 1) / CELL).floor).to_a }
        xs.each { |x| ys.each { |y| zs.each { |z| yield [x, y, z] } } }
      end

      def dist(a, b)
        Math.sqrt(a.zip(b).sum { |x, y| (x - y)**2 })
      end

      def dot(a, b)
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
      end

      def cross(a, b)
        [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
      end
    end
  end

  remove_const(:SEAM_TAG) if const_defined?(:SEAM_TAG, false)
  SEAM_TAG = 'A-SEAM'.freeze

  # MCP command and menu item. The lines stay in the solids, on a tag of their own: turn it on and they are back.
  def self.hide_seams(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    ensure_root_editing_context(model)
    show = request['show'] == true
    raise 'User declined in SketchUp.' unless confirm_edit(show ? "Show the lines between walls, columns, beams and slabs again?\n\nTag: #{SEAM_TAG}" : "Hide the lines between walls, columns, beams and slabs that lie in one plane?\n\nThe parts stay as they are. The lines go on the tag #{SEAM_TAG}.")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    show ? show_seams(model) : draw_seams(model)
  end

  def self.show_seams(model)
    layer = model.layers[SEAM_TAG]
    raise ArgumentError, "There are no hidden lines: the model has no tag #{SEAM_TAG}." unless layer

    model.start_operation('Show Seam Lines', true)
    layer.visible = true
    model.commit_operation
    { 'shown' => true, 'tag' => SEAM_TAG, 'note' => 'Only the view changed. A scene keeps its own setting until it is updated.' }
  end

  def self.draw_seams(model)
    held = document_parts(model).reject { |p| p[:nested] }.select { |p| p[:chain].any? { |g| [tag_key(g.layer), g.name].compact.any? { |n| n =~ /\A(A-WALL|A-FINISH|S-(BEAM|COLUMN|SLAB|LINTEL))/ } } && p[:chain].all? { |g| g.is_a?(Sketchup::Group) } }
    raise ArgumentError, 'There are no walls, columns, beams, slabs or finishes built with create_walls, the 2D plan or create_finishes here.' if held.empty?

    parts = held.map { |p| seam_part(p) }
    found = SeamPlan.find(parts)
    own = held.map { |p| p[:entity] }.uniq.select { |e| run_made_all?([e]) }
    split = 0
    now = 0
    model.start_operation('Hide Seam Lines', true)
    begin
      layer = model.layers[SEAM_TAG] || model.layers.add(SEAM_TAG)
      held.flat_map { |p| p[:entity].definition.entities.grep(Sketchup::Edge) }.uniq.each do |edge|
        runs = found[edge.entityID] || []
        pieces = [edge]
        a = edge.start.position
        way = edge.end.position - a
        length = way.length.to_mm
        cuts = runs.flatten.select { |v| v > SeamPlan::SHORT && v < length - SeamPlan::SHORT }.uniq
        cuts.each do |v|
          point = a.offset(way, v.mm)
          whole = pieces.find { |e| e.start.position.distance(point) + e.end.position.distance(point) < e.length + 0.001 } or next
          fresh = whole.split(point) or next
          pieces << fresh
          split += 1
        end
        pieces.each do |e|
          middle = (Geom.linear_combination(0.5, e.start.position, 0.5, e.end.position) - a).length.to_mm
          if runs.any? { |from, to| middle.between?(from, to) }
            e.layer = layer
            now += 1
          elsif e.layer == layer
            e.layer = model.layers[0]
          end
        end
      end
      layer.visible = false
      # Scenes that are there already hide it as well.
      layer.page_behavior = LAYER_HIDDEN_BY_DEFAULT | LAYER_IS_HIDDEN_ON_NEW_PAGES
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    @run_parts.record(own) unless own.empty?
    { 'hidden_lines' => now, 'lines_cut_in_two' => split, 'parts_read' => held.size, 'tag' => SEAM_TAG,
      'note' => "Lines between parts of one plane and one colour are hidden, all others stay. Turn on the tag #{SEAM_TAG}, or call hide_seams with show true, to see them. Call hide_seams again after walls, structure or finishes were changed. A copied storey shares its shape with the one it was copied from, so a line stays where one of the copies needs it." }
  end

  # A solid as SeamPlan reads it, in world mm. look: the colour a face shows, its own or that of the groups around it.
  def self.seam_part(part)
    tr = part[:tr]
    at = ->(v) { p = v.position.transform(tr); [p.x.to_mm, p.y.to_mm, p.z.to_mm] }
    around = part[:chain].reverse.reject { |g| g.get_attribute('AISketchBridge', 'build_color') }.map(&:material).compact.first
    skin = part[:chain].any? { |g| [tag_key(g.layer), g.name].compact.any? { |n| n.start_with?('A-FINISH') } }
    ents = part[:entity].definition.entities
    faces = ents.grep(Sketchup::Face)
    where = faces.each_with_index.to_h { |f, i| [f.entityID, i] }
    { faces: faces.map { |f| { normal: f.normal.transform(tr).normalize.to_a, rings: [f.outer_loop, *f.loops.reject(&:outer?)].map { |l| l.vertices.map(&at) }, look: (f.material || around)&.name, skin: skin } },
      edges: ents.grep(Sketchup::Edge).reject(&:soft?).map { |e| { id: e.entityID, a: at.(e.start), b: at.(e.end), faces: e.faces.map { |f| where[f.entityID] } } } }
  end
end
