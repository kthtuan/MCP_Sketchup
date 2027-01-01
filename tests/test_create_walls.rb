# From a list of parts to wall outlines, without SketchUp: ruby tests/test_create_walls.rb
require_relative '../ai_sketch_bridge/wall_openings'
require_relative '../ai_sketch_bridge/structure_fit'
require_relative '../ai_sketch_bridge/create_walls'
P = AISketchBridge::WallPlan
W = AISketchBridge::WallOpenings
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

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

def part(id, type, x0, x1, y0, y1, more = {})
  { 'id' => id, 'type' => type, 'storey' => 1, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1, 'from' => 'measured' }.merge(more)
end

STOREYS = [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3300 }, { 'storey' => 2, 'base_mm' => 3450, 'top_mm' => 6600, 'name' => 'UPPER' }].freeze
DEFAULTS = { 'door_height_mm' => 2200, 'window_base_mm' => 900, 'window_height_mm' => 1400 }.freeze
HOUSE = [
  part('W1', 'wall', 0, 6000, 0, 200),
  part('W2', 'wall', 0, 200, 200, 8000),
  part('F2_W1', 'wall', 0, 6000, 0, 200, 'storey' => 2),
  part('D1', 'door', 1000, 1900, 0, 200, 'in' => 'W1'),
  part('S1', 'window', 3000, 4600, 0, 200, 'in' => 'W1'),
  part('S2', 'window', 0, 200, 4000, 5200, 'in' => 'W2', 'base_mm' => 1800, 'height_mm' => 600),
  part('O1', 'opening', 2000, 3000, 0, 200, 'in' => 'F2_W1', 'storey' => 2, 'height_mm' => 2400),
  part('C1', 'column', 5800, 6000, 200, 400),
  { 'id' => 'ST1', 'type' => 'stair', 'storey' => 1 }
].freeze

def plan(parts = HOUSE, storeys: STOREYS, defaults: DEFAULTS, origin: [0, 0])
  P.read(parts, storeys, defaults, origin)
end

def rows(body)
  W.rows(W.read(body[:outer], body[:holes])[:openings]).map { |r| r.values_at('kind', 'from_mm', 'to_mm', 'sill_mm', 'head_mm') }
end

house = plan
by = house[:bodies].to_h { |b| [b[:id], b] }
check('walls and columns are built, a stair is reported as not built') { by.keys == %w[W1 W2 F2_W1 C1] && house[:skipped] == ['ST1'] }
check('a wall along x stands on its front face') { by['W1'].values_at(:plane, :origin, :depth) == ['XZ', [0, 0, 0.0], 200] }
check('a wall along y runs in y') { by['W2'].values_at(:plane, :origin, :depth) == ['YZ', [0, 200, 0.0], 200] }
check('door and window are read back exactly as asked') { rows(by['W1']) == [['door', 1000, 1900, 0, 2200], ['window', 3000, 4600, 900, 2300]] }
check('an opening measured along y, with its own sill and height') { rows(by['W2']) == [['window', 3800, 5000, 1800, 2400]] }
check('the second storey starts at its own level under its own name') { by['F2_W1'][:origin][2] == 3450.0 && by['F2_W1'][:level] == 'UPPER' && by['W1'][:level] == 'LVL-01' }
check('walls end under the slab above') { by['W1'][:outer].map(&:last).max == 3300 && by['F2_W1'][:outer].map(&:last).max == 3150 }
check('a passage reaches the floor') { rows(by['F2_W1']) == [['door', 2000, 3000, 0, 2400]] }
check('a column is as tall as its storey') { by['C1'].values_at(:plane, :depth) == ['XY', 3300.0] }
check('the whole house moves with origin_mm') { plan(origin: [500, -100])[:bodies][0][:origin] == [500, -100, 0.0] }

low = plan([part('W1', 'wall', 0, 5000, 0, 200, 'base_mm' => -450), part('D1', 'door', 1000, 1900, 0, 200, 'in' => 'W1'), part('S1', 'window', 3000, 4000, 0, 200, 'in' => 'W1')])
check('sizes count from the floor when the wall starts lower') { rows(low[:bodies][0]) == [['window', 1000, 1900, 450, 2650], ['window', 3000, 4000, 1350, 2750]] }

