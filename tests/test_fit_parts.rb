# Fitting the end of a part to its neighbour, without SketchUp: ruby tests/test_fit_parts.rb
require_relative '../ai_sketch_bridge/fit_parts'
F = AISketchBridge::FitParts
$stdout.sync = true

def check(label, ok)
  raise "FAILED: #{label}" unless ok

  puts "ok   #{label}"
end

def raises(label, pattern)
  yield
rescue ArgumentError => e
  check(label, e.message =~ pattern)
else
  raise "FAILED: #{label} (nothing raised)"
end

# Ear clipping, enough for the small outlines here.
def triangles(ring)
  a2 = ->(r) { r.each_with_index.sum { |p, i| q = r[(i + 1) % r.size]; p[0] * q[1] - q[0] * p[1] } }
  t = ->(a, b, c) { (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]) }
  ids = (0...ring.size).to_a
  ids.reverse! if a2[ring].negative?
  out = []
  while ids.size > 3
    k = ids.each_index.find do |i|
      a, b, c = [ids[i - 1], ids[i], ids[(i + 1) % ids.size]].map { |j| ring[j] }
      t[a, b, c] > 1e-9 && (ids - [ids[i - 1], ids[i], ids[(i + 1) % ids.size]]).none? { |j| p = ring[j]; [t[a, b, p], t[b, c, p], t[c, a, p]].all? { |x| x >= -1e-9 } }
    end
    k ||= 0
    out << [ids[k - 1], ids[k], ids[(k + 1) % ids.size]]
    ids.delete_at(k)
  end
  out << ids
end

# A solid from an outline [x, z] between y0 and y1; holes only as loops of the two flat faces.
def prism(outline, y0, y1, holes = [])
  area = outline.each_with_index.sum { |a, k| b = outline[(k + 1) % outline.size]; a[0] * b[1] - b[0] * a[1] }
  pts = area.negative? ? outline.reverse : outline
  at = ->(p, y) { [p[0].to_f, y.to_f, p[1].to_f] }
  wall = lambda do |ring|
    ring.each_with_index.map do |a, k|
      b = ring[(k + 1) % ring.size]
      l = Math.hypot(b[0] - a[0], b[1] - a[1])
      quad = [at[a, y0], at[b, y0], at[b, y1], at[a, y1]]
      { n: [(b[1] - a[1]) / l, 0.0, -(b[0] - a[0]) / l], loops: [quad], tris: [[quad[0], quad[1], quad[2]], [quad[0], quad[2], quad[3]]] }
    end
  end
  tris = triangles(pts)
  caps = [[y0, -1.0], [y1, 1.0]].map { |y, n| { n: [0.0, n, 0.0], loops: [pts, *holes].map { |r| r.map { |p| at[p, y] } }, tris: tris.map { |t| t.map { |i| at[pts[i], y] } } } }
  wall[pts] + holes.flat_map { |h| wall[h.reverse] } + caps
end

# Every edge must be shared by two faces that have the same corners there: SketchUp does not split an edge at a
# corner of the face beside it. Side faces must stay flat.
def closed?(faces)
  points = []
  id = ->(p) { points.index { |q| (0..2).all? { |k| (q[k] - p[k]).abs < 0.012 } } || (points << p; points.size - 1) }
  count = Hash.new(0)
  faces.each do |f|
    f[:loops].each do |l|
      ring = l.map(&id)
      ring.each_with_index { |a, i| b = ring[(i + 1) % ring.size]; count[[a, b].sort] += 1 unless a == b }
    end
  end
  flat = faces.reject { |f| f[:end] }.all? do |f|
    low, high = f[:loops][0].map { |p| F.dot(p, f[:n]) }.minmax
    high - low < 0.02
  end
  flat && count.values.all?(&:even?)
end

def tops(faces, dir = 2)
  faces.select { |f| f[:end] }.flat_map { |f| f[:loops].flatten(1).map { |p| p[dir] } }
end

UP = [0.0, 0.0, 1.0].freeze
RIGHT = [1.0, 0.0, 0.0].freeze

