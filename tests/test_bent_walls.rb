# Walls that turn corners: each straight stretch takes doors and windows, and the wall stays closed. Without SketchUp:
# ruby tests/test_bent_walls.rb
require_relative '../ai_sketch_bridge/wall_openings'
require_relative '../ai_sketch_bridge/bent_walls'
module AISketchBridge
  # From curves.rb, for the arcs of openings.
  def self.expand_bulges(points, closed:, tolerance:, label:)
    out = points.zip(points.rotate).flat_map do |(x, y, bulge), (x2, y2, _)|
      next [[x, y]] unless bulge

      # Half circles are enough here.
      c = [(x + x2) / 2.0, (y + y2) / 2.0]
      start = Math.atan2(y - c[1], x - c[0])
      r = Math.hypot(x - c[0], y - c[1])
      (0...12).map { |i| a = start + (bulge.negative? ? -1 : 1) * Math::PI * i / 12; [c[0] + r * Math.cos(a), c[1] + r * Math.sin(a)] }
    end
    [out, []]
  end
end
W = AISketchBridge::WallOpenings
B = AISketchBridge::BentWalls

$checks = 0
def check(label, ok, detail = nil)
  raise "FAILED: #{label} #{detail.inspect}" unless ok

  $checks += 1
  puts "ok - #{label}"
end

def newell(ring)
  n = ring.zip(ring.rotate).each_with_object([0.0, 0.0, 0.0]) { |(a, b), s| 3.times { |i| j, k = (i + 1) % 3, (i + 2) % 3; s[i] += (a[j] - b[j]) * (a[k] + b[k]) } }
  l = Math.sqrt(n.sum { |c| c * c })
  n.map { |c| c / l }
end

# The body over an outline (counter-clockwise, holes clockwise) from z0 to z1.
def prism(outline, holes, z0, z1)
  sides = [outline, *holes].flat_map do |r|
    r.zip(r.rotate).map { |a, b| [[*a, z0], [*b, z0], [*b, z1], [*a, z1]].then { |q| { ring: q, holes: [], normal: newell(q) } } }
  end
  up = ->(r, z) { r.map { |p| [*p, z] } }
  sides + [{ ring: up[outline, z1], holes: holes.map { |h| up[h, z1] }, normal: [0.0, 0.0, 1.0] }, { ring: up[outline, z0].reverse, holes: holes.map { |h| up[h, z0] }, normal: [0.0, 0.0, -1.0] }]
end

# Closed: every edge runs once in each direction, all faces turned outwards.
def open_edges(faces)
  spot = ->(p) { p.map { |c| (c * 2).round } }
  edges = faces.flat_map do |f|
    out = [f[:ring], *f[:holes]].each_with_index.map do |r, i|
      turned = newell(r).zip(f[:normal]).sum { |a, b| a * b }.positive?
      turned == i.zero? ? r : r.reverse
    end
    out.flat_map { |r| r.zip(r.rotate).map { |a, b| [spot[a], spot[b]] } }
  end
  tally = edges.tally
  edges.reject { |a, b| tally[[a, b]] == 1 && tally[[b, a]] == 1 }
end

def volume(faces)
  faces.sum do |f|
    [f[:ring], *f[:holes]].each_with_index.sum do |r, i|
      r = r.reverse if newell(r).zip(f[:normal]).sum { |a, b| a * b }.positive? != i.zero?
      (1...r.size - 1).sum { |k| a, b, c = r[0], r[k], r[k + 1]; (a[0] * (b[1] * c[2] - b[2] * c[1]) + a[1] * (b[2] * c[0] - b[0] * c[2]) + a[2] * (b[0] * c[1] - b[1] * c[0])) / 6.0 }
    end
  end
end

def drawn(faces, plan) = faces.each_with_index.reject { |_, i| plan[:remove].include?(i) }.map(&:first) + plan[:add].map { |f| f.slice(:ring, :holes, :normal) }

# One change on one stretch: closed, the volume less by what was cut, and read again as asked.
def change(label, faces, pick, cut)
  part = B.stretches(faces).find(&pick) || raise("no stretch: #{label}")
  before = part[:state][:openings]
  list = W.number(yield(part, before))
  after = drawn(faces, B.cut(faces, part, list))
  check("#{label}: closed", open_edges(after).empty?, open_edges(after).first(6).map { |e| e.map { |p| p.map { |c| c / 2.0 } } })
  check("  #{label}: as much taken out as the openings are", (volume(faces) - volume(after) - cut).abs < 1000, [volume(faces) - volume(after), cut])
  again = B.stretches(after).find(&pick)
  rows = ->(l) { W.rows(l).map { |r| r.reject { |k, _| k == 'id' } } }
  check("  #{label}: read again", rows[again[:state][:openings]] == rows[list], [rows[again[:state][:openings]], rows[list]])
  after