pier = plan([part('W1', 'wall', 0, 300, 0, 200), part('S1', 'window', 0, 300, 50, 150, 'in' => 'W1')])
check('a pier is turned to suit the opening that runs through it') { pier[:bodies][0][:plane] == 'YZ' }

bare = plan([part('W1', 'wall', 0, 5000, 0, 200, 'base_mm' => -50), part('D1', 'door', 1000, 1900, 0, 200, 'in' => 'W1'), part('S1', 'window', 3000, 4000, 0, 200, 'in' => 'W1')])
check('a door goes down to the bare slab through the height of the finish') { rows(bare[:bodies][0]).first.values_at(0, 3) == ['door', 0] && rows(bare[:bodies][0]).first[4] == plan([part('W1', 'wall', 0, 5000, 0, 200), part('D1', 'door', 1000, 1900, 0, 200, 'in' => 'W1')]).then { |x| rows(x[:bodies][0]).first[4] } + 50 }
step = plan([part('W1', 'wall', 0, 6000, 0, 200, 'top_points_mm' => [[0, 3000], [4000, 3000], [4000, 2600], [6000, 2600]]), part('D1', 'door', 4500, 5400, 0, 200, 'in' => 'W1')])[:bodies][0]
check('a stepped top keeps its corners') { W.outline(W.read(step[:outer], step[:holes])).include?([4000, 2600]) && rows(step) == [['door', 4500, 5400, 0, 2200]] }

many = (0...30).map { |i| part("S#{i}", 'window', 500 + i * 1000, 1000 + i * 1000, 0, 200, 'in' => 'W1') }
check('more openings than one edit takes') { rows(plan([part('W1', 'wall', 0, 31_000, 0, 200), *many])[:bodies][0]).size == 30 }

refused('all problems come back together', /S9/, /D9/, /Nothing was drawn/) do
  plan([part('W1', 'wall', 0, 6000, 0, 200), part('S9', 'window', 10, 900, 0, 200, 'in' => 'nope'), part('D9', 'door', 0, 900, 0, 200, 'in' => 'W8')])
end
refused('a window without heights is asked about, not guessed', /S1: no sill or height/, /D1: no height/, /do not guess/) { plan(defaults: nil) }
refused('a beam placed by its underside, which would be left aside', /B1: a beam hangs from its top. Give top_mm/) { plan([part('W1', 'wall', 0, 6000, 0, 200), part('B1', 'beam', 0, 6000, 0, 200, 'height_mm' => 300, 'base_mm' => -500)]) }
refused('an opening outside its wall', /D1: does not lie in wall W1/) { plan([part('W1', 'wall', 0, 6000, 0, 200), part('D1', 'door', 100, 900, 500, 700, 'in' => 'W1')]) }
refused('a door at the very end of a wall', /W1.*1 mm of wall/) { plan([part('W1', 'wall', 0, 6000, 0, 200), part('D1', 'door', 0, 900, 0, 200, 'in' => 'W1')]) }
refused('a storey without heights', /storey 2/) { plan(storeys: STOREYS.first(1)) }
refused('an id used twice', /twice: W1/) { plan([part('W1', 'wall', 0, 6000, 0, 200), part('W1', 'wall', 0, 6000, 900, 1100)]) }
refused('a top that stops short', /top_points_mm must run/) { plan([part('W1', 'wall', 0, 6000, 0, 200, 'top_points_mm' => [[0, 3000], [4000, 3000]])]) }
refused('an unknown key', /unknown key colour/) { plan([part('W1', 'wall', 0, 6000, 0, 200, 'colour' => 'red')]) }
refused('a storey with its top under its base', /at least 300 mm/) { plan(storeys: [{ 'storey' => 1, 'base_mm' => 3000, 'top_mm' => 0 }]) }
puts "#{$checks} checks passed"
