# Joint checks for check_model on plain data, no SketchUp needed: ruby tests/test_joint_checks.rb
module AISketchBridge; end
load File.expand_path('../ai_sketch_bridge/assembly_checks.rb', __dir__)
load File.expand_path('../ai_sketch_bridge/joint_checks.rb', __dir__)

J = AISketchBridge::Joints unless defined?(J)
def check(label, ok)
  raise "FAILED: #{label}" unless ok

  puts "ok   #{label}"
end

def box(i, name, tag, lo, hi, material: '')
  { i: i, name: name, own_name: name, tag: tag, material: material, lo: lo.map(&:to_f), hi: hi.map(&:to_f),
    faces: AISketchBridge.box_faces(lo.map(&:to_f), hi.map(&:to_f)), approx: false }
end

# A closed solid from quads (4 points each); normals are turned to face away from the centre.
def solid(i, name, tag, quads)
  pts = quads.flatten(1)
  centre = (0..2).map { |k| pts.sum { |p| p[k] } / pts.size.to_f }
  faces = quads.map do |a, b, c, d|
    n = J.cross(J.sub(b, a), J.sub(c, a))
    n = J.mul(n, 1.0 / J.len(n))
    mid = (0..2).map { |k| (a[k] + b[k] + c[k] + d[k]) / 4.0 }
    n = J.mul(n, -1.0) if J.dot(n, J.sub(mid, centre)).negative?
    { n: n, tris: [[a, b, c], [a, c, d]] }
  end
  lo = (0..2).map { |k| pts.map { |p| p[k] }.min.to_f }
  hi = (0..2).map { |k| pts.map { |p| p[k] }.max.to_f }
  { i: i, name: name, own_name: name, tag: tag, material: '', lo: lo, hi: hi, faces: faces, approx: false }
end

# A handrail 40 wide and 40 high running along x and rising 400 mm over 1000 mm; its underside
# is at z = z0 + 0.4 * x.
def sloped_rail(i, z0, y0 = 130.0)
  y1 = y0 + 40
  p = ->(x, y, dz) { [x.to_f, y.to_f, z0 + 0.4 * x + dz] }
  b = [p[0, y0, 0], p[1000, y0, 0], p[1000, y1, 0], p[0, y1, 0]]
  t = [p[0, y0, 40], p[1000, y0, 40], p[1000, y1, 40], p[0, y1, 40]]
  solid(i, 'Stair_Handrail', 'A-RAILING', [b, t, [b[0], b[1], t[1], t[0]], [b[1], b[2], t[2], t[1]],
                                           [b[2], b[3], t[3], t[2]], [b[3], b[0], t[0], t[3]]])
end

def rows(found, key)
  found[key] || []
end

# ---------------------------------------------------------------- geometry
q = J.closest_on_tri([5, 5, 10], [0, 0, 0], [10, 0, 0], [0, 10, 0])
check('closest point on a triangle lies under the point', J.len(J.sub(q, [5, 5, 0])) < 1e-9)
cube = box(0, 'Cube', 'A-WALL', [0, 0, 0], [100, 100, 100])
check('inside a closed solid', J.inside?([50, 50, 50], cube))
check('outside a closed solid', !J.inside?([50, 50, 150], cube))
check('point distance to a face', (J.point_distance([50, 50, 130], cube) - 30).abs < 1e-9)
a = box(0, 'A', 'A-WALL', [0, 0, 0], [100, 100, 10])
b = box(1, 'B', 'A-WALL', [50, 50, 30], [150, 150, 40])
check('distance between solids', (J.solid_distance(a, b) - 20).abs < 1e-9)
top = a[:faces].find { |f| f[:n] == [0, 0, 1] }
under = b[:faces].find { |f| f[:n] == [0, 0, -1] }
check('facing area of two offset squares is their overlap', (J.facing_area(top, under, top[:n]) - 2500).abs < 1e-6)

# ---------------------------------------------------------------- 1. balusters
tread = box(0, 'Stair_T1', 'A-STAIR', [0, 0, 0], [1000, 300, 40])
# underside of the rail over x = 500 is at 200 + 200 = 400: a baluster from 40 to 400 meets it.
good = J.run([tread, sloped_rail(1, 200.0), box(2, 'Baluster_1', 'A-RAILING', [490, 140, 40], [510, 160, 400])])
check('baluster that meets tread and sloped rail is clean',
      rows(good, 'baluster_top_off_rail').empty? && rows(good, 'baluster_foot_off_floor').empty?)
