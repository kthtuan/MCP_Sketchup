# The list of scenes of a drawing set, without SketchUp: ruby tests/test_scene_set.rb
require_relative '../ai_sketch_bridge/scene_set'
S = AISketchBridge::SceneSet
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

FLOORS = { 'LVL-02' => 3600.0, 'LVL-01' => 0.0 }.freeze
BOX = [0.0, 0.0, -500.0, 6000.0, 12_000.0, 7000.0].freeze
all = S.list({}, FLOORS, BOX)
check('views, elevations, roof, then the storeys from the ground up') { all.map { |v| v[:name] } == ['PC trước phải', 'PC sau trái', 'MĐ trước', 'MĐ sau', 'MĐ trái', 'MĐ phải', 'MB mái', 'MB LVL-01', 'MB LVL-02'] }
check('every cut has a pair, nothing else has') { all.map { |v| v[:pair] }.compact == ['MB LVL-01 - PC', 'MB LVL-02 - PC'] }
check('a plan is cut 1200 above its floor and shows the house with an edge') { all.last[:level] == 4800 && all.last[:crop] == [[-1500, -1500], [7500, 13_500]] }
check('a storey above the house has no plan') { S.list({}, FLOORS.merge('ROOF' => 6500.0), BOX).none? { |v| v[:name] == 'MB ROOF' } && S.over_top({}, FLOORS.merge('ROOF' => 6500.0), BOX) == ['ROOF'] }
corners = [-3, 3].product([-6, 6], [-2, 2])
check('the front fills the height, the long side the width') { [[[0, -1, 0], [0, 0, 1], 4.4], [[1, 0, 0], [0, 0, 1], 6.6], [[0, 0, 1], [0, 1, 0], 13.2]].all? { |b, u, h| (S.picture_height(corners, b, u, 2.0) - h).abs < 1e-9 } }
roof, pit, tree, site = [-600, -600, 6900, 6600, 12_600, 9000], [1000, 1000, -1700, 3000, 3000, 0], [9000, 0, 0, 12_000, 3000, 15_000], [-20_000, -20_000, -3000, 30_000, 30_000, 0]
check('a tiled roof and a pit make the house taller, a tree and the site do not') { S.whole_height(BOX, [roof, pit, tree, site]) == [0.0, 0.0, -1700, 6000.0, 12_000.0, 9000] && S.whole_height(BOX, [tree, site]) == BOX }
eye = S.eye_distance(corners, [0.6, -0.8, 0.0], 1.5, 0.3)
check('from outside every corner is in the picture', eye) do
  corners.all? { |x, y, z| left = eye - (0.6 * x - 0.8 * y); left.positive? && (0.8 * x + 0.6 * y).abs / left <= 0.45 && z.abs / left <= 0.3 } && eye.between?(10, 40)
end
cut = S.list({ 'storeys' => [], 'views' => [], 'elevations' => [], 'roof' => false, 'sections' => [{ 'name' => 'A-A', 'line_mm' => [[3000, 5000], [3000, 1000]] }] }, FLOORS, BOX)
check('a section is as long as the house, however short its line', cut) { cut.size == 1 && cut[0][:name] == 'MC A-A' && cut[0][:crop] == [[-8500.0, -2000.0], [6500.0, 8500.0]] }
refused('a line beside the house', /does not go through/) { S.list({ 'sections' => [{ 'name' => 'B', 'line_mm' => [[9000, 0], [9000, 100]] }] }, FLOORS, BOX) }
refused('a storey that is not there', /storeys must be a list of LVL-02, LVL-01/) { S.list({ 'storeys' => ['T9'] }, FLOORS, BOX) }
refused('two sections of one name', /come twice: MC A/) { S.list({ 'sections' => [{ 'name' => 'A', 'line_mm' => [[1, 0], [1, 9]] }] * 2 }, FLOORS, BOX) }
refused('nothing at all', /every list is empty/) { S.list({ 'storeys' => [], 'views' => [], 'elevations' => [], 'roof' => false }, FLOORS, BOX) }
refused('too many cuts', /At most 20/) { S.list({}, (1..21).to_h { |i| ["T#{i}", i * 3000.0] }, BOX[0, 5] + [70_000.0]) }
puts "scene set: #{$checks} checks passed"
