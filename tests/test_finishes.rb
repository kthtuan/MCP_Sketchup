# Floors, tiles, ceilings and cladding from the walls of a plan, without SketchUp: ruby tests/test_finishes.rb
require_relative '../ai_sketch_bridge/finishes'
F = AISketchBridge::FinishPlan
$checks = 0

def check(label, got = nil)
  raise "FAILED: #{label} #{got}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, *match)
  yield
  raise "FAILED: #{label} was accepted"
rescue ArgumentError => e
  match.each { |m| raise "FAILED: #{label}: #{e.message}" unless e.message.match?(m) }
  $checks += 1
  puts "ok - #{label}"
end

def solid(id, type, x0, x1, y0, y1, z0, z1, openings = [], more = {})
  { id: id, type: type, box: [x0, y0, z0, x1, y1, z1].map(&:to_f), openings: openings }.merge(more)
end

# The box a piece fills in the plan.
def box(p)
  u, v = p[:outer].transpose.map(&:max)
  size = { 'XY' => [u, v, p[:depth]], 'XZ' => [u, p[:depth], v], 'YZ' => [p[:depth], u, v] }[p[:plane]]
  p[:at] + p[:at].zip(size).map(&:sum)
end

def overlap(a, b)
  (0..2).map { |k| [[a[k + 3], b[k + 3]].min - [a[k], b[k]].max, 0].max }.reduce(:*)
end

# Two rooms side by side, 6000 x 4000 outside, walls of 200, 100 between them with a door of 800. A column stands in a
# corner of the right room, a beam of 200 x 300 hangs over it.
WALLS = [solid('W1', 'wall', 0, 6000, 0, 200, 0, 3000, [[4000, 5000, 900, 2100]]), solid('W2', 'wall', 0, 6000, 3800, 4000, 0, 3000),
         solid('W3', 'wall', 0, 200, 200, 3800, 0, 3000), solid('W4', 'wall', 5800, 6000, 200, 3800, 0, 3000), solid('W5', 'wall', 3000, 3100, 200, 3800, 0, 3000, [[1000, 1800, 0, 2100]])].freeze
FRAME = WALLS + [solid('C1', 'column', 5600, 5800, 3600, 3800, 0, 3000), solid('B1', 'beam', 3100, 5800, 1000, 1200, 2700, 3000), solid('S1', 'slab', 0, 6000, 0, 4000, -120, 0)]
FLOORS = { 'LVL-01' => 0.0 }.freeze
TILE = { 'thick_mm' => 10, 'kind' => 'tile' }.freeze

def run(rooms, faces = [], solids = FRAME)
  F.read(rooms, faces, solids, FLOORS)
end

left = run([{ 'id' => 'A', 'at_mm' => [1500, 2000], 'floor' => TILE.merge('thick_mm' => 50) }])
names = ->(r) { r[:pieces].map { |p| p[:name] } }
by = ->(r, n) { r[:pieces].find { |p| p[:name] == n } }
check('a floor fills the room from wall to wall and runs through its door', names.(left)) { names.(left) == %w[A_FLOOR A_SILL1] && box(by.(left, 'A_FLOOR')) == [200, 200, 0, 3000, 3800, 50] && box(by.(left, 'A_SILL1')) == [3000, 1200, 0, 3100, 2000, 50] }
check('areas are measured') { left[:rooms] == [{ 'id' => 'A', 'storey' => 'LVL-01', 'room_m2' => 10.08, 'floor_m2' => 10.16 }] }
check('the tag says what it is made of') { by.(left, 'A_FLOOR')[:tag] == 'm_ceramic' }