end

# An L: 5000 along x, 4000 along y, 200 thick, the corner at the far end.
ell = prism([[0, 0], [5000, 0], [5000, 4000], [4800, 4000], [4800, 200], [0, 200]], [], 100, 3100)
check('the test body itself is closed', open_edges(ell).empty? && (volume(ell) - (5000 * 200 + 3800 * 200) * 3000.0).abs < 1)
list = B.stretches(ell)
check('a wall with a corner has two stretches, up to the inner corner', list.map { |s| [s[:length], s[:height], s[:thickness]].map(&:round) }.sort == [[3800, 3000, 200], [4800, 3000, 200]], list.map { |s| s[:length] })
x = ->(s) { s[:along][0] > 0.9 }
y = ->(s) { s[:along][1] > 0.9 }
check('the front of each is the side it has in a straight wall', list.find(&x)[:origin] == [0, 0, 100] && list.find(&y)[:origin] == [5000, 200, 100], list.map { |s| s[:origin] })
check('the order follows the place, whatever the order of the faces', B.stretches(ell.reverse).map { |s| s[:origin] } == list.map { |s| s[:origin] })
new = ->(from, w, h, sill = 0) { W.fresh(from, w, h, sill, 0.0) }
one = change('a door in the long side', ell, x, 900 * 2200 * 200.0) { |_, o| o + [new[1000.0, 900, 2200]] }
two = change('then a window in the short side', one, y, 1200 * 1400 * 200.0) { |_, o| o + [new[300.0, 1200, 1400, 900]] }
three = change('a second door beside the first', two, x, 800 * 2100 * 200.0) { |_, o| o + [new[3950.0, 800, 2100]] }
moved = change('the first door made wider and moved', three, x, 200 * 2200 * 200.0) { |_, o| [new[500.0, 1100, 2200], o[1]] }
window = change('a door that becomes a window gets its wall back', moved, x, -(1100 * 900 * 200.0)) { |_, o| [new[500.0, 1100, 1300, 900], o[1]] }
bare = change('both gone', window, x, -(1100 * 1300 + 800 * 2100) * 200.0) { |_, _o| [] }
bare = change('and the window of the short side', bare, y, -(1200 * 1400 * 200.0)) { |_, _o| [] }
check('the wall is as it was drawn', bare.size == ell.size && (volume(bare) - volume(ell)).abs < 1, [bare.size, ell.size])
arch = B.stretches(ell).find(&y).then { |s| W.reshape(new[1000.0, 1000, 2400], 'half_round', 0.0).then { |o| [drawn(ell, B.cut(ell, s, W.number([o]))), o] } }
check('an arched door: closed, every side looks into it', open_edges(arch[0]).empty? && volume(arch[0]) < volume(ell))

# A T: a wall runs into the back of another. A ring: four walls round a room, the underside has a hole.
tee = prism([[0, 0], [6000, 0], [6000, 200], [3100, 200], [3100, 3000], [2900, 3000], [2900, 200], [0, 200]], [], 0, 3000)
check('a wall with a branch has a stretch on either side of it and the branch itself', B.stretches(tee).map { |s| [s[:origin][0], s[:length]].map(&:round) }.sort == [[0, 2900], [3100, 2800], [3100, 2900]], B.stretches(tee).map { |s| [s[:origin], s[:length]] })
left = ->(s) { s[:along][0] > 0.9 && s[:origin][0] < 1 }
right = ->(s) { s[:along][0] > 0.9 && s[:origin][0] > 1 }
t1 = change('a door left of the branch', tee, left, 900 * 2200 * 200.0) { |_, o| o + [new[1000.0, 900, 2200]] }
t2 = change('and one right of it', t1, right, 900 * 2200 * 200.0) { |_, o| o + [new[1000.0, 900, 2200]] }
change('the left one away, the right one stays', t2, left, -900 * 2200 * 200.0) { |_, _o| [] }
room = prism([[0, 0], [5000, 0], [5000, 4000], [0, 4000]], [[[200, 200], [200, 3800], [4800, 3800], [4800, 200]]], 0, 3000)
check('walls round a room: four stretches', open_edges(room).empty? && B.stretches(room).size == 4)
south = ->(s) { s[:along][0] > 0.9 && s[:origin][1] < 1 }
north = ->(s) { s[:along][0] > 0.9 && s[:origin][1] > 1 }
under = ->(f) { f[:normal][2] < -0.9 && f[:ring][0][2].abs < 1 }
r1 = change('a door opens the ring', room, south, 900 * 2200 * 200.0) { |_, o| o + [new[1000.0, 900, 2200]] }
check('  its underside is one piece without a hole', r1.select(&under).map { |f| f[:holes].size } == [0])
r2 = change('a second one cuts it in two', r1, north, 900 * 2200 * 200.0) { |_, o| o + [new[2000.0, 900, 2200]] }
check('  two undersides', r2.count(&under) == 2)
r3 = change('the first filled again', r2, south, -900 * 2200 * 200.0) { |_, _o| [] }
r4 = change('and the second: a ring again', r3, north, -900 * 2200 * 200.0) { |_, _o| [] }
check('  with its hole', r4.select(&under).map { |f| f[:holes].size } == [1])

