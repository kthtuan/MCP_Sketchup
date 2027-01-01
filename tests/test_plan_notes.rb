# Grid lines, dimensions and room names on a plan, without SketchUp: ruby tests/test_plan_notes.rb [file.svg to look at]
require_relative '../ai_sketch_bridge/finishes'
require_relative '../ai_sketch_bridge/plan_notes'
N = AISketchBridge::PlanNotes
$checks = 0
def check(label, got = nil)
  raise "FAILED: #{label} #{got}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, match)
  yield
  raise "FAILED: #{label} was accepted"
rescue ArgumentError => e
  check(label, e.message) { e.message.match?(match) }
end

# 6000 x 8000, the right half of the front set back by 1500; a room divided off at the back with a door of its own.
wall = ->(id, *box, openings: []) { { id: id, type: 'wall', box: box.map(&:to_f), openings: openings } }
SOLIDS = [
  wall.('F1', 0, 0, 0, 3000, 200, 3000, openings: [[800, 1700, 0, 2200]]), wall.('F2', 3000, 1500, 0, 6000, 1700, 3000, openings: [[1000, 2200, 900, 2100], [2400, 2800, 2300, 2800]]),
  wall.('S', 2800, 200, 0, 3000, 1700, 3000), wall.('B', 0, 7800, 0, 6000, 8000, 3000), wall.('L', 0, 200, 0, 200, 7800, 3000, openings: [[3000, 4500, 900, 2100]]), wall.('R', 5800, 1700, 0, 6000, 7800, 3000),
  wall.('M', 200, 5000, 0, 5800, 5100, 3000, openings: [[600, 1500, 0, 2200]]),
  { id: 'D', type: 'slab', box: [0.0, 0.0, -120.0, 6000.0, 8000.0, 0.0], openings: [] }
].freeze
GRIDS = [['1', 'x', 100], ['2', 'x', 2900], ['3', 'x', 5900], ['A', 'y', 100], ['B', 'y', 7900]].map { |id, axis, at| { 'id' => id, 'axis' => axis, 'at' => at } }.freeze

check('from the front: ends, the step back, a door and a window below the cut', N.marks('front', SOLIDS[0..6], 0, 1200)) { N.marks('front', SOLIDS[0..6], 0, 1200) == [0, 800, 1700, 3000, 4000, 5200, 6000] }
check('from the left: no opening of an inner wall') { N.marks('left', SOLIDS[0..6], 0, 1200) == [0, 3200, 4700, 8000] }
plan = { 'storey' => 'T1', 'rooms' => [{ 'name' => 'PHÒNG KHÁCH', 'at_mm' => [2500, 3500], 'note' => '±0,000' }, { 'name' => 'NGỦ', 'at_mm' => [3000, 6500] }], 'dims' => [{ 'axis' => 'y', 'at_mm' => 5400, 'points_mm' => [5100, 7800] }] }
out = N.draw(plan, GRIDS, %w[front left], SOLIDS, 0.0, 1200, 100)
said = ->(tag) { out[:texts].select { |t| t[:tag] == tag }.map { |t| t[:s] } }
check('numbers: openings, grid, whole, and the one asked for', said.('ANNO-DIMS')) { said.('ANNO-DIMS') == %w[800 900 1300 1000 1200 800 2800 3000 6000 3200 1500 3300 7800 8000 2700] }
check('chains lie 10, 18 and 26 mm of paper from the house') { out[:lines].select { |a, b, _| a[1] == b[1] && a[1].negative? }.map { |a, _| a[1] }.uniq == [-1000, -1800, -2600] }
check('a bubble at the end of each grid line') { out[:circles].size == 5 && said.('ANNO-GRID') == %w[1 2 3 A B] && out[:circles][0] == [[100.0, -3800.0], 400.0] }
check('rooms with their areas', out[:rooms]) { out[:rooms] == [{ 'name' => 'PHÒNG KHÁCH', 'area_m2' => 22.38 }, { 'name' => 'NGỦ', 'area_m2' => 15.12 }] && said.('ANNO-TEXT') == ['PHÒNG KHÁCH', '22,38 m²', '±0,000', 'NGỦ', '15,12 m²'] }
check('the paper it covers', out[:box]) { out[:box] == [-4200, -4200, 6300, 8300] }
across = N.draw({ 'dims' => [{ 'axis' => 'x', 'at_mm' => 3000, 'points_mm' => [2000, 3800] }] }, [GRIDS[1]], ['left'], SOLIDS, 0.0, 1200, 100)
check('a grid line stops before a number and goes on behind it', across[:lines].select { |l| l[2] == 'ANNO-GRID' }) { across[:lines].select { |l| l[2] == 'ANNO-GRID' }.map { |a, b, _| [a[1], b[1]] } == [[-800.0, 3020.0], [3390.0, 8300.0]] }
deck = SOLIDS[0..6] + [{ id: 'T', type: 'slab', box: [0.0, 0.0, -120.0, 6000.0, 11_000.0, 0.0], openings: [] }]
check('a terrace past the walls counts into the whole') { N.draw({}, [], ['left'], deck, 0.0, 1200, 100)[:texts].map { |t| t[:s] } == %w[3200 1500 3300 3000 11000] }
edged = SOLIDS[0..6] + [{ id: 'T', type: 'slab', box: [0.0, 0.0, -120.0, 6000.0, 10_800.0, 0.0], openings: [] }, { id: 'B', type: 'beam', box: [0.0, 10_800.0, -400.0, 6000.0, 11_000.0, 0.0], openings: [] }]
check('  with the beam along its edge') { N.draw({}, [], ['left'], edged, 0.0, 1200, 100)[:texts].map { |t| t[:s] } == %w[3200 1500 3300 3000 11000] }
both = N.draw({ 'rooms' => [{ 'name' => 'KHÁCH', 'at_mm' => [1500, 1000] }, { 'name' => 'BẾP', 'at_mm' => [4500, 3500] }, { 'name' => 'NGỦ', 'at_mm' => [3000, 6500] }] }, [], [], SOLIDS, 0.0, 1200, 100)
check('rooms that no wall parts get no area', both[:notes]) { both[:rooms] == [{ 'name' => 'KHÁCH' }, { 'name' => 'BẾP' }, { 'name' => 'NGỦ', 'area_m2' => 15.12 }] && both[:notes].any? { |n| n.start_with?('KHÁCH, BẾP: no area') } }
tight = N.draw({ 'dims' => [{ 'axis' => 'x', 'at_mm' => 3000, 'points_mm' => [500, 600, 700, 2000] }] }, [], [], SOLIDS, 0.0, 1200, 100)[:texts]
check('numbers wider than their piece take turns in height', tight) { tight.map { |t| t[:at][1] } == [3580, 3205, 3205] }
open = N.draw({ 'rooms' => [{ 'name' => 'SÂN', 'at_mm' => [4500, 800] }] }, [], ['front'], SOLIDS, 0.0, 1200, 100)
check('a place outside the walls has a name and no area', open[:notes]) { open[:rooms] == [{ 'name' => 'SÂN' }] && open[:notes].any? { |n| n.start_with?('SÂN: no area') } }
refused('two grid lines of one name', /two grid lines/) { N.draw({}, [GRIDS[0], GRIDS[0]], [], SOLIDS, 0.0, 1200, 100) }
refused('a room without a place', /at_mm/) { N.draw({ 'rooms' => [{ 'name' => 'A' }] }, [], [], SOLIDS, 0.0, 1200, 100) }
refused('an unknown word', /unknown key/) { N.draw({ 'romms' => [] }, [], [], SOLIDS, 0.0, 1200, 100) }