# A flight 900 wide that starts on the slab at y 2000 and climbs to y 3800: its foot goes 50 down, its underside leaves the floor at 2100.
foot = [[[200, 2000, 0], [200, 2000, 300]], [[1100, 2000, 0], [1100, 2000, 300]], [[200, 2000, 0], [200, 2200, 100]], [[1100, 2000, 0], [1100, 2200, 100]]]
over = [[[200, 2200, 50], [200, 2200, 200]], [[1100, 3000, 50], [1100, 3000, 200]]]
stair = F.read([{ 'id' => 'A', 'at_mm' => [1500, 2000], 'floor' => TILE.merge('thick_mm' => 50) }], [], FRAME, FLOORS, [], [foot, over])
check('a floor stops at the foot of a stair and runs under the rest of it', by.(stair, 'A_FLOOR')) { by.(stair, 'A_FLOOR')[:area] == 2800 * 3600 - 900 * 100 }

head = run([{ 'id' => 'A', 'at_mm' => [1500, 2000], 'floor' => TILE }], [], WALLS + [solid('S1', 'slab', 0, 6000, 0, 4000, -120, 0, [], rings: [[[0, 0], [6000, 0], [6000, 4000], [0, 4000]], [[1000, 1000], [1000, 1400], [1200, 1400], [1200, 1000]]]), solid('C0', 'column', 1000, 1200, 1000, 1400, -3000, 0)])
check('the floor covers the head of a column that ends in the slab') { by.(head, 'A_FLOOR')[:area] == 2800 * 3600 && by.(head, 'A_FLOOR')[:holes].empty? }

both = run([{ 'id' => 'A', 'at_mm' => [1500, 2000], 'floor' => TILE }, { 'id' => 'B', 'at_mm' => [4500, 2000], 'floor' => TILE }])
check('a door gets one threshold, not two', names.(both)) { names.(both) == %w[A_FLOOR A_SILL1 B_FLOOR] }
check('a column is left out of the floor') { by.(both, 'B_FLOOR')[:outer].size == 6 && by.(both, 'B_FLOOR')[:area] == 2700 * 3600 - 200 * 200 }

wet = run([{ 'id' => 'B', 'at_mm' => [4500, 2000], 'floor' => TILE, 'walls' => TILE.merge('height_mm' => 2400), 'ceiling' => { 'thick_mm' => 10, 'height_mm' => 2600, 'kind' => 'gypsum' } }])
panels = wet[:pieces].select { |p| p[:layer] == 'walls' }
check('one panel per stretch of wall, two on the column', names.(wet)) { panels.size == 6 }
boxes = panels.map { |p| box(p) }
check('tiles start on the floor and end at their height') { panels.all? { |p| b = box(p); b[2] == 10 && b[5] == 2410 } }
check('nothing overlaps anything') { boxes.combination(2).all? { |a, b| overlap(a, b).zero? } && (boxes + [box(by.(wet, 'B_CEILING'))]).combination(2).all? { |a, b| overlap(a, b).zero? } && boxes.none? { |b| FRAME.any? { |s| overlap(b, s[:box]).positive? } } }
check('the window is left open') { panels.map { |p| p[:holes].size }.sum == 1 }
check('the door reaches the floor') { panels.count { |p| p[:outer].size == 8 } == 1 }
# Walls 2700 + 3600 + 2700 + 3600 around, less the corners where panels meet: 5 turns into the room, one out of it.
lengths = panels.sum { |p| p[:outer].transpose[0].max }
check('corners are closed once', lengths) { lengths == 2 * (2700 + 3600) - 5 * 10 + 10 }

high = run([{ 'id' => 'B', 'at_mm' => [4500, 2000], 'walls' => TILE }])
check('without a height tiles go up to the beam and beside it to the top') do
  east = high[:pieces].find { |p| p[:plane] == 'YZ' && p[:at][0] == 5790 }
  east[:outer].size == 8 && box(east)[5] == 3000 && east[:outer].include?([790.0, 2700.0])
end
low = run([{ 'id' => 'B', 'at_mm' => [4500, 2000], 'ceiling' => { 'thick_mm' => 10, 'height_mm' => 2695, 'kind' => 'gypsum' } }])
check('a ceiling that runs into a beam is said') { low[:notes].size == 1 && low[:notes][0].include?('B1') }