# Turned by 30 degrees, and a corner of 135 degrees.
turn = ->(pts, deg) { a = deg * Math::PI / 180; pts.map { |px, py| [px * Math.cos(a) - py * Math.sin(a) + 12_345.6, px * Math.sin(a) + py * Math.cos(a) - 777.7] } }
skew = prism(turn[[[0, 0], [5000, 0], [5000, 4000], [4800, 4000], [4800, 200], [0, 200]], 30], [], 0, 3000)
change('a wall at any angle', skew, ->(s) { s[:length] > 4000 }, 900 * 2200 * 200.0) { |_, o| o + [new[1000.0, 900, 2200]] }
d = 200 * Math.tan(Math::PI / 8)
k = Math.sqrt(0.5)
bent = prism([[0, 0], [4000, 0], [4000 + 3000 * k, 3000 * k], [4000 + 3000 * k - 200 * k, 3000 * k + 200 * k], [4000 - d, 200], [0, 200]], [], 0, 3000)
slant = B.stretches(bent).map { |s| s[:length].round }.sort
check('a corner that is not square: up to where both faces run along', slant == [(3000 - d).round, (4000 - d).round], slant)
change('a door in the slanting side', bent, ->(s) { s[:along][1] > 0.5 }, 900 * 2200 * 200.0) { |_, o| o + [new[1000.0, 900, 2200]] }

# A corner in the middle of an edge, where a face beside it ends, stays.
split = ell.map do |f|
  next f unless f[:normal][1] < -0.9

  f.merge(ring: [[0, 0, 100], [5000, 0, 100], [5000, 0, 3100], [2500, 0, 3100], [0, 0, 3100]])
end
part = B.stretches(split).find(&x)
added = B.cut(split, part, W.number([new[1000.0, 900, 2200]]))[:add]
check('a corner of a neighbour on a straight edge is kept', added[0][:ring].any? { |p| p == [2500, 0, 3100] }, added[0][:ring])

# What one face has and the other has not.
step = prism([[0, 0], [5000, 0], [5000, 4000], [4800, 4000], [4800, 200], [0, 200]], [], 0, 3000)
niche = step.map { |f| f[:normal][1] < -0.9 ? f.merge(holes: [[[2000, 0, 800], [2000, 0, 1600], [2600, 0, 1600], [2600, 0, 800]]]) : f }
part = B.stretches(niche).find(&x)
check('a niche is no opening, but in the way', part[:state][:openings].empty? && part[:blocked].size == 1)
begin
  B.cut(niche, part, W.number([new[2100.0, 900, 2200]]))
  raise 'FAILED: a door through a niche'
rescue ArgumentError => e
  check('a door through a niche is refused', e.message.include?('niche'))
end
plan = B.cut(niche, part, W.number([new[500.0, 900, 2200]]))
check('beside it there is room, and the niche stays', plan[:add][0][:holes].size == 1)

check('a low kerb, a cabinet and a short pier are no walls', [prism([[0, 0], [5000, 0], [5000, 4000], [4800, 4000], [4800, 200], [0, 200]], [], 0, 400),
  prism([[0, 0], [900, 0], [900, 900], [0, 900]], [], 0, 2000), prism([[0, 0], [300, 0], [300, 300], [200, 300], [200, 100], [0, 100]], [], 0, 3000)].all? { |f| B.stretches(f).empty? })
puts "#{$checks} checks passed"
