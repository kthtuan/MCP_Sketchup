module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[OPENING_TAG_RE FRAME_NAME_RE BAR_NAME_RE GLASS_NAME_RE MOLDING_NAME_RE HOST_TAG_RE LEAF_NAME_RE DEFAULT_DEF_RE ASSEMBLY_TOL_MM FRAME_REACH_MM ASSEMBLY_ISSUES BUILT_TAG_RE STOREY_NAME_RE].each { |c| remove_const(c) if const_defined?(c, false) }
  # Construction checks for doors and windows, and the structure of the model, used by check_model.
  # Both work from names and tags, so they are hints for the AI: each row says what to look at.
  OPENING_TAG_RE = /\A(A-DOOR|A-WINDOW|A-GLAZ|A-CURTWALL)/i
  FRAME_NAME_RE = /frame|khung/i
  BAR_NAME_RE = /mullion|transom|muntin|glazing ?bar|\bbar\b|stile|rail|đố|\bdo\b/i
  GLASS_NAME_RE = /glass|glazing|kính|kinh/i
  MOLDING_NAME_RE = /molding|moulding|casing|trim|cornice|phào|phao|nẹp|nep|chỉ tường/i
  HOST_TAG_RE = /\A(A-WALL|A-DOOR|A-WINDOW)/i
  LEAF_NAME_RE = /leaf|cánh|canh/i
  BUILT_TAG_RE = /\A(A-(WALL|FINISH|DOOR|WINDOW|STAIR|RAILING)|S-)/i
  STOREY_NAME_RE = /\A(L\d\d?|B\d|LVL-|ROOF|tầng|hầm|trệt|lửng|mái|sân thượng|storey|level|floor)/i
  DEFAULT_DEF_RE = /\A(Group|Component|Nhóm)\d*(#\d+)*\z/i
  ASSEMBLY_TOL_MM = 1.0
  FRAME_REACH_MM = 500.0 # a frame further off in depth belongs to another opening
  ASSEMBLY_ISSUES = %w[bar_outside_frame_depth glass_outside_frame_depth bar_past_frame opening_part_without_frame
                       molding_inside_wall_or_opening unnamed_top_level gap_below gap_above
                       baluster_top_off_rail baluster_foot_off_floor parts_gap hanging_part fill_not_touching_container
                       railing_without_floor bar_end_open wall_top_open].freeze

  def self.part_names(part)
    part[:chain].map { |e| [e.name, e.definition.name] }.flatten.compact.join(' ')
  end

  def self.part_own_name(part)
    e = part[:entity]
    "#{e.name} #{e.definition.name}"
  end

  # What a part is: the nearest tag that says more than its material. A wall is an m_brick#1 inside an A-WALL.
  def self.part_tag_name(model, part)
    tags = part[:chain].reverse.map(&:layer).compact.reject { |l| l == model.layers[0] }.map(&:name)
    tags.find { |n| !n.start_with?('m_') } || tags.first || ''
  end

  def self.part_material_tag(part)
    part[:chain].reverse.map(&:layer).compact.map(&:name).find { |n| n.start_with?('m_') }
  end

  def self.world_box_mm(part)
    b = part[:entity].definition.bounds
    pts = (0..7).map { |i| b.corner(i).transform(part[:tr]) }
    lo = [pts.map(&:x).min, pts.map(&:y).min, pts.map(&:z).min].map(&:to_mm)
    hi = [pts.map(&:x).max, pts.map(&:y).max, pts.map(&:z).max].map(&:to_mm)
    [lo, hi]
  end

  def self.opening_role(model, part)
    # A framed glass railing has frames and panes too, but stands in no opening.
    return nil if part_tag_name(model, part) =~ /RAILING/i
    return nil unless part_tag_name(model, part) =~ OPENING_TAG_RE || part_names(part) =~ /door|window|cửa|opening/i

    name = part_own_name(part)
    return :glass if name =~ GLASS_NAME_RE
    return :bar if name =~ BAR_NAME_RE
    return :frame if name =~ FRAME_NAME_RE

    mat = part[:entity].material
    mat && mat.alpha < 0.9 ? :glass : nil
  end

  # depth axis of a frame: the thinner of its two horizontal extents (0 = x, 1 = y)
  def self.depth_axis(box)
    lo, hi = box
    (hi[0] - lo[0]) <= (hi[1] - lo[1]) ? 0 : 1
  end

  def self.within?(a_lo, a_hi, b_lo, b_hi, tol = ASSEMBLY_TOL_MM)
    a_lo >= b_lo - tol && a_hi <= b_hi + tol
  end

  # The frame a bar or pane belongs to. Several frames can lie in line with a part (windows behind each other,
  # a window in a side wall), so the frame of its own door or window comes first, then the nearest in depth.
  def self.frame_of(part, frames, box)
    lo, hi = box
    centre = (0..2).map { |i| (lo[i] + hi[i]) / 2.0 }
    around = part[:chain][0..-2]
    unit = around.last && around.last.layer && around.last.layer.name =~ OPENING_TAG_RE
    hits = frames.each_with_index.filter_map do |(frame, (flo, fhi)), n|
      d = depth_axis([flo, fhi])
      side = 1 - d
      next unless centre[side].between?(flo[side], fhi[side]) && centre[2].between?(flo[2], fhi[2])

      other = frame[:chain][0..-2]
      shared = around.zip(other).take_while { |a, b| a == b }.size
      off = [flo[d] - hi[d], lo[d] - fhi[d], 0.0].max
      next if off > FRAME_REACH_MM && !(unit && shared == around.size)

      [[-shared, off, n], [frame, [flo, fhi]]]
    end
    hit = hits.min_by(&:first)
    hit && hit[1]
  end

  # Doors and windows: bars and glass must sit inside the depth of their frame and stay within it.
  def self.check_opening_units(model, parts)
    found = Hash.new { |h, k| h[k] = [] }
    roles = parts.map { |p| [p, opening_role(model, p)] }.reject { |_, r| r.nil? }
    frames = roles.select { |_, r| r == :frame }.map { |p, _| [p, world_box_mm(p)] }
    roles.each do |part, role|
      next if role == :frame
      # an opened leaf swings out of the frame depth by design, so parts inside a leaf are not measured against it
      next if part[:chain][0..-2].any? { |e| "#{e.name} #{e.definition.name}" =~ LEAF_NAME_RE }

      lo, hi = world_box_mm(part)
      host = frame_of(part, frames, [lo, hi])
      unless host
        found['opening_part_without_frame'] << part if role == :bar
        next
      end
      flo, fhi = host[1]
      d = depth_axis([flo, fhi])
      side = 1 - d
      unless within?(lo[d], hi[d], flo[d], fhi[d])
        key = role == :bar ? 'bar_outside_frame_depth' : 'glass_outside_frame_depth'
        found[key] << part.merge(detail: format('depth %.0f–%.0f mm, frame %.0f–%.0f mm', lo[d], hi[d], flo[d], fhi[d]))
      end
      next unless role == :bar
      next if within?(lo[side], hi[side], flo[side], fhi[side]) && within?(lo[2], hi[2], flo[2], fhi[2])

      found['bar_past_frame'] << part.merge(detail: 'runs beyond the outer edge of its frame')
    end
    found
  end

  # The part's names without the names of the groups around it: the frame of a door called
  # 'D1 with casing' is no casing.
  def self.name_of_its_own(part)
    around = part[:chain][0..-2].flat_map { |e| [e.name, e.definition.name] }.map(&:to_s).reject(&:empty?).uniq.sort_by { |n| -n.size }
    around.reduce(part_own_name(part)) { |own, n| own.gsub(n, ' ') }
  end

  # How the model is put together, not whether a part is wrong: what a section or a schedule would miss.
  # A company file may have a system of its own, so it is told apart from the faults.
  def self.check_standard(model, parts)
    single = parts.reject { |p| p[:nested] }
    named = ->(e) { !e.name.to_s.strip.empty? || e.definition.name !~ DEFAULT_DEF_RE }
    built = ->(p) { part_tag_name(model, p) =~ BUILT_TAG_RE }
    inside = ->(p) { p[:chain].any? { |e| e.is_a?(Sketchup::ComponentInstance) } }
    { 'no_material_tag' => single.reject { |p| part_material_tag(p) || inside.(p) },
      'no_name' => single.reject { |p| named.(p[:entity]) || inside.(p) },
      'no_storey' => single.select { |p| built.(p) && p[:chain].none? { |e| e.layer&.name.to_s.start_with?('LVL-') || e.name =~ STOREY_NAME_RE } },
      'colour_on_structure' => single.select { |p| part_tag_name(model, p) =~ /\AS-(BEAM|COLUMN|SLAB|FOOTING|GROUND-BEAM|LINTEL)|\AA-WALL\z/ && p[:chain].any? { |e| e.material && !e.get_attribute('AISketchBridge', 'build_color') } } }
  end

  # Structure: mouldings kept apart from walls and openings, and parts carrying real names.
  def self.check_structure(model, parts)
    found = Hash.new { |h, k| h[k] = [] }
    parts.each do |part|
      own = name_of_its_own(part)
      own_tag = part[:entity].layer ? part[:entity].layer.name : ''
      next unless own =~ MOLDING_NAME_RE || own_tag =~ /MOLD|TRIM/i

      # The casing of a library unit belongs to its component and is replaced with it.
      next if part[:chain].any? { |e| e.definition.respond_to?(:get_attribute) && e.definition.get_attribute('AISketchBridge', 'door_spec') }

      host = part[:chain][0..-2].find { |e| e.layer && e.layer.name =~ HOST_TAG_RE }
      found['molding_inside_wall_or_opening'] << part.merge(detail: "inside #{host.layer.name} '#{host.name}'") if host
    end
    model.entities.each do |e|
      next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      next unless e.name.to_s.strip.empty? && e.definition.name =~ DEFAULT_DEF_RE

      found['unnamed_top_level'] << { entity: e, chain: [e], tr: e.transformation }
    end
    found
  end

  def self.assembly_label(part)
    row = part_label(part)
    row['name'] = part[:entity].name.to_s.empty? ? part[:entity].definition.name : part[:entity].name
    row['detail'] = part[:detail] if part[:detail]
    row['distance_mm'] = part[:distance_mm] if part.key?(:distance_mm)
    row['other'] = { 'id' => part[:other][:entity].persistent_id.to_s, 'path' => part_path(part[:other]) } if part[:other]
    row
  end
end

module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[CONTACT_TAG_RE CONTACT_NAME_RE CONTACT_GAP_MAX_MM JOINT_TRI_BUDGET JOINT_PART_FACES JOINT_SECONDS].each { |c| remove_const(c) if const_defined?(c, false) }
  CONTACT_TAG_RE = /COLUMN|COL\b|A-WALL|RAILING|S-BEAM/i
  CONTACT_NAME_RE = /column|pillar|\bpost\b|cột|\bcot\b|wall|tường|railing|lan can/i
  CONTACT_GAP_MAX_MM = 300.0
  JOINT_TRI_BUDGET = 300_000
  JOINT_PART_FACES = 4000
  JOINT_SECONDS = 12.0

  # Columns, walls and railings should meet what is above and below them: a small gap
  # (1–300 mm) to the nearest part over the same footprint is almost always a modelling slip.
  # Boxes find the part above or below; the gap is then measured on the real faces, so a sloped
  # part whose box only looks apart is not reported. Railings are left to the joint checks.
  def self.check_contacts(parts, solids)
    found = Hash.new { |h, k| h[k] = [] }
    contact_rows(solids).each do |key, i, j, gap, where|
      found[key] << parts[i].merge(detail: format('%.0f mm gap %s', gap, where), distance_mm: gap.round(1), other: parts[j])
    end
    found
  end

  def self.contact_rows(solids)
    solids.each_with_index.flat_map do |s, i|
      # The posts of a truss are members too: their ends are checked by bar_end_open.
      standing = s[:tag] =~ /COLUMN|COL\b|A-WALL/i || (s[:own_name] =~ CONTACT_NAME_RE && s[:tag] !~ /S-BEAM/i)
      next [] unless standing || s[:tag] =~ CONTACT_TAG_RE
      # Tiles that end half way up a wall are meant to.
      next [] if Joints.railing?(s) || s[:tag] =~ /A-FINISH/i

      lo = s[:lo]
      hi = s[:hi]
      below = nil
      above = nil
      solids.each_with_index do |o, j|
        next if j == i || o[:tag] =~ /CEILING/i # hangs under the structure, carries nothing and needs no support

        olo = o[:lo]
        ohi = o[:hi]
        next unless olo[0] < hi[0] - ASSEMBLY_TOL_MM && ohi[0] > lo[0] + ASSEMBLY_TOL_MM &&
                    olo[1] < hi[1] - ASSEMBLY_TOL_MM && ohi[1] > lo[1] + ASSEMBLY_TOL_MM

        below = [ohi[2], j] if ohi[2] <= lo[2] + ASSEMBLY_TOL_MM && (below.nil? || ohi[2] > below[0])
        above = [olo[2], j] if olo[2] >= hi[2] - ASSEMBLY_TOL_MM && (above.nil? || olo[2] < above[0])
      end
      # A flight or a pitched roof starts lower than the wall under it ends, so its box is not above the wall: the real faces tell.
      slanted = part_over(s, solids) if standing && (above.nil? || above[0] - hi[2] > ASSEMBLY_TOL_MM)
      slanted = nil if slanted && slanted[0] > CONTACT_GAP_MAX_MM
      above = nil if slanted || carries_level_slab?(s, solids)
      [['gap_below', below, lo[2] - (below ? below[0] : 0), 'above the part below'],
       ['gap_above', above, (above ? above[0] : 0) - hi[2], 'under the part above']].filter_map do |key, hit, gap, where|
        next unless hit && gap > ASSEMBLY_TOL_MM && gap <= CONTACT_GAP_MAX_MM

        o = solids[hit[1]]
        # A beam, truss member or tube is carried at its ends. What passes over or under it counts only when flat
        # faces look at each other, such as a slab floating over a beam; members that part at a node do not.
        next unless standing || Joints.facing_faces(s, o, CONTACT_GAP_MAX_MM) do |fa, fb, n, d|
          n[2].abs > 0.3 && !Joints.gap_filled?(fa, fb, n, d, solids - [s, o])
        end

        gap = Joints.solid_distance(s, o, ASSEMBLY_TOL_MM)
        # The box of a pitched roof starts at its eaves: over a part further in, the roof itself is out of reach.
        [key, i, hit[1], gap, where] if gap > ASSEMBLY_TOL_MM && gap <= CONTACT_GAP_MAX_MM
      end + (slanted && slanted[0] > ASSEMBLY_TOL_MM ? [['gap_above', i, slanted[1], slanted[0], 'under the part above']] : [])
    end
  end

  # A column or beam that ends level with the slab beside it has done its work there: what hangs higher up, such as a roof over a flat slab, is not its to carry.
  def self.carries_level_slab?(s, solids)
    return false unless s[:tag] =~ /COLUMN|COL\b|S-BEAM/i

    solids.any? do |o|
      !o.equal?(s) && o[:tag] =~ /S-SLAB/i && (o[:hi][2] - s[:hi][2]).abs <= ASSEMBLY_TOL_MM &&
        [0, 1].all? { |k| o[:lo][k] <= s[:hi][k] + ASSEMBLY_TOL_MM && o[:hi][k] >= s[:lo][k] - ASSEMBLY_TOL_MM }
    end
  end

  # The slanted part a wall or column ends under: [mm straight up to its nearest face, index], 0 when they touch, nil without one.
  def self.part_over(s, solids)
    lo = s[:lo]
    hi = s[:hi]
    up = [0.0, 0.0, 1.0]
    top = nil
    solids.each_with_index.filter_map do |o, j|
      next if o.equal?(s) || o[:tag] =~ /CEILING|A-FINISH|DOOR|WINDOW/i || Joints.railing?(o)
      next unless o[:lo][2] < hi[2] - ASSEMBLY_TOL_MM && o[:hi][2] > hi[2] + ASSEMBLY_TOL_MM &&
                  [0, 1].all? { |k| o[:lo][k] < hi[k] - ASSEMBLY_TOL_MM && o[:hi][k] > lo[k] + ASSEMBLY_TOL_MM }
      return [0.0, j] if Joints.solid_distance(s, o, ASSEMBLY_TOL_MM) <= ASSEMBLY_TOL_MM
      next if o[:approx]

      top ||= Joints.end_samples(s[:faces].select { |f| f[:n][2] > 0.3 }.flat_map { |f| f[:tris] })
      cast = Joints.caster(up, o[:faces])
      gap = top.filter_map { |p| cast.call(p) }.min
      [gap, j] if gap
    end.min_by(&:first)
  end

  # Parts as plain data for Joints: names, tag, material, box and faces as triangles in world mm.
  # A part with too many faces, or past the overall budget, is stood in for by its box.
  def self.joint_solids(model, parts)
    budget = JOINT_TRI_BUDGET
    parts.each_with_index.map do |part, i|
      e = part[:entity]
      lo, hi = world_box_mm(part)
      faces = e.definition.entities.grep(Sketchup::Face)
      approx = faces.size > JOINT_PART_FACES || budget <= 0
      tris = approx ? box_faces(lo, hi) : faces.map { |f| face_tris(f, part[:tr]) }.compact
      budget -= tris.sum { |f| f[:tris].size }
      holder = part[:chain].reverse.find(&:material)
      { i: i, name: part_names(part), own_name: part_own_name(part), tag: part_tag_name(model, part),
        material: [holder&.material&.name, part_material_tag(part)].compact.join(' '), lo: lo, hi: hi, faces: tris, approx: approx }
    end
  end

  def self.face_tris(face, tr)
    mesh = face.mesh(0)
    pts = mesh.points.map { |p| q = p.transform(tr); [q.x.to_mm, q.y.to_mm, q.z.to_mm] }
    tris = mesh.polygons.map { |poly| poly.map { |k| pts[k.abs - 1] } }.select { |t| t.size == 3 }
    return nil if tris.empty?

    n = face.normal.transform(tr)
    return nil if n.length.zero?

    n.normalize!
    { n: [n.x, n.y, n.z], tris: tris }
  end

  def self.box_faces(lo, hi)
    x0, y0, z0 = lo
    x1, y1, z1 = hi
    quad = lambda do |n, a, b, c, d|
      { n: n, tris: [[a, b, c], [a, c, d]] }
    end
    [quad.call([0, 0, -1], [x0, y0, z0], [x0, y1, z0], [x1, y1, z0], [x1, y0, z0]),
     quad.call([0, 0, 1], [x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]),
     quad.call([-1, 0, 0], [x0, y0, z0], [x0, y0, z1], [x0, y1, z1], [x0, y1, z0]),
     quad.call([1, 0, 0], [x1, y0, z0], [x1, y1, z0], [x1, y1, z1], [x1, y0, z1]),
     quad.call([0, -1, 0], [x0, y0, z0], [x1, y0, z0], [x1, y0, z1], [x0, y0, z1]),
     quad.call([0, 1, 0], [x0, y1, z0], [x0, y1, z1], [x1, y1, z1], [x1, y1, z0])]
  end

  # Joint checks (see joint_checks.rb) as rows check_model can list.
  def self.check_joints(parts, solids)
    joints = Joints.run(solids, seconds: JOINT_SECONDS)
    meta = joints.delete(:meta)
    found = Hash.new { |h, k| h[k] = [] }
    Joints::KEYS.each do |key|
      found[key] = joints[key].map do |r|
        parts[r[:i]].merge(detail: r[:detail], distance_mm: r[:distance_mm], other: r[:other] ? parts[r[:other]] : nil)
      end
    end
    [found, meta]
  end
end
