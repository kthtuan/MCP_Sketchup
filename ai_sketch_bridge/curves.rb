module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[MAX_CURVE_POINTS MAX_FACET_TURN TANGENT_TOLERANCE SWEEP_PLANES].each { |c| remove_const(c) if const_defined?(c, false) }
  # Shared curve and surface quality for every builder. Arcs are written like in DXF:
  # a third number on a point, the bulge, bends the segment that starts there.
  # bulge = tan(included angle / 4) = 2 * rise / chord, positive when the arc turns left.
  MAX_CURVE_POINTS = 512
  MAX_FACET_TURN = 15.0 * Math::PI / 180
  # An arc end is smoothed into its neighbour only when the two meet within this angle (tangent).
  TANGENT_TOLERANCE = 0.5 * Math::PI / 180

  def self.validate_curve_tolerance(value)
    return 0.5 if value.nil?
    unless value.is_a?(Numeric) && value.finite? && value.between?(0.05, 20)
      raise ArgumentError, 'curve_tolerance_mm must be between 0.05 and 20.'
    end

    value.to_f
  end

  # Returns [points, largest turn between two facets in radians, arc flags].
  # arc[i] is true when point i lies inside an arc, or at an arc end where the arc meets the next
  # segment tangentially. An arc end that makes a corner, even a shallow one, stays false so it keeps a hard edge.
  def self.expand_bulges(raw, closed:, tolerance:, label: 'Profile')
    unless raw.is_a?(Array) && raw.all? { |p|
      p.is_a?(Array) && [2, 3].include?(p.size) && p.all? { |n| n.is_a?(Numeric) && n.finite? && n.abs <= 1_000_000 }
    }
      raise ArgumentError, "#{label} points must be [x, y] or [x, y, bulge] in mm."
    end
    raise ArgumentError, "#{label}: bulge must be between -1 and 1." if raw.any? { |p| p[2] && p[2].abs > 1 }
    raise ArgumentError, "#{label}: the last point of an open path has no segment to bend." if !closed && raw[-1] && raw[-1][2].to_f != 0

    points = []
    arc = []
    first_index = []
    arc_ends = []
    # Tangent direction (radians) leaving each input point and arriving at it, per segment.
    leave = {}
    arrive = {}
    turn_max = 0.0
    raw.each_with_index do |(x, y, bulge), i|
      first_index << points.size
      points << [x.to_f, y.to_f]
      arc << false
      nxt = raw[(i + 1) % raw.size]
      if closed || i < raw.size - 1
        chord_dir = Math.atan2(nxt[1] - y, nxt[0] - x)
        half = bulge.nil? ? 0.0 : 2 * Math.atan(bulge)
        leave[i] = chord_dir - half
        arrive[(i + 1) % raw.size] = chord_dir + half
      end
      next if bulge.nil? || bulge.abs < 1e-9

      arc_ends << i << (i + 1) % raw.size

      nx, ny = raw[(i + 1) % raw.size]
      chord = Math.hypot(nx - x, ny - y)
      raise ArgumentError, "#{label}: an arc needs two different end points." if chord < 0.1

      sweep = 4 * Math.atan(bulge)
      radius = chord / (2 * Math.sin(sweep.abs / 2))
      step = [2 * Math.acos([1 - tolerance / radius, -1.0].max), MAX_FACET_TURN].min
      count = [(sweep.abs / step).ceil, 2].max
      # An even count puts a point exactly on the crown.
      count += 1 if count.odd?
      turn_max = [turn_max, sweep.abs / count].max
      k = (1 - bulge * bulge) / (4 * bulge)
      cx = (x + nx) / 2.0 - (ny - y) * k
      cy = (y + ny) / 2.0 + (nx - x) * k
      start = Math.atan2(y - cy, x - cx)
      (1...count).each do |j|
        a = start + sweep * j / count
        points << [cx + radius * Math.cos(a), cy + radius * Math.sin(a)]
        arc << true
      end
      raise ArgumentError, "#{label} has too many curve points. Raise curve_tolerance_mm." if points.size > MAX_CURVE_POINTS
    end
    arc_ends.uniq.each do |r|
      a = arrive[r]
      b = leave[r]
      # The open ends of a path have only one segment: nothing to break there.
      tangent = a.nil? || b.nil? || (Math.atan2(Math.sin(b - a), Math.cos(b - a))).abs < TANGENT_TOLERANCE
      arc[first_index[r]] = true if tangent
    end
    [points, turn_max, arc]
  end

  def self.point_in_outline?(point, outline)
    x, y = point
    inside = false
    outline.each_with_index do |(ax, ay), i|
      bx, by = outline[i - 1]
      inside = !inside if (ay > y) != (by > y) && x < (bx - ax) * (y - ay) / (by - ay) + ax
    end
    inside
  end

  def self.validate_holes(outline, holes)
    rings = [outline, *holes]
    holes.each_with_index do |hole, i|
      raise ArgumentError, "Hole #{i + 1} is not fully inside the profile. An opening that reaches the edge (a door) must be part of points_mm." unless hole.all? { |p| point_in_outline?(p, outline) }
    end
    rings.combination(2) do |a, b|
      crossing = a.each_with_index.any? do |p, i|
        b.each_with_index.any? { |q, j| segments_cross?(a[i - 1], p, b[j - 1], q) }
      end
      raise ArgumentError, 'Holes must not touch each other or the profile edge.' if crossing
    end
    holes.combination(2) do |a, b|
      raise ArgumentError, 'One hole lies inside another.' if point_in_outline?(a[0], b) || point_in_outline?(b[0], a)
    end
  end

  def self.coplanar_edge?(edge)
    faces = edge.faces
    return false unless faces.size == 2 && faces[0].normal.angle_between(faces[1].normal) < 0.002
    return false unless faces[0].material == faces[1].material

    plane = faces[0].plane
    faces[1].vertices.all? { |v| v.position.distance_to_plane(plane) < 0.02.mm }
  end

  # Removes edges that only divide a flat surface, then hides the facets of curves.
  # Real corners stay hard: with a block, only edges it accepts (edges made by an arc) are smoothed,
  # so a shallow drawn corner is never softened just because its angle is small.
  def self.finish_surface(entities, smooth_rad, &curve_edge)
    entities.grep(Sketchup::Edge).select { |e| coplanar_edge?(e) }.each { |e| e.erase! if e.valid? && coplanar_edge?(e) }
    return unless smooth_rad && smooth_rad > 0

    entities.grep(Sketchup::Edge).each do |edge|
      next unless edge.faces.size == 2 && edge.faces[0].normal.angle_between(edge.faces[1].normal) <= smooth_rad + 0.002
      next if curve_edge && !curve_edge.call(edge)

      edge.soft = true
      edge.smooth = true
    end
  end

  # Smooths exactly the edges a planner names, whatever their angle, so a curved strip reads as one surface
  # while sharp edges next to it stay sharp. Pairs whose edge was merged away are skipped.
  def self.smooth_listed_edges(entities, pairs)
    key = ->(p) { p.to_a.map { |v| (v.to_mm * 100).round } }
    edges = {}
    entities.grep(Sketchup::Edge).each { |e| edges[[key.call(e.start.position), key.call(e.end.position)].sort] = e }
    pairs.count do |a, b|
      edge = edges[[key.call(a), key.call(b)].sort]
      next false unless edge&.valid? && edge.faces.size == 2

      edge.soft = true
      edge.smooth = true
    end
  end

  def self.signed_volume(entities)
    entities.grep(Sketchup::Face).sum do |face|
      mesh = face.mesh(0)
      (1..mesh.count_polygons).sum do |i|
        a, b, c = mesh.polygon_points_at(i).map(&:to_a)
        (a[0] * (b[1] * c[2] - b[2] * c[1]) - a[1] * (b[0] * c[2] - b[2] * c[0]) + a[2] * (b[0] * c[1] - b[1] * c[0])) / 6.0
      end
    end
  end

  def self.orient_outwards(group)
    return unless group.manifold? && signed_volume(group.entities) < 0

    group.entities.grep(Sketchup::Face).each(&:reverse!)
  end

  # Numbers that let the caller judge a part without looking at a picture.
  def self.quality_report(group)
    edges = group.entities.grep(Sketchup::Edge)
    {
      'is_solid' => group.manifold?,
      'faces' => group.entities.grep(Sketchup::Face).size,
      'visible_edges' => edges.count { |e| !e.soft? },
      'smoothed_edges' => edges.count(&:soft?),
      'open_edges' => edges.count { |e| e.faces.size != 2 },
      'flat_split_edges' => edges.count { |e| coplanar_edge?(e) }
    }
  end

  # Plane axes and normal (first axis x second axis). The sweep profile is [right of travel, along normal].
  SWEEP_PLANES = {
    'XY' => [[1, 0, 0], [0, 1, 0], [0, 0, 1]],
    'XZ' => [[1, 0, 0], [0, 0, 1], [0, -1, 0]],
    'YZ' => [[0, 1, 0], [0, 0, 1], [1, 0, 0]]
  }.freeze

  # Mitred corner positions of a flat path for one sideways offset (right of travel).
  def self.offset_path(path, closed, offset)
    n = path.size
    unit = lambda do |a, b|
      l = Math.hypot(b[0] - a[0], b[1] - a[1])
      [(b[0] - a[0]) / l, (b[1] - a[1]) / l]
    end
    path.each_with_index.map do |p, i|
      before = i.positive? || closed ? unit.call(path[i - 1], p) : nil
      after = i < n - 1 || closed ? unit.call(p, path[(i + 1) % n]) : nil
      d0 = before || after
      d1 = after || before
      n0 = [d0[1], -d0[0]]
      n1 = [d1[1], -d1[0]]
      cos = n0[0] * n1[0] + n0[1] * n1[1]
      raise ArgumentError, 'The path turns back on itself.' if cos < -0.95

      k = offset / (1 + cos)
      [p[0] + (n0[0] + n1[0]) * k, p[1] + (n0[1] + n1[1]) * k]
    end
  end

  # Sweeps a closed profile along a flat path with exact mitres. Every side is planar.
  def self.build_flat_sweep(entities, spec)
    path = spec[:path]
    closed = spec[:closed]
    count = path.size
    e1, e2, nrm = SWEEP_PLANES.fetch(spec[:plane])
    rails = spec[:profile].map do |u, v|
      line = offset_path(path, closed, u)
      (closed ? count : count - 1).times do |i|
        a, b = path[i], path[(i + 1) % count]
        c, d = line[i], line[(i + 1) % count]
        if (b[0] - a[0]) * (d[0] - c[0]) + (b[1] - a[1]) * (d[1] - c[1]) <= 1e-6
          raise ArgumentError, 'The profile is too wide for a tight corner or curve of the path.'
        end
      end
      line.map do |x, y|
        Geom::Point3d.new(*(0..2).map { |k| (spec[:origin][k] + e1[k] * x + e2[k] * y + nrm[k] * v).mm })
      end
    end
    station = {}
    rails.each_with_index { |rail, k| rail.each_with_index { |pt, i| station[pt.to_a.map { |c| c.round(4) }] = [k, i] } }
    mesh = Geom::PolygonMesh.new
    m = rails.size
    (closed ? count : count - 1).times do |i|
      j = (i + 1) % count
      m.times { |k| mesh.add_polygon(rails[k][i], rails[(k + 1) % m][i], rails[(k + 1) % m][j], rails[k][j]) }
    end
    entities.fill_from_mesh(mesh, true, 0)
    unless closed
      [0, count - 1].each { |i| raise 'Could not close the sweep end.' unless entities.add_face(rails.map { |r| r[i] }) }
    end

    # An edge along rail k follows profile point k; an edge across station i sits at path point i.
    profile_arc = spec[:profile_arc] || []
    path_arc = spec[:path_arc] || []
    lambda do |edge|
      a, b = edge.vertices.map { |v| station[v.position.to_a.map { |c| c.round(4) }] }
      next false unless a && b

      (a[0] == b[0] && profile_arc[a[0]]) || (a[1] == b[1] && path_arc[a[1]])
    end
  end
end
