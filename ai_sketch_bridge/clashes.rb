module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[MM3_PER_INCH3 CLASH_PLANES].each { |c| remove_const(c) if const_defined?(c, false) }
  # Finds solids that run into each other, such as a stair tread that passes through a wall.
  # Read-only: overlaps are measured on temporary copies inside an operation that is always aborted.
  MM3_PER_INCH3 = 16_387.064

  # Leaf parts: groups and components that hold faces of their own and no nested parts.
  def self.clash_parts(model, budget)
    parts = []
    skipped = []
    # chain: the placed instances from the model root down to the part, so a part is known by where it sits,
    # not by its definition (other copies of the same component are other parts).
    walk = lambda do |entities, tr, path, depth, chain|
      entities.each do |e|
        next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
        # Cut faces of a section and the KEY board are drawing, not building.
        next if e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'key_board') || e.get_attribute(SECTION_DICT, 'plan_notes')
        raise ArgumentError, 'Model is too large to check at once. Pass target_ids.' if parts.size + skipped.size >= budget

        name = e.name.empty? ? e.definition.name : e.name
        world = tr * e.transformation
        here = path + [name]
        line = chain + [e]
        ents = e.definition.entities
        nested = ents.any? { |c| c.is_a?(Sketchup::Group) || c.is_a?(Sketchup::ComponentInstance) }
        has_faces = ents.any? { |c| c.is_a?(Sketchup::Face) }
        walk.call(ents, world, here, depth + 1, line) if nested && depth < 12
        next unless has_faces

        box = Geom::BoundingBox.new
        b = e.definition.bounds
        8.times { |i| box.add(b.corner(i).transform(world)) }
        part = { entity: e, tr: world, path: here.join(' / '), box: box, solid: !nested && e.manifold?, chain: line, object: line.find { |c| c.get_attribute('AISketchBridge', 'object_file') } }
        part[:solid] ? parts << part : skipped << part
      end
    end
    walk.call(model.entities, IDENTITY, [], 0, [])
    [parts, skipped]
  end

  def self.clash_label(part)
    e = part[:entity]
    { 'id' => e.persistent_id.to_s, 'path' => part[:path], 'tag' => e.layer.name }
  end

  def self.overlap_box(a, b)
    lo = (0..2).map { |k| [a.min[k], b.min[k]].max }
    hi = (0..2).map { |k| [a.max[k], b.max[k]].min }
    (0..2).all? { |k| hi[k] > lo[k] } ? [lo, hi] : nil
  end

  CLASH_PLANES = 80

  # Corners of a part in model axes and the different directions its faces look to, both as plain numbers.
  def self.clash_shape(part)
    part[:shape] ||= begin
      faces = part[:entity].definition.entities.grep(Sketchup::Face)
      points = faces.flat_map(&:vertices).uniq.map { |v| v.position.transform(part[:tr]).to_a }
      rows = [X_AXIS, Y_AXIS, Z_AXIS].map { |v| v.transform(part[:tr].inverse) }
      # The largest faces are the likeliest to part two solids.
      normals = faces.sort_by { |f| -f.area }.first(CLASH_PLANES).map do |f|
        n = rows.map { |r| r.dot(f.normal) }
        long = Math.sqrt(n.sum { |v| v * v })
        n.map { |v| (v / long).round(6) }
      end
      { points: points, normals: normals.uniq { |n| n.find { |v| v.abs > 1e-6 }.to_f.negative? ? n.map { |v| -v + 0.0 } : n } }
    end
  end

  # Is there a plane along a face of either part with one part on each side, give or take the tolerance?
  # Then they can only touch, whatever their shapes. When there is none, the solids themselves are compared.
  def self.parted?(a, b, gap)
    (a[:normals] + b[:normals]).any? do |n|
      a0, a1 = a[:points].map { |p| p[0] * n[0] + p[1] * n[1] + p[2] * n[2] }.minmax
      b0, b1 = b[:points].map { |p| p[0] * n[0] + p[1] * n[1] + p[2] * n[2] }.minmax
      [a1, b1].min - [a0, b0].max < gap
    end
  end

  def self.temp_copy(entities, part)
    holder = entities.add_group
    holder.entities.add_instance(part[:entity].definition, IDENTITY).explode
    holder.transformation = part[:tr]
    holder
  end

  def self.check_clashes(model, request)
    tol = request['tolerance_mm'] || 1.0
    raise ArgumentError, 'tolerance_mm must be between 0.1 and 100.' unless tol.is_a?(Numeric) && tol.between?(0.1, 100)
    limit = request['limit'] || 50
    raise ArgumentError, 'limit must be an integer between 1 and 200.' unless limit.is_a?(Integer) && limit.between?(1, 200)
    ids = request['target_ids']
    raise ArgumentError, 'Provide 1–64 target_ids.' unless ids.nil? || (ids.is_a?(Array) && (1..64).cover?(ids.size))

    started = Time.now.to_f
    parts, skipped = clash_parts(model, 6000)
    focus = nil
    if ids
      wanted = ids.map(&:to_s)
      found = collect_instances_with_tr(model.entities).map(&:first).select { |e| wanted.include?(e.persistent_id.to_s) }
      missing = wanted - found.map { |e| e.persistent_id.to_s }
      raise ArgumentError, "Entity ID not found: #{missing.first}" unless missing.empty?

      # Only the copies that sit inside a chosen instance: another copy of the same component elsewhere is not a target.
      focus = parts.select { |p| p[:chain].any? { |c| found.include?(c) } }
    end

    # Bounding-box sweep along X keeps the number of exact tests small.
    gap = tol.mm
    candidates = []
    sorted = parts.sort_by { |p| p[:box].min.x }
    sorted.each_with_index do |a, i|
      (i + 1...sorted.size).each do |j|
        b = sorted[j]
        break if b[:box].min.x >= a[:box].max.x - gap
        next if focus && !(focus.include?(a) || focus.include?(b))
        # A piece from the user's library is one thing: its cushions may sink into its frame.
        next if a[:object] && a[:object] == b[:object]

        box = overlap_box(a[:box], b[:box])
        next unless box && (0..2).all? { |k| box[1][k] - box[0][k] >= gap }

        candidates << [a, b, (0..2).reduce(1.0) { |v, k| v * (box[1][k] - box[0][k]) }]
      end
    end
    # Pairs that a flat plane parts need no solid test. Then the largest overlaps first, in case time runs out.
    candidates = candidates.reject { |a, b, _| parted?(clash_shape(a), clash_shape(b), gap) }.sort_by { |c| -c[2] }.map { |c| c[0, 2] }

    exact = Sketchup.respond_to?(:is_pro?) && Sketchup.is_pro? && Sketchup::Group.method_defined?(:intersect)
    clashes = []
    tested = 0
    uncertain = []
    unfinished = 0
    if exact
      model.start_operation('Check clashes', true)
      begin
        scratch = model.entities.add_group
        candidates.each do |a, b|
          if Time.now.to_f - started > 20
            unfinished += 1
            next
          end
          tested += 1
          result = temp_copy(scratch.entities, a).intersect(temp_copy(scratch.entities, b))
          unless result&.valid? && result.volume.positive?
            # The boolean gives nothing usable when one part sits wholly inside the other
            # or the faces only touch. Containment is tested point by point instead.
            inner, outer = [[b, a], [a, b]].find { |x, y| contained?(x, y) }
            if inner
              volume = inner[:entity].volume * MM3_PER_INCH3
              size = [inner[:box].width, inner[:box].height, inner[:box].depth].map(&:to_mm)
              clashes << { 'a' => clash_label(outer), 'b' => clash_label(inner), 'volume_mm3' => volume.round, 'contained' => true,
                           'overlap_min_mm' => inner[:box].min.to_a.map { |v| v.to_mm.round(1) },
                           'overlap_size_mm' => size.map { |v| v.round(1) } }
            elsif result&.valid? && result.entities.grep(Sketchup::Face).size.positive?
              # Not a closed result: estimate thickness from the open shell; slivers on curve facets drop out.
              area = result.entities.grep(Sketchup::Face).sum(&:area) * 645.16
              rough = signed_volume(result.entities).abs * MM3_PER_INCH3
              uncertain << [a, b] if 2 * rough / area >= tol
            end
            next
          end

          volume = result.volume * MM3_PER_INCH3
          area = result.entities.grep(Sketchup::Face).sum(&:area) * 645.16
          # Mean thickness of the overlap: a thin sloped sliver (curve facets, touching faces) stays below tolerance.
          thickness = area.positive? ? 2 * volume / area : 0
          box = result.bounds
          size = [box.width, box.height, box.depth].map(&:to_mm)
          next if volume <= 0 || size.min < tol || thickness < tol

          clashes << {
            'a' => clash_label(a), 'b' => clash_label(b), 'volume_mm3' => volume.round,
            'overlap_min_mm' => box.min.transform(scratch.transformation).to_a.map { |v| v.to_mm.round(1) },
            'overlap_size_mm' => size.map { |v| v.round(1) },
            'mean_thickness_mm' => thickness.round(1)
          }
        end
      ensure
        model.abort_operation
      end
    end

    rows = clashes.sort_by { |c| -c['volume_mm3'] }
    unverified = exact ? [] : candidates
    {
      'method' => exact ? 'solid_intersection' : 'bounds_only',
      'tolerance_mm' => tol,
      'solids_checked' => parts.size,
      'pairs_tested' => tested,
      'pairs_not_tested_time_limit' => unfinished,
      'clash_count' => rows.size,
      'clashes' => rows.first(limit),
      'uncertain_pairs' => uncertain.first(limit).map { |x, y| { 'a' => clash_label(x), 'b' => clash_label(y) } },
      'bounds_overlaps_unverified' => unverified.first(limit).map { |a, b| { 'a' => clash_label(a), 'b' => clash_label(b) } },
      'not_solid_count' => skipped.size,
      'not_solid_sample' => skipped.first(20).map { |p| clash_label(p) },
      'note' => exact ? 'Overlaps whose mean thickness is below tolerance_mm (touching faces, curve facets) are ignored. Parts that are not solids are not checked. uncertain_pairs: the overlap could not be measured; look at them with inspect_entities or capture_view. A wall that runs up into a stair or roof, or a bar that runs into the part it should end on: fit_to_part cuts it.' : 'Solid intersection needs SketchUp Pro; only bounding boxes were compared.',
      'seconds' => (Time.now.to_f - started).round(2)
    }
  end

  # Ray parity test in the part's own axes. The skewed ray avoids running along edges.
  def self.point_inside?(part, world_point)
    local = world_point.transform(part[:tr].inverse)
    faces = part[:entity].definition.entities.grep(Sketchup::Face)
    # A ray that runs through an edge or a corner cannot be counted: try another direction.
    odd = false
    [[1, 0.3127, 0.1713], [-0.2371, 1, 0.4139], [0.1931, -0.3719, 1]].each do |dir|
      ray = [local, Geom::Vector3d.new(*dir)]
      unsure = false
      hits = faces.count do |f|
        hit = Geom.intersect_line_plane(ray, f.plane)
        next false unless hit && (hit - local).dot(ray[1]).positive?

        where = f.classify_point(hit)
        unsure = true if where == Sketchup::Face::PointOnEdge || where == Sketchup::Face::PointOnVertex
        where == Sketchup::Face::PointInside
      end
      odd = hits.odd?
      break unless unsure
    end
    odd
  end

  def self.contained?(inner, outer)
    return false unless (0..2).all? { |k| inner[:box].min[k] >= outer[:box].min[k] && inner[:box].max[k] <= outer[:box].max[k] }

    points = inner[:entity].definition.entities.grep(Sketchup::Edge).flat_map(&:vertices).uniq.first(64).map { |v| v.position.transform(inner[:tr]) }
    points << inner[:box].center
    points.all? { |pt| point_inside?(outer, pt) }
  end
end