# 1. A truss member under a sloped chord (1 in 2): cut when too long, lengthened when too short.
chord = prism([[0, 1000], [2000, 2000], [2000, 2100], [0, 1100]], 0, 50)
[1530, 1300].each do |top|
  got = F.fit(prism([[980, 0], [1030, 0], [1030, top], [980, top]], 0, 50), UP, chord)
  check("a member ending at #{top} is brought to the slope", tops(got[:faces]).minmax.map { |v| v.round(3) } == [1490.0, 1515.0])
  check('  and stays closed', closed?(got[:faces]) && got[:faces].size == 6 + (got[:faces].count { |f| f[:end] } - 1))
end
got = F.fit(prism([[980, 0], [1030, 0], [1030, 1530], [980, 1530]], 0, 50), UP, chord, gap: 3)
check('a gap is left when asked for', tops(got[:faces]).min.round(3) == 1487.0 && got[:cut_mm].round == 43)

# 2. A transom to an arch: the end follows the curve.
arc = (0..45).map { |k| t = (20 + k) * Math::PI / 180; [Math.cos(t), Math.sin(t)] }
arch = prism(arc.map { |c, s| [800 * c, 800 * s] } + arc.reverse.map { |c, s| [860 * c, 860 * s] }, 0, 80)
got = F.fit(prism([[0, 500], [600, 500], [600, 560], [0, 560]], 10, 40), RIGHT, arch, start: 150)
ends = got[:faces].select { |f| f[:end] }.flat_map { |f| f[:loops].flatten(1) }
check('a transom end lies on the arch', ends.all? { |x, _, z| (Math.hypot(x, z) - 800).abs < 0.05 } && ends.size > 8)
check('  and stays closed', closed?(got[:faces]))

# 3. A square bar against a round tube standing across it.
tube_ring = (0...24).map { |k| t = k * Math::PI / 12; [500 + 40 * Math.cos(t), 540 + 40 * Math.sin(t)] }
got = F.fit(prism([[485, 0], [515, 0], [515, 480], [485, 480]], 0, 30), UP, prism(tube_ring, -100, 100))
check('a bar is coped to a round tube', closed?(got[:faces]) && tops(got[:faces]).min.round(1) == 500.0 && tops(got[:faces]).max.between?(502, 504))
raises('a bar wider than the tube is refused with the share that meets it', /Only 6\d% .*to_ids/) do
  F.fit(prism([[440, 0], [560, 0], [560, 480], [440, 480]], 0, 30), UP, prism(tube_ring, -100, 100))
end

# 4. Two chords meeting over one member: the end gets a crease.
left = prism([[0, 1000], [1000, 1500], [1000, 1600], [0, 1100]], 0, 50)
right = prism([[1000, 1500], [2000, 1000], [2000, 1100], [1000, 1600]], 0, 50)
got = F.fit(prism([[970, 0], [1030, 0], [1030, 1400], [970, 1400]], 0, 50), UP, left + right)
check('a member under the ridge meets both chords', closed?(got[:faces]) && tops(got[:faces]).minmax.map { |v| v.round(2) } == [1485.0, 1500.0])

# 5. A wall with a window under a flight that covers half of its length.
flight = prism([[2000, 1500], [4000, 2500], [4000, 2700], [2000, 1700]], -500, 500)
wall = prism([[0, 0], [4000, 0], [4000, 3000], [0, 3000]], 0, 100, [[[500, 900], [1100, 900], [1100, 2100], [500, 2100]]])
raises('a wall longer than the flight needs partial', /runs past/) { F.fit(wall, UP, flight) }
got = F.fit(wall, UP, flight, partial: true)
check('the wall keeps its height beside the flight and follows its underside', closed?(got[:faces]) && tops(got[:faces]).minmax.map { |v| v.round(2) } == [1500.0, 3000.0])
check('  and says how much was cut', got[:cut_mm].round == 1500 && got[:added_mm].zero? && (got[:covered] - 0.5).abs < 0.001)
sill = prism([[0, 0], [4000, 0], [4000, 3000], [0, 3000]], 0, 100, [[[2500, 900], [3100, 900], [3100, 2100], [2500, 2100]]])
raises('a cut through a window is refused', /into an opening/) { F.fit(sill, UP, flight, partial: true) }
low = prism([[0, -100], [4000, 1500], [4000, 1700], [0, 100]], -500, 500)
raises('a flight that reaches the foot of the wall is refused', /far end|Nothing would|past the far end/) { F.fit(prism([[0, 0], [4000, 0], [4000, 3000], [0, 3000]], 0, 100), UP, low, partial: true) }

