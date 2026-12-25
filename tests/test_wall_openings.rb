# Reading and changing the openings of a wall outline, without SketchUp: ruby tests/test_wall_openings.rb
require_relative '../ai_sketch_bridge/curves'
require_relative '../ai_sketch_bridge/geometry'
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

# Arched door drawn by hand in eight pieces: found with its rise, and changed like any other.
arch = (0..8).map { |i| a = Math::PI * (1 - i / 8.0); [1500 + 400 * Math.cos(a), 2000 + 400 * Math.sin(a)] }
arched = W.read([[0, 0], [1100, 0], *arch, [1900, 0], [6000, 0], [6000, 3000], [0, 3000]], [])
row = W.rows(arched[:openings]).first
check('arched door is found') { row['kind'] == 'door' && row['head_mm'] == 2400 && row['arch_rise_mm'] == 400 && !row.key?('shape') }
size = ->(list, i = 0) { W.rows(list)[i].values_at('from_mm', 'to_mm', 'sill_mm', 'head_mm', 'arch_rise_mm', 'round') }
again = ->(state, list) { W.rows(W.read(*W.rings(state, list))[:openings]) == W.rows(list) }
check('a lower crown keeps the rise') { size.call(W.change(arched, [{ 'id' => 'o1', 'head_mm' => 2200 }])) == [1100, 1900, 0, 2200, 400, nil] }
wide = W.change(arched, [{ 'id' => 'o1', 'to_mm' => 2100 }])
check('half round stays half round at another width') { size.call(wide) == [1100, 2100, 0, 2400, 500, nil] && again.call(arched, wide) }
low = W.change(arched, [{ 'id' => 'o1', 'arch_rise_mm' => 100 }])
check('a low arch is read back as it was drawn') { size.call(low) == [1100, 1900, 0, 2400, 100, nil] && again.call(arched, low) }
check('a low arch keeps its rise at another width') { size.call(W.change(W.read(*W.rings(arched, low)), [{ 'id' => 'o1', 'to_mm' => 2100 }]))[4] == 100 }
check('rise 0 makes the head straight') { W.change(arched, [{ 'id' => 'o1', 'arch_rise_mm' => 0 }])[0][:shape] == 'rect' }
refused('an arch higher than half its width', /20 to 400 mm/) { W.change(arched, [{ 'id' => 'o1', 'arch_rise_mm' => 500 }]) }
blank = W.read(rect(0.0, 6000.0, 0.0, 3000.0), [])
moon = W.change(blank, [{ 'from_mm' => 3000, 'to_mm' => 4000, 'sill_mm' => 1000, 'head_mm' => 1500, 'arch_rise_mm' => 500 }])
check('a half moon window without jambs') { size.call(moon, -1) == [3000, 4000, 1000, 1500, 500, nil] && again.call(blank, moon) }
disc = W.change(blank, [{ 'from_mm' => 3000, 'to_mm' => 4000, 'sill_mm' => 1000, 'round' => true }])
check('a round window: height is the width') { size.call(disc, -1) == [3000, 4000, 1000, 2000, nil, true] && again.call(blank, disc) }
check('a wider circle keeps its middle') { size.call(W.change(W.read(*W.rings(blank, disc)), [{ 'id' => W.rows(disc).last['id'], 'from_mm' => 2900, 'to_mm' => 4100 }]), -1) == [2900, 4100, 900, 2100, nil, true] }
refused('a circle on the floor', /stay above the bottom/) { W.change(blank, [{ 'from_mm' => 3000, 'to_mm' => 4000, 'sill_mm' => 0, 'round' => true }]) }
check('each shape from a rectangle') { %w[half_round low_arch rectangular round arched].map { |s| W.reshape(W.change(wall, [{ 'from_mm' => 3000, 'to_mm' => 3900, 'sill_mm' => 900, 'head_mm' => 2100 }]).last, s, 0.0).values_at(:shape, :rise) }.map { |s, r| [s, r.to_f] } == [['arch', 450], ['arch', 150], ['rect', 0], ['round', 0], ['arch', 450]] }
check('arched keeps the arch that is there') { W.reshape(low[0], 'arched', 0.0).equal?(low[0]) }
check('a coarse arc has a finer one, a fine arc has none') { W.refined(arched[:openings][0], 0.0)[:ring].size > 12 && W.refined(low[0], 0.0).nil? }
win = W.change(blank, [{ 'from_mm' => 3000, 'to_mm' => 3900, 'sill_mm' => 900, 'head_mm' => 2100 }])[0]
box = ->(o) { o.values_at(:from, :to, :sill, :head).map(&:round) }
check('a new size: width about the middle, height from the sill') { box.call(W.adjusted(win, 1200, 1500, nil, nil, 0.0)) == [2850, 4050, 900, 2400] }
check('a new sill moves the opening, its height stays') { box.call(W.adjusted(win, nil, nil, 600, nil, 0.0)) == [3000, 3900, 600, 1800] }
check('the same size leaves the opening alone') { W.adjusted(win, 900, 1200, 900, nil, 0.0).equal?(win) }
check('size and shape together') { W.adjusted(win, 1200, 1500, nil, 'half_round', 0.0).then { |o| [box.call(o), o[:rise]] } == [[2850, 4050, 900, 2400], 600] }
check('round with its lowest point given') { box.call(W.adjusted(win, 1000, nil, 1300, 'round', 0.0)) == [2950, 3950, 1300, 2300] }
check('a circle takes the width, whatever height is given') { box.call(W.adjusted(W.reshape(win, 'round', 0.0), 1100, 2000, nil, nil, 0.0)) == [2900, 4000, 950, 2050] }
check('a new opening') { W.fresh(500, 900, 2200, nil, 0.0).then { |o| [box.call(o), o[:kind], o[:shape]] } == [[500, 1400, 0, 2200], 'door', 'rect'] }
refused('a new opening without a height', /height_mm/) { W.fresh(500, 900, nil, nil, 0.0) }
check('asked for the shape it has, an opening stays the same') { [win, W.reshape(win, 'round', 0.0), W.reshape(win, 'half_round', 0.0)].zip(%w[rectangular round half_round]).all? { |o, x| W.reshape(o, x, 0.0).equal?(o) } }
check('not_round only straightens a circle') { W.reshape(low[0], 'not_round', 0.0).equal?(low[0]) && W.reshape(W.reshape(win, 'round', 0.0), 'not_round', 0.0)[:shape] == 'rect' }
gothic = W.read([[0, 0], [1100, 0], [1100, 1800], [1500, 2600], [1900, 1800], [1900, 0], [6000, 0], [6000, 3000], [0, 3000]], [])
check('a pointed head is a free shape') { W.rows(gothic[:openings])[0]['shape'] == 'not_rectangular' }
refused('a free shape needs to be told its new head', /free shape/) { W.change(gothic, [{ 'id' => 'o1', 'head_mm' => 2200 }]) }
check('arched door survives a change elsewhere') do
  more = W.change(arched, [{ 'from_mm' => 3000, 'to_mm' => 4000, 'sill_mm' => 900, 'head_mm' => 2100 }])
  W.rows(W.read(*W.rings(arched, more))[:openings]) == W.rows(more)
end
check('a wall that starts with a gap has no door there') { W.read([[0, 2200], [900, 2200], [900, 0], [6000, 0], [6000, 3000], [0, 3000]], [])[:openings].empty? }
puts "#{$checks} checks passed"