house = { zero: -50, grounds: [{ top: 0.0, rings: [[[0, 0], [6000, 0], [6000, 8000], [0, 8000]], [[3500, 2000], [5500, 2000], [5500, 3000], [3500, 3000]]] }, { top: 20.0, rings: [[[200, 5100], [5800, 5100], [5800, 7800], [200, 7800]]] }, { top: 3300.0, rings: [[[0, 0], [6000, 0], [6000, 8000], [0, 8000]]] }],
          cuts: [{ name: 'A', at: [0, 4000], look: [0, 1] }, { name: 'B', at: [1500, 0], look: [-1, 0] }, { name: 'X', at: [0, 9500], look: [0, 1] }],
          doors: [{ id: 'D1', at: [1250.0, 100.0], swings: [[[850.0, 150.0], [1650.0, 150.0], [1650.0, 650.0]]], z: 0 }] }
marks = { 'levels' => [{ 'at_mm' => [1000, 3000] }, { 'at_mm' => [4500, 6000] }, { 'at_mm' => [4000, 2500] }], 'stairs' => [{ 'points_mm' => [[5000, 2200], [5000, 4500], [3500, 4500]] }],
          'doors' => [{ 'hinge_mm' => [1700, 5100], 'latch_mm' => [800, 5100], 'into_mm' => [1000, 6000] }] }
