# Changes to the 2D plan from an AI client or a type file, without SketchUp: ruby tests/test_plan_edit.rb
%w[wall_openings structure_fit create_walls plan_check plan_edit plan2d].each { |f| require_relative "../ai_sketch_bridge/#{f}" }
E2 = AISketchBridge::PlanEdit
P2 = AISketchBridge::Plan2d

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

STOREY = { 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3400 }.freeze
def box(id, type, x0, x1, y0, y1, more = {})
  { 'id' => id, 'type' => type, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1 }.merge(more)
end

doc, did = E2.merge(nil, 'storeys' => [STOREY], 'grids' => [{ 'id' => 'A', 'axis' => 'y', 'at' => 0 }],
                         'add' => [box('W1', 'wall', 0, 5000, 0, 200), box('W2', 'wall', 0, 150, 200, 4000), { 'id' => 'D1', 'type' => 'door', 'in' => 'W1', 'x_from' => 1000, 'x_to' => 1900, 'height_mm' => 2200 }])
check('a drawing from nothing', did) { did == { 'added' => %w[W1 W2 D1], 'changed' => [], 'removed' => [] } && doc['storeys'][0]['name'] == 'Tầng 1' }
door = doc['parts'].find { |p| p['id'] == 'D1' }
check('a door takes the depth and storey of its wall') { door.values_at('y_from', 'y_to', 'storey') == [0, 200, 1] }
check('every part has a type, made from its sizes', doc['types']) { doc['parts'].map { |p| p['kind'] } == ['Tường 200', 'Tường 150', 'Cửa 900x2200'] && doc['types']['door'] == [{ 'id' => 'Cửa 900x2200', 'name' => 'Cửa 900x2200', 'wide' => 900, 'height' => 2200 }] }
check('the panel can build it') { P2.bodies(doc)[0].map { |b| b[:id] } == %w[W1 W2] }

wide, did = E2.merge(doc, 'change' => [{ 'id' => 'W1', 'y_to' => 100 }, { 'id' => 'D1', 'x_to' => 1800 }], 'remove' => ['W2'])
check('a change keeps the rest, the door follows its wall') { wide['parts'].map { |p| p.values_at('id', 'y_to', 'kind') } == [['W1', 100, 'Tường 100'], ['D1', 100, 'Cửa 800x2200']] && did['removed'] == ['W2'] }
check('the drawing it started from is untouched') { doc['parts'].size == 3 && doc['parts'][0]['y_to'] == 200 }
check('a wall takes its openings with it') { E2.merge(doc, 'remove' => ['W1'])[1]['removed'].sort == %w[D1 W1] }
kinds = E2.merge(doc.merge('types' => { 'wall' => [{ 'id' => 'gach', 'name' => 'Gạch 200', 'thick' => 200 }] }), 'add' => [box('W3', 'wall', 0, 900, 900, 1100)])[0]
check('a type of the company with the same size is used') { kinds['parts'].last['kind'] == 'gach' }
hole = E2.merge(doc, 'storeys' => [{ 'storey' => 2, 'base_mm' => 3520, 'top_mm' => 6800 }], 'add' => [{ 'id' => 'SL', 'type' => 'slab', 'storey' => 2, 'height_mm' => 120, 'points_mm' => [[0, 0], [5000, 0], [5000, 4000]] }])[0]
check('a slab by its outline') { hole['parts'].last.values_at('x_from', 'x_to', 'y_to') == [0, 5000, 4000] && P2.bodies(hole)[0].size == 3 }

refused('no change at all', /at least one/) { E2.merge(doc, {}) }
refused('an id that is taken', /W1 is already/) { E2.merge(doc, 'add' => [box('W1', 'wall', 0, 1, 0, 1)]) }
refused('a part that is not there', /No part with id W9/) { E2.merge(doc, 'change' => [{ 'id' => 'W9' }]) }
refused('a door without a height', /D2: needs height_mm.*do not guess/) { E2.merge(doc, 'add' => [{ 'id' => 'D2', 'type' => 'door', 'in' => 'W1', 'x_from' => 3000, 'x_to' => 3900 }]) }
refused('a door outside its wall', /D1: does not lie in wall W1/) { E2.merge(doc, 'change' => [{ 'id' => 'D1', 'x_to' => 6000 }]) }
refused('an unknown key', /Unknown key in add: colour/) { E2.merge(doc, 'add' => [box('W4', 'wall', 0, 1, 0, 1, 'colour' => 1)]) }
refused('no storeys', /no storeys/) { E2.merge(nil, 'add' => [box('W1', 'wall', 0, 5000, 0, 200)]) }