kerb = J.run([box(0, 'Kerb', 'A-RAILING', [0, 100, 0], [1000, 200, 40]), sloped_rail(1, 200.0), box(2, 'Baluster_1', 'A-RAILING', [490, 140, 40], [510, 160, 400])])
check('a baluster may stand on the kerb of its railing', rows(kerb, 'baluster_foot_off_floor').empty?)
bad = J.run([tread, sloped_rail(1, 200.0), box(2, 'Baluster_1', 'A-RAILING', [490, 140, 60], [510, 160, 360])])
top_row = rows(bad, 'baluster_top_off_rail').first
foot_row = rows(bad, 'baluster_foot_off_floor').first
check('baluster top 40 mm under the sloped rail is reported with the measured gap',
      top_row && top_row[:i] == 2 && (top_row[:distance_mm] - 37.1).abs < 0.5 && top_row[:other] == 1)
check('baluster foot 20 mm over the tread is reported', foot_row && (foot_row[:distance_mm] - 20).abs < 0.01)
# the rail runs 100 mm to the side, as at the turn of a well where the rail is rounded off.
aside = J.run([tread, sloped_rail(1, 200.0, 230.0), box(2, 'Baluster_1', 'A-RAILING', [490, 140, 40], [510, 160, 420])])
row = rows(aside, 'baluster_top_off_rail').first
check('baluster standing outside the rail line is reported', row && row[:distance_mm] > 60)
# the box of the sloped rail starts at z = 200, far under the baluster top: no false gap from boxes.
rail = sloped_rail(1, 200.0)
post = box(2, 'Baluster_1', 'A-RAILING', [490, 140, 40], [510, 160, 400])
check('box of a sloped rail overlaps the post but the faces just touch', rail[:lo][2] < 400 && J.solid_distance(post, rail) < 0.01)
check('railings are left out of gap_below and gap_above', J.railing?(rail) && J.railing?(post))

# ---------------------------------------------------------------- 2a. small gaps
slab = box(0, 'Slab', 'S-SLAB', [0, 0, 0], [2000, 2000, 150])
touching = J.run([slab, box(1, 'Wall', 'A-WALL', [0, 0, 150], [200, 2000, 3000])])
check('wall standing on its slab has no gap', rows(touching, 'parts_gap').empty?)
gap = J.run([slab, box(1, 'Wall', 'A-WALL', [0, 0, 170], [200, 2000, 3000])])
row = rows(gap, 'parts_gap').first
check('wall 20 mm over its slab is reported with distance and the other part',
      row && (row[:distance_mm] - 20).abs < 0.01 && [row[:i], row[:other]].sort == [0, 1])
check('gap of 80 mm is not a slip', rows(J.run([slab, box(1, 'Wall', 'A-WALL', [0, 0, 230], [200, 2000, 3000])]), 'parts_gap').empty?)
check('gap of 3 mm is within tolerance', rows(J.run([slab, box(1, 'Wall', 'A-WALL', [0, 0, 153], [200, 2000, 3000])]), 'parts_gap').empty?)
door = J.run([slab, box(1, 'Door leaf', 'A-DOOR', [0, 0, 170], [900, 40, 2100])])
check('doors are left out of the joint checks', rows(door, 'parts_gap').empty?)
# A stair body, a 30 mm tread on it and a post standing on the tread: body and post face each
# other 30 mm apart, but the tread fills that space, so it is no gap (plan_stair_lines output).
stair_body = box(0, 'STAIR_Body', 'A-STAIR', [0, 0, 0], [1000, 300, 145])
tread = box(1, 'STAIR_Tread_01', 'A-STAIR', [0, 0, 145], [1000, 300, 175])
post_block = box(2, 'STAIR_Guard', 'A-RAILING', [900, 0, 175], [1000, 300, 1100])
filled = J.run([stair_body, tread, post_block])
check('no gap reported when a tread fills the space between body and guard', rows(filled, 'parts_gap').empty?)
lifted = J.run([stair_body, box(1, 'STAIR_Tread_01', 'A-STAIR', [0, 0, 165], [1000, 300, 195])])
check('a tread lifted 20 mm off the body is still a gap', rows(lifted, 'parts_gap').size == 1)
# The guard of plan_stair_lines is one block of posts standing 40 mm in front of the next riser.
riser = box(0, 'STAIR_Body', 'A-STAIR', [0, 300, 0], [1000, 600, 320])
guard_front = box(1, 'STAIR_Guard', 'A-RAILING', [940, 240, 175], [960, 260, 1100])
check('a railing standing near a riser is not a gap', rows(J.run([riser, guard_front]), 'parts_gap').empty?)