hole = [solid('S1', 'slab', 0, 6000, 0, 4000, -120, 0, [], rings: [[[0, 0], [6000, 0], [6000, 4000], [0, 4000]], [[500, 500], [500, 1500], [1500, 1500], [1500, 500]]])]
stair = run([{ 'id' => 'A', 'at_mm' => [2500, 3000], 'floor' => TILE }], [], WALLS + hole)
check('a stair hole of the slab stays open') { by.(stair, 'A_FLOOR')[:holes].size == 1 && by.(stair, 'A_FLOOR')[:area] == 2800 * 3600 - 1_000_000 }
sunk = [solid('S1', 'slab', 0, 3050, 0, 4000, -120, 0), solid('S2', 'slab', 3050, 6000, 0, 4000, -170, -50)]
check('a lowered slab takes its floor down with it') { by.(run([{ 'id' => 'B', 'at_mm' => [4500, 2000], 'floor' => TILE.merge('threshold' => false) }], [], WALLS + sunk), 'B_FLOOR')[:at][2] == -50 }

open_wall = WALLS.reject { |w| w[:id] == 'W4' }
refused('a room without a wall on one side', /not closed/, /points_mm/) { run([{ 'id' => 'B', 'at_mm' => [4500, 2000], 'floor' => TILE }], [], open_wall) }
drawn = run([{ 'id' => 'B', 'points_mm' => [[3000, 100], [6000, 100], [6000, 3900], [3000, 3900]], 'floor' => TILE, 'walls' => TILE }], [], open_wall)
check('its outline can be given, walls inside it are left out') { by.(drawn, 'B_FLOOR')[:area] == 2900 * 3600 && drawn[:pieces].count { |p| p[:layer] == 'walls' } == 3 }
refused('a point in a wall is named', /W5/) { run([{ 'id' => 'A', 'at_mm' => [3050, 500], 'floor' => TILE }]) }
refused('all problems come back together', /A: .*thick_mm/, /B: kind/) { run([{ 'id' => 'A', 'at_mm' => [1500, 2000], 'floor' => { 'kind' => 'tile' } }, { 'id' => 'B', 'at_mm' => [4500, 2000], 'floor' => { 'thick_mm' => 10, 'kind' => 'gold' } }]) }

clad = run([], [{ 'id' => 'ST', 'wall' => 'W1', 'side' => 'front', 'thick_mm' => 20, 'kind' => 'stone', 'from_mm' => -20, 'height_mm' => 1200 }])
piece = by.(clad, 'ST')
check('stone lies outside the wall, round the corner, with the window cut out') { box(piece) == [-20, -20, 0, 6000, 0, 1200] && piece[:outer].size == 8 && piece[:tag] == 'm_stone' }
refused('the end of a wall is no face', /is an end/) { run([], [{ 'id' => 'ST', 'wall' => 'W1', 'side' => 'left', 'thick_mm' => 20, 'kind' => 'stone' }]) }

stone = { 'thick_mm' => 20, 'kind' => 'stone', 'whole' => true }
FACADE = [solid('C1', 'column', 0, 200, 0, 200, 0, 3000), solid('W1', 'wall', 200, 3000, 0, 200, 0, 2700, [[500, 1500, 900, 2100]]), solid('C2', 'column', 3000, 3200, 0, 200, 0, 3000),
          solid('B1', 'beam', 200, 3000, 0, 200, 2700, 2900), solid('S1', 'slab', 0, 3200, 0, 4000, 2900, 3000), solid('W2', 'wall', 0, 200, 200, 4000, 0, 2900),
          solid('W1b', 'wall', 0, 3200, 0, 200, 3000, 6000), solid('W9', 'wall', 5000, 8000, 0, 200, 0, 3000)].freeze