full = N.draw(plan.merge(marks), GRIDS, %w[front left], SOLIDS, 0.0, 1200, 100, house)
symbols = full[:lines].select { |l| l[2] == 'ANNO-SYMBOL' }
near = ->(a, b) { a.flatten.zip(b.flatten).all? { |u, v| (u - v).abs < 0.01 } }
check('a leaf that opens in, hinged on the left', full[:arcs]) { near.(full[:arcs][1], [[850, 150], 800, 0, 90]) && symbols.any? { |a, b, _| near.([a, b], [[850, 150], [850, 950]]) } }
check('a leaf given by the call, hinged on the right') { near.(full[:arcs][0], [[1700, 5100], 900, 90, 180]) && symbols.any? { |a, b, _| near.([a, b], [[1700, 5100], [1700, 6000]]) } }
check('levels from the zero of the house: a slab, the finish on it, none over a hole', full[:levels]) { full[:levels].map { |l| l['level'] } == ['+0,050', '+0,070'] && full[:notes].include?('no level at [4000, 2500]: no floor lies there.') }
check('no level below zero with a hyphen') { N.draw({ 'levels' => [{ 'at_mm' => [1000, 3000] }] }, [], [], SOLIDS, 0.0, 1200, 100, house.merge(zero: 450))[:levels][0]['level'] == '−0,450' }
check('a stair goes up from its ring') { full[:circles].last == [[5000.0, 2200.0], 80.0] && full[:texts].any? { |t| t[:s] == 'LÊN' && t[:at][1] < 2100 } }
check('sections through the house are marked at both ends, others not', full[:texts].map { |t| t[:s] }) { full[:texts].map { |t| t[:s] }.tally.values_at('X') == [nil] && full[:texts].count { |t| t[:s] == 'A-A' && t[:h] == 250.0 && t[:tag] == 'ANNO-SYMBOL' } == 2 && full[:texts].select { |t| t[:s] == 'B-B' }.all? { |t| t[:at][0] < 1500 } }
beside = N.draw({ 'dims' => [{ 'axis' => 'x', 'at_mm' => -880, 'points_mm' => [2050, 2450] }] }, [], [], SOLIDS, 0.0, 1200, 100, cuts: [{ name: 'C-C', at: [1500, 0], look: [1, 0] }])
check('the name of a section keeps clear of a number', beside[:texts]) { beside[:texts].select { |t| t[:s] == 'C-C' }.map { |t| t[:at][0] <=> 1500 } == [-1, 1] }
check('every opening has its door', full[:notes]) { full[:notes].none? { |n| n.include?('door') } }
check('openings without a door are named') { N.draw({}, [], [], SOLIDS, 0.0, 1200, 100)[:notes].any? { |n| n.include?('without a door: [1250, 100], [1250, 5050]') } }
check('a door that cannot be read is named') { N.draw({}, [], [], SOLIDS, 0.0, 1200, 100, doors: [{ id: 'D7', at: [1250.0, 100.0], swings: [], unread: true }])[:notes].any? { |n| n.include?('D7 at [1250, 100]') } }
check('a door nobody chose the hinge of is named, not drawn') { N.draw({}, [], [], SOLIDS, 0.0, 1200, 100, doors: [house[:doors][0].merge(unsaid: true)]).then { |d| d[:arcs].empty? && d[:notes].any? { |n| n.include?('never chosen') && n.include?('D1 at [1250, 100]') } } }
refused('a leaf without a side', /into_mm/) { N.draw({ 'doors' => [{ 'hinge_mm' => [0, 0], 'latch_mm' => [900, 0], 'into_mm' => [500, 0] }] }, [], [], SOLIDS, 0.0, 1200, 100) }
refused('a stair of one point', /points_mm/) { N.draw({ 'stairs' => [{ 'points_mm' => [[0, 0]] }] }, [], [], SOLIDS, 0.0, 1200, 100) }

if ARGV[0]
  out = full
  curve = ->(m, r, a, b) { [a, b].map { |v| [m[0] + r * Math.cos(v * Math::PI / 180), m[1] + r * Math.sin(v * Math::PI / 180)] } }
  x0, y0, x1, y1 = out[:box]
  svg = SOLIDS[0..6].map { |s| "<rect x='#{s[:box][0]}' y='#{-s[:box][4]}' width='#{s[:box][3] - s[:box][0]}' height='#{s[:box][4] - s[:box][1]}' fill='#ccc'/>" }
  svg += out[:lines].map { |(a, b), (c, d), t| "<line x1='#{a}' y1='#{-b}' x2='#{c}' y2='#{-d}' stroke='#{t == 'ANNO-GRID' ? '#a3c' : '#24c'}' stroke-width='12'/>" }
  svg += out[:circles].map { |(x, y), r| "<circle cx='#{x}' cy='#{-y}' r='#{r}' fill='none' stroke='#24c' stroke-width='12'/>" }
  svg += out[:arcs].map { |m, r, a, b| (p, q) = curve.(m, r, a, b); "<path d='M #{p[0]} #{-p[1]} A #{r} #{r} 0 0 0 #{q[0]} #{-q[1]}' fill='none' stroke='#24c' stroke-width='12'/>" }
  svg += out[:fills].map { |ring| "<polygon points='#{ring.map { |x, y| "#{x},#{-y}" }.join(' ')}'/>" }
  svg += out[:texts].map { |t| "<text transform='translate(#{t[:at][0]} #{-t[:at][1]}) rotate(#{-t[:turn]})' y='#{t[:h] / 2}' text-anchor='middle' font-family='Arial' font-size='#{t[:h] / 0.716}'>#{t[:s]}</text>" }
  File.write(ARGV[0], "<svg xmlns='http://www.w3.org/2000/svg' width='800' viewBox='#{x0 - 300} #{-y1 - 300} #{x1 - x0 + 600} #{y1 - y0 + 600}'><rect x='-9999' y='-19999' width='39999' height='39999' fill='white'/>#{svg.join}</svg>")
end
puts "plan notes: #{$checks} checks passed"