# ---------------------------------------------------------------- 2b. hanging parts
resting = J.run([slab, box(1, 'Bench', 'I-FURNITURE', [500, 500, 150], [1500, 900, 600])])
check('part resting on a slab is not hanging', rows(resting, 'hanging_part').empty?)
floating = J.run([slab, box(1, 'Bench', 'I-FURNITURE', [500, 500, 650], [1500, 900, 1100])])
check('part 500 mm over everything is hanging', rows(floating, 'hanging_part').map { |r| r[:i] } == [1])
beside = J.run([slab, box(1, 'Wall', 'A-WALL', [0, 0, 150], [200, 2000, 3000]),
                box(2, 'Shelf', 'I-CABINET', [200, 500, 1500], [500, 900, 1540])])
check('part fixed beside a wall is not hanging', rows(beside, 'hanging_part').empty?)
stacked = J.run([slab, box(1, 'Box A', 'A-SLAB', [500, 500, 1500], [1000, 1000, 1700]),
                 box(2, 'Box B', 'A-SLAB', [500, 500, 1700], [1000, 1000, 1900])])
check('two parts resting only on each other in mid-air both hang', rows(stacked, 'hanging_part').map { |r| r[:i] }.sort == [1, 2])
twins = J.run([slab, box(1, 'Box A', 'A-SLAB', [500, 500, 1500], [1000, 1000, 1700]),
               box(2, 'Box A copy', 'A-SLAB', [500, 500, 1500], [1000, 1000, 1700])])
check('two copies on top of each other in mid-air both hang', rows(twins, 'hanging_part').size == 2)
tower = J.run([slab, box(1, 'Wall F1', 'A-WALL', [0, 0, 150], [200, 2000, 3000]),
               box(2, 'Wall F2', 'A-WALL', [0, 0, 3170], [200, 2000, 6000])])
check('a wall standing on a wall that stands on the slab does not hang', rows(tower, 'hanging_part').empty?)

# ---------------------------------------------------------------- 3. soil in a planter
def planter(gap_right)
  [box(0, 'Planter base', 'A-WALL', [0, 0, 0], [1000, 600, 50]),
   box(1, 'Planter_L', 'A-WALL', [0, 0, 50], [50, 600, 450]),
   box(2, 'Planter_R', 'A-WALL', [950 + gap_right, 0, 50], [1000 + gap_right, 600, 450]),
   box(3, 'Planter_F', 'A-WALL', [50, 0, 50], [950, 50, 450]),
   box(4, 'Planter_B', 'A-WALL', [50, 550, 50], [950, 600, 450]),
   box(5, 'Planter_Soil', 'A-FINISH-FLOOR', [50, 50, 50], [950, 550, 400], material: 'X11_Soil')]
end
check('soil filling its planter is clean', rows(J.run(planter(0)), 'fill_not_touching_container').empty?)
row = rows(J.run(planter(30)), 'fill_not_touching_container').first
check('soil 30 mm short of one planter wall is reported for that side',
      row && row[:i] == 5 && row[:detail].include?('+x side 30 mm') && !row[:detail].include?('-x'))
check('planters are checked but plants are not', !J.skipped?(box(0, 'GF_Planter_US_F', 'A-WALL', [0, 0, 0], [1, 1, 1])) &&
      J.skipped?(box(0, 'Trop_Stair_Monstera_1', 'I-DECOR', [0, 0, 0], [1, 1, 1])) && J.skipped?(box(0, 'Palm', 'A-WALL', [0, 0, 0], [1, 1, 1])))