two = { 'LVL-01' => 0.0, 'LVL-02' => 3000.0 }
sides = F.read([], [{ 'id' => 'F', 'storey' => 'LVL-01', 'wall' => 'W1', 'side' => 'front' }.merge(stone), { 'id' => 'L', 'storey' => 'LVL-01', 'wall' => 'W2', 'side' => 'left' }.merge(stone)], FACADE, two)
check('one sheet over walls, columns, beam and slab, up to the next storey, not over another wing', names.(sides)) { names.(sides).sort == %w[F L] && box(by.(sides, 'F')) == [-20, -20, 0, 3200, 0, 3000] && by.(sides, 'F')[:holes].size == 1 }
check('the next side closes the corner without running into it') { box(by.(sides, 'L')) == [-20, 0, 0, 0, 4000, 3000] }

up = [solid('W2b', 'wall', 0, 200, 200, 4000, 3000, 6000), solid('S0', 'slab', 0, 3200, 0, 4000, -400, 0, []).merge(rings: [[[0, 0], [3200, 0], [3200, 4000], [0, 4000]]])]
storeys = %w[LVL-01 LVL-02].zip(%w[W1 W1b], %w[W2 W2b]).flat_map { |s, f, l| [{ 'id' => "#{s}F", 'storey' => s, 'wall' => f, 'side' => 'front' }.merge(stone), { 'id' => "#{s}L", 'storey' => s, 'wall' => l, 'side' => 'left' }.merge(stone)] }
both = F.read([], storeys, FACADE + up, two)
check('two storeys in one call: no sheet runs into that of the other', both[:pieces].map { |p| box(p) }) { both[:pieces].size == 4 && both[:pieces].map { |p| box(p) }.combination(2).all? { |a, b| overlap(a, b).zero? } }
foot = F.read([], [{ 'id' => 'F', 'storey' => 'LVL-01', 'wall' => 'W1', 'side' => 'front', 'base_mm' => -400 }.merge(stone)], FACADE + up, two)
check('a facade from below the floor covers the edge of the slab') { box(by.(foot, 'F')).values_at(2, 5) == [-400, 3000] }
plinth = F.read([], [{ 'id' => 'P', 'storey' => 'LVL-01', 'wall' => 'W1', 'side' => 'front', 'base_mm' => -400, 'height_mm' => 400 }.merge(stone)], FACADE + up, two)
check('and the strip below the floor alone') { box(by.(plinth, 'P')).values_at(2, 5) == [-400, 0] }

thin = F.read([], [{ 'id' => 'F', 'storey' => 'LVL-01', 'wall' => 'W1', 'side' => 'front' }.merge(stone, 'thick_mm' => 5)], FACADE, two)
check('a thin facade is reported') { thin[:notes].size == 1 && sides[:notes].empty? }

room = run([{ 'id' => 'A', 'at_mm' => [1500, 2000], 'walls' => TILE }])[:pieces].select { |p| p[:layer] == 'walls' }
moved = room.zip(F.from_left(room))
check('the pattern starts at the left of whoever looks at the wall, the sheet stays where it was') do
  moved.all? do |p, q|
    k = p[:plane] == 'XZ' ? 0 : 1
    same = [0, 1].all? { |i| ((p[:at][k] + p[:outer].map(&:first).minmax[i]) - (q[:at][k] + q[:outer].map(&:first).minmax[i])).abs < 0.01 }
    same && (q[:outer].map(&:first).max.zero? == (p[:from_end] == true))
  end && moved.count { |p, _| p[:from_end] } == 2
end

joined = F.from_left(both[:pieces]).map { |p| [p[:name], p[:at]] }.to_h
check('facades one above the other share the start of their pattern', joined) { joined['LVL-01F'] == joined['LVL-02F'] && joined['LVL-01L'] == joined['LVL-02L'] && joined['LVL-01F'][2].zero? }