# 6. A stepped wall top under one slope: the step goes away.
stepped = prism([[2100, 0], [3900, 0], [3900, 1400], [3000, 1400], [3000, 1200], [2100, 1200]], 0, 100)
got = F.fit(stepped, UP, flight)
check('a stepped top becomes one slope', closed?(got[:faces]) && tops(got[:faces]).minmax.map { |v| v.round(1) } == [1550.0, 2450.0])

# 7. The underside of steps: upright faces between the levels.
steps = (0..3).flat_map { |k| prism([[k * 300, 1000 + k * 170], [(k + 1) * 300, 1000 + k * 170], [(k + 1) * 300, 1040 + k * 170], [k * 300, 1040 + k * 170]], 0, 900) }
got = F.fit(prism([[50, 0], [1150, 0], [1150, 900], [50, 900]], 400, 500), UP, steps)
check('a wall under loose treads follows every step', closed?(got[:faces]) && tops(got[:faces]).map { |v| v.round(2) }.uniq.sort == [1000.0, 1170.0, 1340.0, 1510.0])
check('  and the upright faces look to the lower side', (up = got[:faces].select { |f| f[:end] && f[:from].nil? }).size >= 3 && up.all? { |f| f[:n].map { |v| v.round(6) } == [-1.0, 0.0, 0.0] })

# 7b. Corners within a hair of each other: the new end must still close (seen in SketchUp at an arched frame).
dice = Random.new(7)
round_arch = lambda do |r, n, y0, y1|
  bow = (0..n).map { |i| t = Math::PI * i / n; [r - r * Math.cos(t), 1000 + r * Math.sin(t)] }
  [prism([[-100, 1000], *bow, [2 * r + 100, 1000], [2 * r + 100, 1200 + r], [-100, 1200 + r]], y0, y1), bow]
end
all = (0...60).all? do |k|
  r = 500 + dice.rand(900.0)
  frame, bow = round_arch[r, 8 + dice.rand(30), 28 + (k.odd? ? dice.rand * 0.08 : -dice.rand(8.0)), 110]
  top = [bow[1 + dice.rand(bow.size / 2 - 2)][1] + (dice.rand - 0.5) * 0.4, 1050.0].max
  half = [Math.sqrt([r * r - (top - 1000)**2, 0].max) - 40, 100].max
  next true if (top - 1000)**2 + (half + 5)**2 > r * r

  got = F.fit(prism([[r - half, top - 45], [r + half, top - 45], [r + half, top], [r - half, top]], 28, 52), k % 3 == 0 ? [-1.0, 0.0, 0.0] : RIGHT, frame)
  closed?(got[:faces]) && got[:finest] >= 1
end
check('ends close when corners nearly meet and when a hair of the end is bare, with no face too fine for SketchUp', all)

# 8. A part turned in space gives the same answer.
turn = lambda do |p|
  c = Math.cos(0.7); s = Math.sin(0.7)
  x, y, z = p
  x, y = x * c - y * s, x * s + y * c
  [x, y * c - z * s, y * s + z * c]
end
spin = ->(list) { list.map { |f| { n: turn[f[:n]], loops: f[:loops].map { |l| l.map(&turn) }, tris: f[:tris].map { |t| t.map(&turn) } } } }
got = F.fit(spin[prism([[980, 0], [1030, 0], [1030, 1530], [980, 1530]], 0, 50)], turn[UP], spin[chord])
check('a turned member is cut the same', closed?(got[:faces]) && (got[:cut_mm] - 40).abs < 0.01)
raises('nothing ahead is said', /Nothing of the other part/) { F.fit(prism([[5000, 0], [5050, 0], [5050, 900], [5000, 900]], 0, 50), UP, chord) }
puts 'fit parts: OK'