check('soil is found by name, tag or material', J.fill?(box(0, 'Group 7', 'm_earth', [0, 0, 0], [1, 1, 1])) &&
      J.fill?(box(0, 'Bồn đất', 'A-WALL', [0, 0, 0], [1, 1, 1])) && !J.fill?(box(0, 'Update data', 'A-WALL', [0, 0, 0], [1, 1, 1])))

# ---------------------------------------------------------------- 4. railing with no floor
on_floor = J.run([slab, box(1, 'Balcony_Handrail', 'A-RAILING', [0, 1900, 1050], [2000, 1950, 1100])])
check('handrail over a slab is clean', rows(on_floor, 'railing_without_floor').empty?)
void = J.run([slab, box(1, 'Balcony_Handrail', 'A-RAILING', [0, 2300, 1050], [2000, 2350, 1100])])
check('handrail with nothing under it is reported', rows(void, 'railing_without_floor').map { |r| r[:i] } == [1])

# ---------------------------------------------------------------- limits
late = J.run([slab, box(1, 'Wall', 'A-WALL', [0, 0, 170], [200, 2000, 3000])], seconds: 0.0)
check('time limit stops the checks and says so', late[:meta]['stopped_early'] && rows(late, 'parts_gap').empty?)
many = J.run([slab] + (1..30).map { |k| box(k, "Block #{k}", 'A-WALL', [k * 1000, 0, 1000], [k * 1000 + 20, 20, 1020]) }, max_rows: 5)
check('rows per check are capped', rows(many, 'hanging_part').size == 5)


# ---------------------------------------------------------------- 5. ends of bars, tops of walls
# A solid from an outline [x, z] extruded from y0 to y1.
def prism(i, name, tag, outline, y0, y1)
  area = outline.each_with_index.sum { |a, k| b = outline[(k + 1) % outline.size]; a[0] * b[1] - b[0] * a[1] }
  pts = area.negative? ? outline.reverse : outline
  at = ->(p, y) { [p[0].to_f, y.to_f, p[1].to_f] }
  sides = pts.each_with_index.map do |a, k|
    b = pts[(k + 1) % pts.size]
    l = Math.hypot(b[0] - a[0], b[1] - a[1])
    { n: [(b[1] - a[1]) / l, 0.0, -(b[0] - a[0]) / l], tris: [[at[a, y0], at[b, y0], at[b, y1]], [at[a, y0], at[b, y1], at[a, y1]]] }
  end
  # Fan triangles are enough for the convex shapes used here.
  caps = [[y0, -1.0], [y1, 1.0]].map { |y, n| { n: [0.0, n, 0.0], tris: (1..pts.size - 2).map { |k| [at[pts[0], y], at[pts[k], y], at[pts[k + 1], y]] } } }
  xs, zs = pts.map(&:first), pts.map(&:last)
  { i: i, name: name, own_name: name, tag: tag, material: '', lo: [xs.min, y0, zs.min].map(&:to_f), hi: [xs.max, y1, zs.max].map(&:to_f), faces: sides + caps, approx: false }
end

# The right half of an arched frame: inner edge on a circle of 800 mm round (0, 0), from 20 to 70 degrees.
def arch_frame(i)
  steps = (0..25).map { |k| (20 + 2 * k) * Math::PI / 180 }
  quads = steps.each_cons(2).map { |a, b| [[800, a], [860, a], [860, b], [800, b]].map { |r, t| [r * Math.cos(t), r * Math.sin(t)] } }
  parts = quads.map { |q| prism(i, 'W1_Frame', 'A-WINDOW', q, 0, 80) }
  # The radial faces between the pieces are inside the frame.
  faces = parts.flat_map { |p| p[:faces].reject { |f| f[:n][1].abs < 0.5 && (f[:n][0] * f[:tris][0][0][0] + f[:n][2] * f[:tris][0][0][2]).abs < 100 } }
  { i: i, name: 'W1_Frame', own_name: 'W1_Frame', tag: 'A-WINDOW', material: '', lo: (0..2).map { |k| parts.map { |p| p[:lo][k] }.min }, hi: (0..2).map { |k| parts.map { |p| p[:hi][k] }.max }, faces: faces, approx: false }
