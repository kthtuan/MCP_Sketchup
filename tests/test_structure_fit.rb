# Columns, beams, slabs and walls that meet without overlapping, without SketchUp: ruby tests/test_structure_fit.rb
require_relative '../ai_sketch_bridge/wall_openings'
require_relative '../ai_sketch_bridge/structure_fit'
require_relative '../ai_sketch_bridge/create_walls'
P = AISketchBridge::WallPlan
W = AISketchBridge::WallOpenings

def check(label, got = nil)
  raise "FAILED: #{label} #{got.inspect}" unless yield

  puts "ok - #{label}"
end

def refused(label, match)
  yield
rescue ArgumentError => e
  raise "FAILED: #{label}: #{e.message}" unless e.message.match?(match)

  puts "ok - #{label}"
else
  raise "FAILED: #{label} was accepted"
end

def part(id, type, x0, x1, y0, y1, more = {})
  { 'id' => id, 'type' => type, 'storey' => 1, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1 }.merge(more)
end

STOREYS = [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3480 }, { 'storey' => 2, 'base_mm' => 3600, 'top_mm' => 6900 }].freeze
UP = { 'storey' => 2 }.freeze
SLAB = part('S2', 'slab', 0, 6000, 0, 4000, UP.merge('height_mm' => 120)).freeze
COLUMNS = [part('C1', 'column', 0, 200, 0, 200), part('C2', 'column', 5800, 6000, 0, 200), part('C3', 'column', 2900, 3100, 0, 200)].freeze
BEAM = part('B1', 'beam', 0, 6000, 0, 200, UP.merge('height_mm' => 400)).freeze

def plan(parts, more = {})
  P.read(parts, STOREYS, { 'door_height_mm' => 2200, 'window_base_mm' => 900, 'window_height_mm' => 1400 }, [0, 0], **more)
end

def bodies(parts, more = {})
  plan(parts, more)[:bodies].to_h { |b| [b[:id], b] }
end

# Volume shared by any two parts, from their outlines sampled on a 50 mm grid.
def clashes(list)
  solid = list.map do |b|
    axes = { 'XY' => [0, 1, 2], 'XZ' => [0, 2, 1], 'YZ' => [1, 2, 0] }[b[:plane]]
    lambda do |p|
      q = axes.map { |k| p[k] - b[:origin][k] }
      q[2].between?(0, b[:depth]) && AISketchBridge::StructureFit.send(:inside?, b[:outer], q[0, 2]) &&
        b[:holes].none? { |h| AISketchBridge::StructureFit.send(:inside?, h, q[0, 2]) }
    end
  end
  (25..5975).step(50).sum { |x| (25..3975).step(150).sum { |y| (5..3595).step(30).count { |z| solid.count { |s| s.call([x, y, z]) } > 1 } } }
end

house = [SLAB, BEAM, *COLUMNS, part('B2', 'beam', 1000, 1200, 200, 4000, UP.merge('height_mm' => 300)),
         part('W1', 'wall', 0, 6000, 0, 200), part('W2', 'wall', 0, 200, 200, 4000), part('W3', 'wall', 200, 3000, 2000, 2100),
         part('D1', 'door', 3500, 4400, 0, 200, 'in' => 'W1')]
all = plan(house)
b = all[:bodies].to_h { |x| [x[:id], x] }
check('the slab hangs from its floor', b['S2']) { b['S2'][:origin][2] == 3480 && b['S2'][:depth] == 120 }
check('columns run up to the slab') { b['C1'][:depth] == 3480 }
check('a 200x400 beam is 400 deep with the slab') { b['B1'][:origin][2] == 3200 && b['B1'][:depth] == 280 }
check('the beam stops at the faces of columns', all[:split]) { all[:split]['B1'] == ['B1', 'B1.2'] && b['B1'][:origin][0] == 200 && b['B1.2'][:origin][0] == 3100 }
check('the wall is cut at the columns and ends under the beam') { all[:split]['W1'] == ['W1', 'W1.2'] && b['W1'][:outer].map(&:last).max == 3200 }
check('the door goes with its piece of the wall') { b['W1.2'][:openings] == ['D1'] && b['W1'][:openings].empty? }
check('a wall without a beam reaches the slab') { b['W2'][:outer].map(&:last).max == 3480 }
check('a wall is notched under a crossing beam', b['W3'][:outer]) { b['W3'][:outer].map(&:last).uniq.sort == [0, 3300, 3480] && b['W3'][:outer].map(&:first).uniq.sort == [0, 800, 1000, 2800] }
check('nothing overlaps', clashes(all[:bodies])) { clashes(all[:bodies]).zero? }
check('and nothing is left to look at', all[:notes]) { all[:notes].empty? }

cross = plan([SLAB, part('B1', 'beam', 0, 6000, 1000, 1200, UP.merge('height_mm' => 300)), part('B2', 'beam', 2000, 2200, 0, 4000, UP.merge('height_mm' => 500))])
check('the deeper beam runs through', cross[:split]) { cross[:split] == { 'B1' => ['B1', 'B1.2'] } }

near = bodies([SLAB, COLUMNS[2], part('W1', 'wall', 0, 6000, 0, 200), part('D1', 'door', 3100, 4000, 0, 200, 'in' => 'W1')])
check('a door right beside a column still fits, and its jamb is no clash', near.keys) { (near['W1.2'][:origin][0] - 3099.02).abs < 0.001 && W.rows(W.read(near['W1.2'][:outer], near['W1.2'][:holes])[:openings]).size == 1 }