# An L-shaped house: the wing goes back at x = 6000, a wall is half outside and half in a room, a beam runs on over the wing.
ell = [solid('A', 'wall', 0, 6000, 0, 200, 0, 3000), solid('B', 'wall', 0, 200, 200, 8000, 0, 3000), solid('C', 'wall', 5800, 6000, 200, 8000, 0, 2700), solid('D', 'wall', 6000, 9000, 4000, 4200, 0, 2700),
       solid('E', 'wall', 0, 9000, 8000, 8200, 0, 3000), solid('G', 'wall', 8800, 9000, 4200, 8000, 0, 3000), solid('BE', 'beam', 5800, 6000, 200, 8000, 2700, 3000), solid('BF', 'beam', 6000, 9000, 4000, 4200, 2700, 3000)]
row = ->(id, wall, side) { { 'id' => id, 'wall' => wall, 'side' => side }.merge(stone) }
coat = F.read([], [row.('SA', 'A', 'front'), row.('SB', 'B', 'left'), row.('SC', 'C', 'right'), row.('SD', 'D', 'front'), row.('SE', 'E', 'back'), row.('SG', 'G', 'right')], ell, FLOORS)
all = coat[:pieces].map { |p| box(p) }
check('sheets of an L-shaped house: one each, none in a room, none in another', names.(coat)) { coat[:pieces].size == 6 && all.combination(2).all? { |a, b| overlap(a, b).zero? } && all.none? { |b| ell.any? { |s| overlap(b, s[:box]).positive? } } }
check('the side of the wing ends at the inner corner, the front past the outer one') { box(by.(coat, 'SC')) == [6000, 0, 0, 6020, 4000, 3000] && box(by.(coat, 'SA')) == [-20, -20, 0, 6020, 0, 3000] && box(by.(coat, 'SD')) == [6020, 3980, 0, 9020, 4000, 3000] }

# A balcony: the slab in front of the wall and its tiles, which run up to the wall. The sheet of the wall stands on them.
loggia = [solid('A', 'wall', 0, 6000, 0, 200, 0, 3000), solid('S', 'slab', 0, 6000, 0, 8000, -120, 0), solid('BA', 'slab', 1000, 5000, -1200, 0, -120, 0)]
deck = { 'id' => 'BC', 'points_mm' => [[1000, -1200], [5000, -1200], [5000, 0], [1000, 0]], 'floor' => { 'thick_mm' => 20, 'kind' => 'tile' } }
skin = { 'id' => 'SK', 'wall' => 'A', 'side' => 'front', 'thick_mm' => 15, 'kind' => 'paint', 'whole' => true }
one = F.read([deck], [skin], loggia, FLOORS)
check('a sheet stands on the tiles of a balcony', names.(one)) do
  p = by.(one, 'SK')
  box(p) == [0, -15, 0, 6000, 0, 3000] && p[:outer].map { |u, v| [u.round, v.round] }.sort == [[0, 0], [0, 3000], [1000, 0], [1000, 20], [5000, 0], [5000, 20], [6000, 0], [6000, 3000]]
end
check('also on tiles of a call before') { by.(F.read([], [skin], loggia, FLOORS, [F.send(:laid_floor, by.(one, 'BC_FLOOR'))]), 'SK')[:outer] == by.(one, 'SK')[:outer] }

# A tower floor: 20 x 20 rooms.
many = (0..20).flat_map { |i| [solid("X#{i}", 'wall', 0, 80_000, i * 4000, i * 4000 + 200, 0, 3000), *(0..20).map { |k| solid("Y#{i}_#{k}", 'wall', k * 3990, k * 3990 + 200, i * 4000 + 200, i * 4000 + 4000, 0, 3000) }] }
t = Time.now
F.read((0...20).map { |i| { 'id' => "R#{i}", 'at_mm' => [i * 3990 + 1000, 5000], 'floor' => TILE, 'walls' => TILE } }, [], many, FLOORS)
check('twenty rooms among 460 walls in good time', Time.now - t) { Time.now - t < 5 }
puts "finishes: #{$checks} checks passed"