end
edge = ->(z) { Math.sqrt(800.0**2 - z**2) }
square = J.run([arch_frame(0), prism(1, 'W1_Transom_1', 'A-WINDOW', [[0, 577], [edge[623], 577], [edge[623], 623], [0, 623]], 10, 40)])
row = rows(square, 'bar_end_open').first
check('a transom cut square under an arch is reported with the open wedge', row && row[:i] == 1 && row[:other].zero? && (row[:distance_mm] - (edge[577] - edge[623])).abs < 3)
follow = (0..6).map { |k| z = 577 + 46.0 * k / 6; [edge[z], z] }
fitted = J.run([arch_frame(0), prism(1, 'W1_Transom_1', 'A-WINDOW', [[0, 577]] + follow + [[0, 623]], 10, 40)])
check('a transom cut along the arch is clean', rows(fitted, 'bar_end_open').empty?)

# A truss: the web member runs up to a sloped chord (1 in 2), in the plane y 0..50.
chord = prism(0, 'Chord', 'S-ROOF', [[0, 1000], [2000, 2000], [2000, 2100], [0, 1100]], 0, 50)
post_sq = prism(1, 'Web_1', 'S-ROOF', [[980, 0], [1030, 0], [1030, 1490], [980, 1490]], 0, 50)
row = rows(J.run([chord, post_sq]), 'bar_end_open').first
check('a truss member with a square end under a sloped chord is reported', row && row[:i] == 1 && (row[:distance_mm] - 25).abs < 2)
post_cut = prism(1, 'Web_1', 'S-ROOF', [[980, 0], [1030, 0], [1030, 1515], [980, 1490]], 0, 50)
check('a truss member cut along the chord is clean', rows(J.run([chord, post_cut]), 'bar_end_open').empty?)
post_short = prism(1, 'Web_1', 'S-ROOF', [[980, 0], [1030, 0], [1030, 1503], [980, 1478]], 0, 50)
row = rows(J.run([chord, post_short]), 'bar_end_open').first
check('a member that stops 12 mm short is reported', row && (row[:distance_mm] - 12).abs < 1)
free = prism(1, 'Web_1', 'S-ROOF', [[980, 0], [1030, 0], [1030, 900], [980, 900]], 0, 50)
check('a free end is not a fault', rows(J.run([chord, free]), 'bar_end_open').empty?)
deep = prism(1, 'Web_1', 'S-ROOF', [[980, 0], [1030, 0], [1030, 1530], [980, 1530]], 0, 50)
check('an end let into the next part is closed', rows(J.run([chord, deep]), 'bar_end_open').empty?)

flight = prism(0, 'Stair_Body', 'A-STAIR', [[0, 1000], [2000, 2000], [2000, 2200], [0, 1200]], 0, 1000)
level = prism(1, 'W9', 'A-WALL', [[0, 0], [2000, 0], [2000, 1000], [0, 1000]], 400, 500)
row = rows(J.run([flight, level]), 'wall_top_open').first
check('a level wall top under a sloping flight is reported', row && row[:i] == 1 && row[:distance_mm] > 950)
raked = prism(1, 'W9', 'A-WALL', [[0, 0], [2000, 0], [2000, 2000], [0, 1000]], 400, 500)
check('a wall top that follows the flight is clean', rows(J.run([flight, raked]), 'wall_top_open').empty?)
low = prism(1, 'W9', 'A-WALL', [[0, 0], [2000, 0], [2000, 600], [0, 600]], 400, 500)
check('a low wall well under the flight is left alone', rows(J.run([flight, low]), 'wall_top_open').empty?)

# A door leaf 23 mm over the floor and 3 mm over its threshold is right; a frame leg 12 mm short of the head is not.
floor = box(0, 'S1', 'S-SLAB', [-500, -500, -100], [1500, 500, 0])
stile = box(1, 'D1_Leaf_Stile', 'A-DOOR', [0, 0, 23], [80, 40, 2200])
sill = box(2, 'D1_Threshold', 'A-DOOR', [-50, -20, 0], [950, 60, 20])
check('a leaf that clears the floor is not a fault', rows(J.run([floor, stile]), 'bar_end_open').empty?)
check('a leaf that clears its threshold is not a fault', rows(J.run([floor, stile, sill]), 'bar_end_open').empty?)
leg = box(1, 'D1_Frame_Leg', 'A-DOOR', [0, 0, 0], [50, 80, 2188])
head = box(2, 'D1_Frame_Head', 'A-DOOR', [0, 0, 2200], [900, 80, 2250])
row = rows(J.run([floor, leg, head]), 'bar_end_open')
check('a frame leg that stops short of the head is reported once', row.size == 1 && row[0][:i] == 1 && (row[0][:distance_mm] - 12).abs < 0.1)

