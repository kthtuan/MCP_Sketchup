# The 2D plan without SketchUp: ruby tests/test_plan2d.rb
%w[wall_openings structure_fit create_walls plan_check plan_edit plan2d].each { |f| require_relative "../ai_sketch_bridge/#{f}" }
P2 = AISketchBridge::Plan2d

def check(label)
  raise "FAILED: #{label}" unless yield

  puts "ok - #{label}"
end

def part(id, type, x0, x1, y0, y1, more = {})
  { 'id' => id, 'type' => type, 'kind' => 'any', 'storey' => 1, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1 }.merge(more)
end

def doc(*more)
  { 'version' => 1, 'types' => {}, 'grids' => [{ 'id' => '1', 'axis' => 'x', 'at' => 0 }],
    'storeys' => [{ 'storey' => 1, 'name' => 'Tầng 1', 'base_mm' => 0, 'top_mm' => 3480 }, { 'storey' => 2, 'name' => 'Tầng 2', 'base_mm' => 3600, 'top_mm' => 6900 }],
    'parts' => [part('W1', 'wall', -100, 6100, -100, 100), part('W2', 'wall', -100, 100, 100, 4000),
                part('D1', 'door', 1000, 1900, -100, 100, 'in' => 'W1', 'height_mm' => 2200), *more] }
end

def prints(doc)
  P2.bodies(doc)[0].to_h { |b| [b[:id], P2.print_of(b)] }
end

first = prints(doc)
check('the drawing of the panel is read as it is') { first.keys == %w[W1 W2] }
check('an empty drawing is no error') { P2.bodies(doc.merge('parts' => [])) == [[], []] }
check('the first build draws everything') { P2.steps(first, {}, [], '') == { draw: %w[W1 W2], erase: [], gone: [] } }
check('nothing changed, nothing drawn') { P2.steps(prints(doc), first, [], '') == { draw: [], erase: [], gone: [] } }
wider = doc
wider['parts'][2]['x_to'] = 2000
check('a wider door draws only its wall') { P2.steps(prints(wider), first, [], '')[:draw] == ['W1'] }
split = prints(doc(part('C1', 'column', 2900, 3100, -100, 100), part('SL1', 'slab', -100, 6100, -100, 4000, 'storey' => 2, 'height_mm' => 120)))
steps = P2.steps(split, first, [], '')
check('a column cuts its wall in two') { (%w[W1 W1.2 C1 SL1] - steps[:draw]).empty? && steps[:erase].include?('W1') }
check('taken out again, its pieces go too') { P2.steps(first, split, [], '')[:gone].sort == ['C1', 'SL1', 'W1.2'] }
check('a part changed by hand is kept') { P2.steps(prints(wider), first, ['W1'], 'keep') == { draw: [], erase: [], gone: [] } }
check('a part changed by hand is drawn again on request') { P2.steps(first, first, ['W2'], 'replace') == { draw: ['W2'], erase: ['W2'], gone: [] } }
check('a part changed by hand is not erased when kept') { P2.steps(first.slice('W1'), first, ['W2'], 'keep')[:gone] == [] }
check('columns cut walls without a slab or beam') { prints(doc(part('C1', 'column', 2900, 3100, -100, 100))).keys.sort == %w[C1 W1 W1.2 W2] }
begin
  P2.bodies(doc(part('C1', 'column', 1400, 1600, -100, 100)))
  raise 'FAILED: a column in a door was accepted'
rescue ArgumentError => e
  check('a column in a door is said in Vietnamese') { P2.said(e.message) == 'Chưa dựng được. D1: đang đè lên cột. Dời cửa hoặc dời cột.' }
end
moved = AISketchBridge::PlanCheck.differences({ 'box' => [0, 0, 0, 10, 10, 10], 'openings' => [] }, { box: [0, 500, 0, 10, 510, 10], openings: nil })
check('so is what was changed by hand') { P2.said(moved.join('; ')) == 'mặt trước +500 mm; mặt sau +500 mm' }
puts 'plan2d: OK'
