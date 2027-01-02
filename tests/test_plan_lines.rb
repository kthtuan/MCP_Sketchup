# The lines of a storey for the sheet of the 2D panel. Without SketchUp: ruby tests/test_plan_lines.rb
%w[wall_openings bent_walls structure_fit create_walls plan_check plan_edit plan2d plan_sync plan_lines].each { |f| require_relative "../ai_sketch_bridge/#{f}" }
L = AISketchBridge::PlanLines

def check(label)
  raise "FAILED: #{label}" unless yield

  puts "ok - #{label}"
end

flat = [[0, 0, 100, true], [10, 0, 100, true], [10, 10, 100, true]]
check('a face under the cut stays whole') { L.below(flat, 1200).equal?(flat) }
slope = [[0, 0, 1000, true], [100, 0, 1400, true], [100, 50, 1400, true], [0, 50, 1000, true]]
check('a slope ends at the cut, without a line there') { L.below(slope, 1200.0) == [[0, 0, 1000, true], [50.0, 0.0, 1200, false], [50.0, 50.0, 1200, true], [0, 50, 1000, true]] }
check('nothing over the cut') { L.below(flat, 50).nil? }
side = [[0, 0, 0], [5000, 0, 0], [5000, 0, 3000], [0, 0, 3000]]
hole = [[1000, 0, 900], [2000, 0, 900], [2000, 0, 2000], [1000, 0, 2000]]
check('a wall side with a window is cut in two') { L.through([side, hole], 1200.0) == [[0.0, 0.0, 1000.0, 0.0], [2000.0, 0.0, 5000.0, 0.0]] }
box = [[0, 0, 5000, 0], [5000, 200, 5000, 0], [0, 200, 5000, 200], [0, 0, 0, 200.4]]
closed, open = L.rings(box + [[9000, 0, 9100, 0]])
check('the cut of a box closes, a lone piece stays a line') { closed.size == 1 && closed[0].size == 8 && open == [[9000, 0, 9100, 0]] }
check('two boxes that touch stay two or more outlines') { L.rings(box + box.map { |a, b, c, d| [a, b + 1000, c, d + 1000] })[0].size == 2 }
check('the hatch by tag') { [['m_brick#1', '4_wall'], ['m_concrete#1', '4_wall'], ['W1', '4_wall'], ['S. COLUMN'], ['m_wood', '4_wall'], ['7_doors', '4_wall'], ['Ghế']].map { |n| L.matter(n) } == %w[b c b c o o o] }
check('the section plane of the file says where to cut') { L.height(0, 3480, [1300, 5406, 2900]) == 1300 && L.height(3600, 6900, [1300]) == 4800 }
check('foundations are cut under the slab above') { L.height(-500, -200, [1300], -50) == -250 && L.height(-100, -40, [], 0) == -70 && L.height(0, 3480, [], 3600) == 1200 }
puts 'plan lines: OK'