# A space frame: ball nodes and tubes that narrow to a cone. Rings [distance along dir, radius] around a line.
turned = lambda do |i, name, from, dir, rings, sides|
  u = J.cross(dir[2].abs < 0.9 ? [0, 0, 1] : [1, 0, 0], dir)
  u = J.mul(u, 1.0 / J.len(u))
  v = J.cross(dir, u)
  loops = rings.map { |d, r| (0...sides).map { |k| t = 2 * Math::PI * k / sides; J.add(from, J.add(J.mul(dir, d), J.add(J.mul(u, r * Math.cos(t)), J.mul(v, r * Math.sin(t))))) } }
  faces = loops.each_cons(2).flat_map { |a, b| (0...sides).map { |k| j = (k + 1) % sides; [a[k], a[j], b[j], b[k]] } }
  faces = faces.map { |q| q.each_with_index.reject { |p, k| J.len(J.sub(p, q[k - 1])) < 1e-6 }.map(&:first) }.map do |q|
    n = J.cross(J.sub(q[1], q[0]), J.sub(q[2], q[0]))
    { n: J.mul(n, 1.0 / J.len(n)), tris: (1..q.size - 2).map { |k| [q[0], q[k], q[k + 1]] } }
  end
  pts = loops.flatten(1)
  { i: i, name: name, own_name: name, tag: 'S-BEAM', material: '', faces: faces, approx: false,
    lo: (0..2).map { |k| pts.map { |q| q[k] }.min }, hi: (0..2).map { |k| pts.map { |q| q[k] }.max } }
end
ball = ->(i, at) { turned[i, "Node_#{i}", at, [0.0, 0.0, 1.0], (0..12).map { |k| [-72 * Math.cos(Math::PI * k / 12), 72 * Math.sin(Math::PI * k / 12)] }, 24] }
tube = lambda do |i, a, b, short = 0|
  long = J.len(J.sub(b, a))
  turned[i, "Tube_#{i}", a, J.mul(J.sub(b, a), 1.0 / long), [[72, 0], [70.1, 16.5], [126, 30], [long - 126 - short, 30], [long - 70.1 - short, 16.5], [long - 72 - short, 0]], 20]
end
p0 = [0.0, 0.0, 4000.0]; p1 = [2000.0, 0.0, 4000.0]; p2 = [1000.0, 1000.0, 2600.0]
frame = [ball[0, p0], ball[1, p1], ball[2, p2], tube[3, p0, p1], tube[4, p2, p0], tube[5, p2, p1]]
found = J.run(frame)
check('tubes that narrow to a cone at a ball are clean', J::KEYS.all? { |k| k == 'hanging_part' || rows(found, k).empty? })
check('  and no gap is seen between tubes that part at a node', AISketchBridge.contact_rows(frame).empty?)
found = rows(J.run([ball[0, p0], ball[1, p1], tube[2, p0, p1, 14]]), 'bar_end_open')
check('a tube that stops short of its ball is reported', found.size == 1 && found[0][:distance_mm].between?(8, 16))
beam = box(0, 'B1', 'S-BEAM', [0, 0, 2700], [4000, 200, 3000])
over = box(1, 'S2', 'S-SLAB', [0, -1000, 3020], [4000, 1000, 3140])
check('a slab floating over a beam is still reported', AISketchBridge.contact_rows([beam, over]).map { |r| [r[0], r[1], r[3].round] } == [['gap_above', 0, 20]])
flat = box(2, 'S_flat', 'S-SLAB', [0, 200, 2880], [4000, 3000, 3000])
post = box(3, 'C1', 'S-COLUMN', [1000, 200, 0], [1200, 400, 3000])
roof = box(4, 'R1', 'S-SLAB', [0, -1000, 3270], [4000, 3000, 3400])
above = ->(*list) { AISketchBridge.contact_rows(list).select { |r| r[0] == 'gap_above' }.map { |r| [r[1], r[2], r[3].round] } }
check('a beam and a column that end level with their slab are not short of the roof over it', above.(beam, flat, post, roof).empty?)
check('  without that slab both are', above.(beam, post, roof) == [[0, 2, 270], [1, 2, 270]])
lid = box(2, 'R1_CEILING', 'A-FINISH-CEILING', [0, -1000, 2600], [4000, 1000, 2612])
wall = box(3, 'W_under_stair', 'A-WALL', [0, 0, 0], [4000, 100, 2400])
check('a ceiling is neither what a beam stands on nor what a wall ends under', AISketchBridge.contact_rows([beam, lid, wall]).none? { |r| r[2] == 1 })
got = AISketchBridge.contact_rows([beam, lid, wall]).map { |r| [r[0], r[1], r[2], r[3].round] }
check("  the beam behind it still counts #{got}", got.include?(['gap_above', 2, 0, 300]))