text = E2.types_file(doc['types'])
check('a type file reads back') { E2.read_types(text)['door'] == doc['types']['door'] && E2.read_types("\uFEFF#{text}")['wall'].size == 2 }
types, new, kept = E2.add_types(doc['types'], 'wall' => [{ 'id' => 'Tường 200', 'name' => 'Tường 200', 'thick' => 220 }, { 'id' => 'Tường 300', 'name' => 'Tường 300', 'thick' => 300 }])
check('types of the file join, those of the drawing keep their sizes') { new == 1 && kept == ['Tường 200'] && types['wall'].map { |t| t['thick'] } == [200, 150, 300] }
refused('another file', /không phải/) { E2.read_types('{"a":1}') }
refused('a type without a size', /hỏng/) { E2.read_types('{"format":"ai-sketch-plan-types","types":{"wall":[{"name":"x"}]}}') }
left = AISketchBridge::PlanEdit.still_there({ 'parts' => [{ 'id' => 'W1' }], 'grids' => [] }, 'change' => [{ 'id' => 'W1' }, { 'id' => 'W2' }], 'remove' => ['W3'])
check('changes to parts the user removed meanwhile fall away') { left == { 'change' => [{ 'id' => 'W1' }], 'remove' => [] } }
lot = [{ 'storey' => 1, 'path' => 'E:\\bv\\nha.dxf', 'origin_mm' => [20_000, 5000], 'region_mm' => { 'min_mm' => [18_800, 3800], 'max_mm' => [26_200, 21_200] } }]
under, did = E2.merge(nil, 'storeys' => [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3400 }], 'underlays' => lot)
check('a drawing goes under a storey of an empty panel') { did['underlays'] == [1] && under['under'] == [{ 'storey' => 1, 'path' => 'E:/bv/nha.dxf', 'name' => 'nha.dxf', 'page' => 1, 'x' => -20_000, 'y' => -5000, 'mm' => 1, 'clip' => [18_800, 3800, 26_200, 21_200] }] }
under, = E2.merge(under, 'underlays' => [{ 'storey' => 1, 'path' => 'E:/bv/nha.pdf', 'page' => 3, 'print_scale' => 100 }])
check('another one takes its place') { under['under'].map { |u| u.values_at('name', 'page', 'print', 'clip') } == [['nha.pdf', 3, 100, nil]] }
refused('a drawing for a storey that is not there', /storey 5/) { E2.merge(doc, 'underlays' => [{ 'storey' => 5, 'path' => 'E:/a.dxf' }]) }
refused('a file of another kind', /full path/) { E2.merge(doc, 'underlays' => [{ 'storey' => 1, 'path' => 'E:/a.exe' }]) }
read = { 'door_height_mm' => 2200, 'window_height_mm' => 1400, 'window_sill_mm' => 900 }
site = { 'storey' => 1, 'path' => 'E:/a.dwg', 'origin_mm' => [9_100_000, -700_000], 'region_mm' => { 'min_mm' => [9_098_000, -702_000], 'max_mm' => [9_160_000, -660_000] }, 'read' => read }
under, = E2.merge(doc, 'underlays' => [site])
check('a plan 9 km from zero, and what is only asked for is not kept') { under['under'][0].values_at('x', 'clip') == [-9_100_000, [9_098_000, -702_000, 9_160_000, -660_000]] && !under['under'][0].key?('read') }
refused('heights are asked for, not guessed', /window_sill_mm. Ask the user/) { E2.merge(doc, 'underlays' => [site.merge('read' => read.slice('door_height_mm', 'window_height_mm'))]) }
refused('a picture cannot be read', /dxf or .dwg/) { E2.merge(doc, 'underlays' => [site.merge('path' => 'E:/a.pdf')]) }
many = (0...4000).flat_map { |i| [box("W#{i + 10}", 'wall', 0, 5000, i * 400 - 800_000, i * 400 - 799_900), { 'id' => "D#{i + 10}", 'type' => 'door', 'in' => "W#{i + 10}", 'x_from' => 1000, 'x_to' => 1900, 'height_mm' => 2200 }] }
t = Time.now
big, = E2.merge(nil, 'storeys' => [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3400 }], 'add' => many)
check('eight thousand parts in a few seconds', Time.now - t) { big['parts'].size == 8000 && Time.now - t < 8 }
puts 'plan edit: OK'
