# Reading and changing the openings of a wall outline, without SketchUp: ruby tests/test_wall_openings.rb
require_relative '../ai_sketch_bridge/wall_openings'
W = AISketchBridge::WallOpenings
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, match)
  yield
  raise "FAILED (no error): #{label}"
rescue ArgumentError => e
  raise "FAILED (#{e.message}): #{label}" unless e.message =~ match

  $checks += 1
  puts "ok - #{label}"
end

def rect(u1, u2, v1, v2)
  [[u1, v1], [u2, v1], [u2, v2], [u1, v2]]
end

# 6 m x 3 m wall, door 1000-1900 to 2200, window 3000-4200 from 500 to 2800.
OUTER = [[0, 0], [1000, 0], [1000, 2200], [1900, 2200], [1900, 0], [6000, 0], [6000, 3000], [0, 3000]].map { |p| p.map(&:to_f) }.freeze
WINDOW = rect(3000.0, 4200.0, 500.0, 2800.0).freeze
wall = W.read(OUTER, [WINDOW])
DOOR_ROW = { 'id' => 'o1', 'kind' => 'door', 'from_mm' => 1000, 'to_mm' => 1900, 'sill_mm' => 0, 'head_mm' => 2200 }.freeze
WINDOW_ROW = { 'id' => 'o2', 'kind' => 'window', 'from_mm' => 3000, 'to_mm' => 4200, 'sill_mm' => 500, 'head_mm' => 2800 }.freeze
check('finds the door and the window') { W.rows(wall[:openings]) == [DOOR_ROW, WINDOW_ROW] }
check('outline without the door is the plain wall') { wall[:contour].sort == rect(0.0, 6000.0, 0.0, 3000.0).sort }
check('any starting point and direction reads the same') do
  (0...OUTER.size).all? { |k| [OUTER.rotate(k), OUTER.rotate(k).reverse].all? { |r| W.rows(W.read(r, [WINDOW.reverse])[:openings]) == [DOOR_ROW, WINDOW_ROW] } }
end
outer, holes = W.rings(wall, wall[:openings])
check('unchanged openings give the same outline back') { outer.size == OUTER.size && (outer - OUTER).empty? && holes.map(&:sort) == [WINDOW.sort] }

fresh = W.change(wall, [{ 'id' => 'o2', 'sill_mm' => 900 }])
check('only the given size changes') { W.rows(fresh) == [DOOR_ROW, WINDOW_ROW.merge('sill_mm' => 900)] }
check('the state read before is untouched') { W.rows(wall[:openings])[1] == WINDOW_ROW }
fresh = W.change(wall, [{ 'id' => 'o2', 'sill_mm' => 0 }])
check('sill 0 turns a window into a door') { W.rows(fresh)[1]['kind'] == 'door' && W.rings(wall, fresh)[1].empty? && W.rings(wall, fresh)[0].size == 12 }
fresh = W.change(wall, [{ 'id' => 'o1', 'sill_mm' => 1400 }])
check('a raised sill turns a door into a window') { W.rows(fresh)[0]['kind'] == 'window' && W.rings(wall, fresh)[0].size == 4 }
fresh = W.change(wall, [{ 'id' => 'o1', 'remove' => true }, { 'from_mm' => 5000, 'to_mm' => 5800, 'sill_mm' => 1400, 'head_mm' => 2200 }])
check('remove and add in one call, numbered again') { W.rows(fresh).map { |r| r.values_at('id', 'from_mm') } == [['o1', 3000], ['o2', 5000]] }
again = W.read(*W.rings(wall, fresh))
check('the redrawn outline reads back as asked') { W.rows(again[:openings]) == W.rows(fresh) }

refused('unknown opening', /not found.*o1, o2/) { W.change(wall, [{ 'id' => 'o9', 'remove' => true }]) }
refused('same opening twice', /twice/) { W.change(wall, [{ 'id' => 'o1', 'to_mm' => 2000 }, { 'id' => 'o1', 'remove' => true }]) }
refused('nothing to change', /at least one new size/) { W.change(wall, [{ 'id' => 'o1' }]) }
refused('unknown key', /Unknown key.*width/) { W.change(wall, [{ 'id' => 'o1', 'width' => 5 }]) }
refused('new opening without a head', /head_mm/) { W.change(wall, [{ 'from_mm' => 100, 'to_mm' => 900 }]) }
refused('sizes the wrong way round', /past from_mm/) { W.change(wall, [{ 'id' => 'o1', 'from_mm' => 1880 }]) }
refused('an overlap names the opening that was changed', /\Ao1 \(1000-2300 mm\) and New opening/) { W.change(wall, [{ 'id' => 'o1', 'to_mm' => 2300 }, { 'from_mm' => 2200, 'to_mm' => 2800, 'head_mm' => 2200 }]) }
refused('overlapping doors', /overlap/) { W.change(wall, [{ 'from_mm' => 1800, 'to_mm' => 2600, 'head_mm' => 2200 }]) }
refused('door at the very end of the wall', /both ends/) { W.rings(wall, W.change(wall, [{ 'from_mm' => 5200, 'to_mm' => 6000, 'head_mm' => 2200 }])) }

# Wall under a terrace step: top drops at 4000. The step is not an opening.
step = W.read([[0, 0], [6000, 0], [6000, 2900], [4000, 2900], [4000, 3000], [0, 3000]], [])
check('a stepped top is not an opening') { step[:openings].empty? && step[:contour].size == 6 }
check('a stepped top is reported by its corners') { W.outline(step).include?([4000, 2900]) && W.outline(step).include?([4000, 3000]) }
check('a plain wall needs no corners') { W.outline(wall).nil? }
check('a real wall has wall size') { W.wall_size?(wall, 200.0) }
check('a stair tread is not a wall') { !W.wall_size?(W.read(rect(0.0, 1000.0, 0.0, 30.0), []), 300.0) }
check('a low kerb is not a wall') { !W.wall_size?(W.read(rect(0.0, 4000.0, 0.0, 150.0), []), 100.0) }

# Arched door: found with its size, but only removable.
arch = (0..8).map { |i| a = Math::PI * (1 - i / 8.0); [1500 + 400 * Math.cos(a), 2000 + 400 * Math.sin(a)] }
arched = W.read([[0, 0], [1100, 0], *arch, [1900, 0], [6000, 0], [6000, 3000], [0, 3000]], [])
row = W.rows(arched[:openings]).first
check('arched door is found') { row['kind'] == 'door' && row['head_mm'] == 2400 && row['shape'] == 'not_rectangular' }
refused('arched door cannot be resized', /not rectangular/) { W.change(arched, [{ 'id' => 'o1', 'head_mm' => 2200 }]) }
check('arched door survives a change elsewhere') do
  more = W.change(arched, [{ 'from_mm' => 3000, 'to_mm' => 4000, 'sill_mm' => 900, 'head_mm' => 2100 }])
  W.rows(W.read(*W.rings(arched, more))[:openings]) == W.rows(more)
end
check('a wall that starts with a gap has no door there') { W.read([[0, 2200], [900, 2200], [900, 0], [6000, 0], [6000, 3000], [0, 3000]], [])[:openings].empty? }
puts "#{$checks} checks passed"