# The wall ends at the underside of a flight; the tread over it is not what it ends under. A wall that stays clear of the flight is not excused.
body = prism(4, 'ST_Body', 'A-STAIR', [[0, 1000], [2000, 2000], [2000, 2200], [0, 1200]], 0, 1000)
tread = box(5, 'ST_Tread_9', 'A-STAIR', [1000, 0, 1700], [1300, 1000, 1730])
ends = ->(top) { AISketchBridge.contact_rows([box(0, 'W8', 'A-WALL', [1000, 400, 0], [1300, 500, top]), body, tread]).select { |r| r[0] == 'gap_above' } }
check('a wall that touches the slanted underside of a flight has no gap above', ends.(1500).empty?)
check('a wall that stops short of the flight is open by the height to the flight, not to the tread', ends.(1450).map { |r| [r[2], r[3].round] } == [[1, 50]])
bare = ->(top) { AISketchBridge.contact_rows([box(0, 'W8', 'A-WALL', [1000, 400, 0], [1300, 500, top]), body]).map { |r| [r[0], r[3].round] } }
check('  also where no tread is near', bare.(1450) == [['gap_above', 50]] && bare.(1100).empty? && bare.(1500).empty?)

# A sill runs past a moulded casing, whose section falls away from it: no fault.
stool = box(0, 'D1_Sill', 'A-WINDOW', [0, -40, 0], [1000, 60, 30])
nosing = prism(1, 'D1_Casing', 'A-FINISH-WALL', [[1000, -200], [1090, -200], [1090, 200], [1000, 200]], -25, 0)
nosing[:faces] = solid(1, 'x', 'y', [[[1000, -40, -200], [1000, -40, 200], [1000, 0, 200], [1000, 0, -200]], [[1000, -40, -200], [1090, 0, -200], [1090, 0, 200], [1000, -40, 200]], [[1000, 0, -200], [1000, 0, 200], [1090, 0, 200], [1090, 0, -200]]])[:faces]
check('a sill beside a casing is not a fault', rows(J.run([stool, nosing]), 'bar_end_open').empty?)

# Two gusset plates on both faces of a chord that does not reach their corners.
plates = [box(0, 'Plate_A', 'S-BEAM', [0, 0, 0], [300, 6, 300]), box(1, 'Plate_B', 'S-BEAM', [0, 56, 0], [300, 62, 300]), box(2, 'Chord', 'S-BEAM', [-900, 6, 40], [900, 56, 240])]
check('plates on both faces of a chord are no gap', rows(J.run(plates), 'parts_gap').empty?)
check('  but two plates with nothing between them are', rows(J.run(plates[0, 2]), 'parts_gap').size == 1)

# The name of the door says 'casing'; its frame is no casing.
Thing = Struct.new(:name, :definition)
Def = Struct.new(:name)
unit = Thing.new('D1_NEP', Def.new('D1_NEP'))
named = ->(n) { { entity: (e = Thing.new(n, Def.new(n))), chain: [unit, e] } }
check('a part is judged by its own name, not by that of the door', AISketchBridge.name_of_its_own(named['D1_NEP_Frame']) !~ AISketchBridge::MOLDING_NAME_RE)
check('  and a real casing is still found', AISketchBridge.name_of_its_own(named['D1_NEP_Casing']) =~ AISketchBridge::MOLDING_NAME_RE)