door = W.rows(W.read(near['W1.2'][:outer], near['W1.2'][:holes])[:openings])[0]
check('and keeps its width', door) { (door['to_mm'] - door['from_mm'] - 900).abs < 0.1 }
deep = plan([part('S1', 'slab', 0, 6000, 0, 4000, 'height_mm' => 150), SLAB, part('C1', 'column', 0, 200, 0, 200, 'base_mm' => -800), part('W1', 'wall', 200, 6000, 0, 200, 'base_mm' => -300)])
d = deep[:bodies].to_h { |x| [x[:id], [x[:origin][2], x[:depth]]] }
check('a column from its footing: a neck under the ground slab, the rest on it', d) { d['C1'] == [0, 3480] && d['C1.2'] == [-800, 650] && deep[:split]['C1'] == ['C1', 'C1.2'] }
check('a wall that starts below the slab is reported, not cut short', deep[:notes]) { deep[:notes].any? { |n| n.include?('starts below slab S1') } && deep[:bodies].find { |x| x[:id] == 'W1' }[:outer].map(&:last).max == 3780 }
sunk = bodies([part('S1', 'slab', 0, 6000, 0, 4000, 'height_mm' => 150, 'top_mm' => -50), SLAB, part('C1', 'column', 0, 200, 0, 200, 'base_mm' => -50)])
check('a column on a lower rough slab starts there') { sunk['C1'][:origin][2] == -50 && sunk['C1'][:depth] == 3530 }
low = plan([part('S2', 'slab', 0, 3000, 0, 4000, UP.merge('height_mm' => 120)), part('S3', 'slab', 3000, 6000, 0, 4000, UP.merge('height_mm' => 120, 'top_mm' => -50)), BEAM])
tops = low[:bodies].select { |x| x[:type] == 'beam' }.map { |x| [x[:id], x[:origin][0], x[:origin][2] + x[:depth]] }
check('a beam under slabs at two levels meets both', tops) { tops == [['B1', 0, 3480], ['B1.2', 3000, 3430]] && clashes(low[:bodies]).zero? }
open_side = plan([SLAB.merge('holes_mm' => [[[1000, 0], [3000, 0], [3000, 2000], [1000, 2000]]]), BEAM])
check('a beam beside a stair hole is full height there') { open_side[:split]['B1'].size == 3 && clashes(open_side[:bodies]).zero? }
wide = plan([SLAB, BEAM.merge('y_to' => 100), part('W1', 'wall', 0, 6000, 0, 200)])
check('a beam over part of the thickness of a wall is reported', wide[:notes]) { wide[:notes].any? { |n| n.include?('part of its thickness') } }

stair = bodies([SLAB.merge('holes_mm' => [[[1000, 1000], [3000, 1000], [3000, 3000], [1000, 3000]]]), part('W1', 'wall', 0, 6000, 1900, 2000)])
check('a wall in a stair hole keeps the height of the storey') { stair['S2'][:holes].size == 1 && stair['W1'][:outer].map(&:last).max == 3480 }
tall = P.read([SLAB.merge('holes_mm' => [[[1000, 1000], [3000, 1000], [3000, 3000], [1000, 3000]]]), part('R', 'slab', 0, 6000, 0, 4000, 'storey' => 3, 'height_mm' => 120), part('W1', 'wall', 0, 6000, 1900, 2000), part('C9', 'column', 1500, 1700, 2100, 2300)],
              [*STOREYS, { 'storey' => 3, 'base_mm' => 7020, 'top_mm' => 9000 }], { 'door_height_mm' => 2200, 'window_base_mm' => 900, 'window_height_mm' => 1400 }, [0, 0])[:bodies].to_h { |x| [x[:id], x] }
check('through a stair hole a wall or column does not grow into the next storeys', tall['C9']) { tall['W1'][:outer].map(&:last).max == 3480 && tall['C9'][:depth] == 3480 }
round = bodies([part('S2', 'slab', 0, 1, 0, 1, UP.merge('height_mm' => 100, 'points_mm' => [[500, 0], [4000, 0], [4000, 3000]]))])
check('a slab of any outline') { round['S2'][:origin][0, 2] == [500, 0] && round['S2'][:outer] == [[0, 0], [3500, 0], [3500, 3000]] }
check('own heights are kept') { bodies([SLAB, BEAM, part('W1', 'wall', 0, 6000, 0, 200, 'height_mm' => 1100)])['W1'][:outer].map(&:last).max == 1100 }
check('walls and columns alone stay as they were') { bodies([COLUMNS[2], part('W1', 'wall', 0, 6000, 0, 200)]).keys == %w[W1 C3] || bodies([COLUMNS[2], part('W1', 'wall', 0, 6000, 0, 200)]).keys == %w[C3 W1] }
check('unless fit is asked for') { bodies([COLUMNS[2], part('W1', 'wall', 0, 6000, 0, 200)], fit: true).keys.sort == %w[C3 W1 W1.2] }
check('fit: false leaves everything uncut') { bodies(house, fit: false).size == 9 }
narrow = plan([SLAB, part('C1', 'column', 1000, 1200, 0, 100), part('W1', 'wall', 0, 6000, 0, 200)])
check('a column that fills only part of the wall is reported', narrow[:notes]) { narrow[:notes].any? { |n| n.include?('C1') } && narrow[:split].empty? }

refused('a beam without a depth is asked about', /B1: needs height_mm.*do not guess/) { plan([BEAM.reject { |k, _| k == 'height_mm' }]) }
refused('a beam no deeper than its slab', /B1: only/) { plan([SLAB, BEAM.merge('height_mm' => 120)]) }
refused('a door that runs into a column', /D1: runs into a column/) { plan([SLAB, COLUMNS[2], part('W1', 'wall', 0, 6000, 0, 200), part('D1', 'door', 2500, 3400, 0, 200, 'in' => 'W1')]) }
puts 'structure fit: OK'