posts = [box(0, 'T1_Post', 'S-BEAM', [0, 0, 160], [50, 50, 900]), box(1, 'T1_Chord_Bottom', 'S-BEAM', [-900, 0, 0], [900, 50, 150])]
check('the post of a truss is judged as a member, not as a column', AISketchBridge.contact_rows(posts).none? { |r| r[1].zero? && r[3] > 100 })

winder = prism(1, 'ST1_Tread_14', 'A-STAIR', [[0, 0], [30, 0], [30, 900], [0, 900]], 0, 100)
tip = [[0, 0], [900, 0], [900, 250]]
winder[:faces] = [[0, -1], [30, 1]].map { |z, n| { n: [0.0, 0.0, n.to_f], tris: [tip.map { |x, y| [x.to_f, y.to_f, z.to_f] }] } } +
                 tip.each_with_index.map do |a, k|
                   b = tip[(k + 1) % 3]
                   long = Math.hypot(b[0] - a[0], b[1] - a[1])
                   q = [[*a, 0], [*b, 0], [*b, 30], [*a, 30]].map { |v| v.map(&:to_f) }
                   { n: [(b[1] - a[1]) / long, (a[0] - b[0]) / long, 0.0], tris: [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] }
                 end
check('a long triangular tread is no bar', J.bar_axis(winder).nil?)
check('  but a flat strip of the same length is', !J.bar_axis(box(0, 'x', 'y', [0, 0, 0], [900, 250, 30])).nil?)

# A gap is as wide as the way straight across it, and it is told against the part that comes first.
k = Math.sqrt(3) / 2
leaning = [{ n: [k, 0.0, -0.5], tris: [[[-100.0, -100.0, -100 / Math.tan(Math::PI / 6)], [100.0, -100.0, 100 / Math.tan(Math::PI / 6)], [0.0, 300.0, 0.0]]] }]
ray = J.caster([0.0, 0.0, 1.0], leaning)
check('3.5 mm along the bar to a steep face is 1.75 mm across: it meets', ray.call([0.0, 0.0, -3.5]) == 0.0)
check('  but 4.5 mm is 2.25 mm across: open', (ray.call([0.0, 0.0, -4.5]) - 4.5).abs < 1e-6)
strut = box(0, 'Strut', 'S-BEAM', [0, 0, 0], [50, 50, 1000])
stepped = lambda do |n, name, low, high|
  a, b = [low, high].map { |lo, hi| box(n, name, 'S-BEAM', lo, hi) }
  a.merge(lo: a[:lo].zip(b[:lo]).map(&:min), hi: a[:hi].zip(b[:hi]).map(&:max), faces: a[:faces] + b[:faces])
end
over = [stepped[1, 'Near', [[-200, -10, 1000], [10, 60, 1030]], [[10, -10, 1010], [40, 60, 1030]]],
        stepped[2, 'Behind', [[40, -10, 1000], [200, 60, 1090]], [[-200, -10, 1040], [40, 60, 1090]]]]
row = rows(J.run([strut, *over]), 'bar_end_open').find { |r| r[:i].zero? }
check('an open end names the nearest part ahead, not the one behind it', row && row[:other] == 1 && (row[:distance_mm] - 10).abs < 0.01)

# Pairs that a plane parts are not sent to the solid test.
load File.expand_path('../ai_sketch_bridge/clashes.rb', __dir__)
shape = lambda do |s|
  { points: J.vertices(s), normals: s[:faces].map { |f| f[:n] } }
end
slope = prism(1, 'x', 'y', [[0, 0], [1000, 1000], [0, 1000]], 0, 100)
under = prism(0, 'x', 'y', [[0, 0], [1000, 0], [1000, 1000]], 0, 100)
check('two wedges that share a slope are parted', AISketchBridge.parted?(shape[slope], shape[under], 1.0))
deeper = prism(0, 'x', 'y', [[0, 20], [1000, 0], [1000, 1020]], 0, 100)
check('two wedges that run into each other are not', !AISketchBridge.parted?(shape[slope], shape[deeper], 1.0))

puts 'joint checks: OK'
