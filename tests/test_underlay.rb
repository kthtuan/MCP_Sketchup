# frozen_string_literal: true

# The drawing under the 2D plan, without SketchUp: ruby tests/test_underlay.rb
# The drawings are synthetic and written by this test.
require 'json'
require 'tmpdir'
%w[wall_openings structure_fit create_walls plan_check plan_edit plan2d geometry drawing plan_reader sheet_plans underlay].each { |f| require_relative "../ai_sketch_bridge/#{f}" }
U = AISketchBridge::Underlay

def check(label)
  raise "FAILED: #{label}" unless yield

  puts "ok - #{label}"
end

def raises(label, words)
  yield
rescue ArgumentError => e
  check("#{label} (#{e.message[0, 60]})") { e.message.include?(words) }
else
  raise "FAILED: #{label}"
end

def dxf(*pairs)
  pairs.flatten.each_slice(2).map { |c, v| "#{c.to_s.rjust(3)}\n#{v}\n" }.join
end

def line(layer, a, b)
  [0, 'LINE', 8, layer, 10, a[0], 20, a[1], 11, b[0], 21, b[1]]
end

# A house of 6000 x 5000 with walls of 200, a door of 900 in the front wall, a window of 1200 in the back wall.
# Its front-left corner lies at 500000, 300000: drawings are seldom at zero.
OX = 500_000
OY = 300_000
def at(x, y)
  [OX + x, OY + y]
end

def house
  walls = [[[0, 0], [2000, 0]], [[2900, 0], [6000, 0]], [[6000, 0], [6000, 5000]], [[6000, 5000], [4200, 5000]], [[3000, 5000], [0, 5000]], [[0, 5000], [0, 0]],
           [[200, 200], [2000, 200]], [[2900, 200], [5800, 200]], [[5800, 200], [5800, 4800]], [[5800, 4800], [4200, 4800]], [[3000, 4800], [200, 4800]], [[200, 4800], [200, 200]],
           [[2000, 0], [2000, 200]], [[2900, 0], [2900, 200]], [[3000, 4800], [3000, 5000]], [[4200, 4800], [4200, 5000]]]
  walls.flat_map { |a, b| line('A-TUONG', at(*a), at(*b)) } +
    [3000, 4200].each_cons(2).flat_map { |a, b| [4800, 4900, 5000].flat_map { |y| line('A-CUASO', at(a, y), at(b, y)) } } +
    [0, 'INSERT', 8, 'A-CUADI', 2, 'CUA 900', 10, OX + 2000, 20, OY + 200] +
    [0, 'TEXT', 8, 'A-CHU', 10, OX + 2500, 20, OY + 2500, 40, 200, 1, 'PHÒNG KHÁCH']
end

BLOCK = [0, 'BLOCK', 2, 'CUA 900', 10, 0, 20, 0, 0, 'LINE', 8, '0', 10, 0, 20, 0, 11, 0, 21, 900,
         0, 'ARC', 8, '0', 10, 0, 20, 0, 40, 900, 50, 0, 51, 90, 0, 'ENDBLK'].freeze

def file(dir, name, body, unit: 4, blocks: BLOCK, layers: [])
  path = File.join(dir, name)
  File.write(path, dxf([0, 'SECTION', 2, 'HEADER', 9, '$ACADVER', 1, 'AC1027', 9, '$INSUNITS', 70, unit, 0, 'ENDSEC'],
                       [0, 'SECTION', 2, 'TABLES', 0, 'TABLE', 2, 'LAYER', layers, 0, 'ENDTAB', 0, 'ENDSEC'],
                       [0, 'SECTION', 2, 'BLOCKS', blocks, 0, 'ENDSEC'], [0, 'SECTION', 2, 'ENTITIES', body, 0, 'ENDSEC', 0, 'EOF']))
  path
end

Dir.mktmpdir do |dir|
  path = file(dir, 'nha.dxf', house, layers: [0, 'LAYER', 2, 'A-CHU', 70, 0, 62, -7])
  sheet = U.open(nil, path)
  check('the sheet starts at the corner of the drawing') { sheet['base'] == [OX, OY] && sheet['size'] == [6000.0, 5000.0] }
  layers = sheet['layers'].to_h { |l| [l['name'], l['segs']] }
  check('one list of lines per layer') { layers.keys == %w[A-CUADI A-CUASO A-TUONG] && layers['A-TUONG'].size == 16 * 4 }
  check('a block is drawn where it stands, on the layer it is on') { layers['A-CUADI'][0, 4] == [2000.0, 200.0, 2000.0, 1100.0] && layers['A-CUADI'][-2, 2] == [2000.0, 1100.0] }
  check('texts come along') { sheet['texts'] == [['PHÒNG KHÁCH', 2500.0, 2500.0, 200.0, 0.0, 0, 'A-CHU']] }
  parts = U.pieces(sheet)
  check('the pieces add up') { parts[0]['layers'].all? { |l| l['segs'].empty? } && parts[1..].sum { |p| p['segs'].size } == layers.values.sum(&:size) }
  File.write(ENV['UNDERLAY_JSON'], JSON.generate(parts)) if ENV['UNDERLAY_JSON']

  bent = file(dir, 'cong.dxf', [0, 'LWPOLYLINE', 8, 'X', 90, 2, 70, 0, 10, 0, 20, 0, 42, 1, 10, 1000, 20, 0], blocks: [])
  arc = U.open(nil, bent)
  check('a bulge is drawn as its arc') { arc['base'] == [0.0, -500.0] && arc['size'] == [1000.0, 500.0] }
  down = file(dir, 'lom.dxf', [0, 'LWPOLYLINE', 8, 'X', 90, 2, 70, 0, 10, 0, 20, 0, 42, -1, 10, 1000, 20, 0], blocks: [])
  check('and a bulge the other way too') { U.open(nil, down)['size'] == [1000.0, 500.0] }
  metres = file(dir, 'met.dxf', line('X', [0, 0], [6, 2]), unit: 6, blocks: [])
  check('metres become millimetres') { U.open(nil, metres)['size'] == [6000.0, 2000.0] }

  plan = { 'version' => 1, 'types' => {}, 'grids' => [], 'parts' => [], 'storeys' => [{ 'storey' => 1, 'base_mm' => 0, 'top_mm' => 3480 }] }
  item = { 'storey' => 1, 'path' => path, 'x' => -OX + 100, 'y' => -OY, 'mm' => 1 }
  sizes = { 'door' => { 'height_mm' => 2200 }, 'window' => { 'height_mm' => 1400, 'base_mm' => 900 } }
  view = [-1000, -1000, 8000, 7000]
  add, = U.walls(nil, item, plan, view, sizes)
  door = add.find { |p| p['type'] == 'door' }
  check('walls, the door and the window are read where the sheet lies') do
    add.group_by { |p| p['type'] }.transform_values(&:size) == { 'wall' => 4, 'door' => 1, 'window' => 1 } && door.values_at('x_from', 'x_to', 'height_mm') == [2100, 3000, 2200]
  end
  merged, = AISketchBridge::PlanEdit.merge(plan, 'add' => add)
  check('the panel can take them') { AISketchBridge::WallPlan.read(merged['parts'].map { |p| p.reject { |k, _| k == 'kind' } }, merged['storeys'], {}, [0, 0], fit: true)[:bodies].size == 4 }
  raises('what is drawn already is not read twice', 'không có tường') { U.walls(nil, item, merged, view, sizes) }
  other = { 'id' => 'W1', 'type' => 'wall', 'storey' => 2, 'x_from' => 0, 'x_to' => 10, 'y_from' => 0, 'y_to' => 10 }
  again, = U.walls(nil, item, plan.merge('parts' => [other]), view, sizes)
  check('ids that are taken are left alone') { again.none? { |p| p['id'] == 'W1' } && again.select { |p| p['in'] }.all? { |p| again.any? { |w| w['id'] == p['in'] } } }
  raises('nothing in view', 'Không thấy cặp nét') { U.walls(nil, item, plan, [20_000, 0, 30_000, 9000], sizes) }
  raises('a sheet at the wrong scale is said', 'phóng') { U.walls(nil, item.merge('mm' => 2, 'x' => -2 * OX, 'y' => -2 * OY), plan, [-1000, -1000, 13_000, 11_000], sizes) }

  # What an AI client asks for with read: the parts go in without passing through it.
  P2 = AISketchBridge::Plan2d
  def P2.stored(*) = @stored
  def P2.check(doc) = bodies(doc) # the solids themselves need SketchUp
  P2.instance_variable_set(:@stored, nil)
  heights = { 'door_height_mm' => 2100, 'window_height_mm' => 1500, 'window_sill_mm' => 800, 'layer_roles' => { 'wall' => ['A-TUONG'] } }
  ops = { 'storeys' => plan['storeys'], 'underlays' => [{ 'storey' => 1, 'path' => path, 'origin_mm' => [OX, OY], 'read' => heights }] }
  before, did = AISketchBridge::PlanEdit.merge(nil, ops)
  sent, full, did = P2.read_for_client(nil, ops, before, did)
  check('the plugin reads a floor for an AI client') do
    did['read'] == [{ 'storey' => 1, 'wall' => 4, 'door' => 1, 'window' => 1 }] && did['left_out'] == [] && did['underlays'] == [1] && did['added'].size == 6 &&
      full['parts'].find { |p| p['type'] == 'window' }.values_at('x_from', 'base_mm', 'height_mm') == [3000, 800, 1500]
  end
  check('the layers the client named are kept for reading again') { full['under'][0]['roles'] == { 'wall' => ['A-TUONG'] } }
  check('what the user takes later is the parts, not the reading') { sent['add'].size == 6 && !sent['underlays'][0].key?('read') && AISketchBridge::PlanEdit.merge(nil, sent)[0] == full }

  dense = [[0, 0, 5000, 0], [0, 0, 0, 5000]].flat_map { |q| line('T', q[0, 2], q[2, 2]) } + (0...25).flat_map { |i| [0, 'INSERT', 8, 'BEP', 2, 'VOI', 10, i * 100, 20, 100] }
  tap = [0, 'BLOCK', 2, 'VOI', 10, 0, 20, 0, *(0...12_500).flat_map { |i| line('0', [i % 20, i % 7], [i % 20 + 5, i % 7 + 5]) }, 0, 'ENDBLK']
  sheet = U.open(nil, file(dir, 'day.dxf', dense, blocks: tap))
  check('a sheet with too many strokes loses the smallest and says so') { sheet['left_out_mm'] == 30 && sheet['size'] == [5000.0, 5000.0] && sheet['layers'].map { |l| l['name'] } == ['T'] }

  room = ->(x) { [[[0, 0], [6000, 0]], [[6000, 0], [6000, 5000]], [[6000, 5000], [0, 5000]], [[0, 5000], [0, 0]], [[200, 200], [5800, 200]], [[5800, 200], [5800, 4800]], [[5800, 4800], [200, 4800]], [[200, 4800], [200, 200]]].flat_map { |a, b| line('A-TUONG', [a[0] + x, a[1]], [b[0] + x, b[1]]) } }
  mute = U.plan_list(nil, file(dir, 'cam.dxf', room.(0) + room.(20_000), blocks: []))
  check('the panel does not guess floors when the file has no text') { mute['blind'] && mute['plans'].map { |p| p['floors'] } == ['', ''] }
  told = U.plan_list(nil, file(dir, 'co-ten.dxf', room.(0) + room.(20_000) + [0, 'TEXT', 8, 'CHU', 10, 1000, 20, -1500, 40, 400, 1, 'MẶT BẰNG TẦNG 1', 0, 'TEXT', 8, 'CHU', 10, 21_000, 20, -1500, 40, 400, 1, 'MẶT BẰNG TẦNG 2'], blocks: []))
  check('with titles it does') { !told['blind'] && told['plans'].map { |p| p['floors'] } == ['Tầng 1', 'Tầng 2'] }

  # The list of the panel as the user filled it in.
  two = File.join(dir, 'co-ten.dxf')
  start = { 'storeys' => [{ 'storey' => 1, 'name' => 'Tầng 1', 'base_mm' => 0, 'top_mm' => 3480 }, { 'storey' => 2, 'name' => 'Tầng 2', 'base_mm' => 3600, 'top_mm' => 6880 }], 'parts' => [], 'under' => [{ 'storey' => 1, 'path' => two }] }
  rows = ->(*names) { names.each_with_index.map { |n, i| { 'floors' => n, 'clip' => told['plans'][i]['clip'] } } }
  laid = U.lay_out(nil, two, rows.('Hầm B1', 'Tầng 2-3'), start)
  check('names go to storeys, basements under the first floor') do
    laid['storeys'].map { |f| f.values_at('storey', 'name', 'base_mm') } == [[1, 'Hầm B1', -3600.0], [2, 'Tầng 1', 0], [3, 'Tầng 2', 3600], [4, 'Tầng 3', 7000.0]] && laid['list'].map { |u| [u['storey'], u['x']] } == [[1, 0.0], [3, -20_000.0], [4, -20_000.0]]
  end
  tower = U.lay_out(nil, two, rows.('Tầng 1', 'Tầng 5-33'), start)
  check('a typical floor is one storey') { tower['storeys'].map { |f| f.values_at('name', 'floors', 'pitch_mm') }.last == ['Tầng 5-33', 29, 3600.0] && tower['storeys'].size == 5 && tower['list'].map { |u| u['storey'] } == [1, 5] }
  again = U.lay_out(nil, two, rows.('Mái', '5-33'), start.merge('storeys' => tower['storeys'], 'under' => [{ 'storey' => 5, 'path' => two, 'clip' => [0, 0, 1, 1] }]))
  check('laid out again it stays one, the roof stands on its last floor') { again['storeys'].size == 6 && again['storeys'].last.values_at('name', 'base_mm') == ['Mái', tower['storeys'].last['base_mm'] + 29 * 3600] }
  check('a name that is no floor points at its row') { U.lay_out(nil, two, rows.('Tầng 1', 'Phòng 3'), start).then { |r| r['row'] == 1 && r['why'].include?('Phòng 3') } }
  check('so does a floor that is there twice') { U.lay_out(nil, two, rows.('1-3', 'T2'), start).then { |r| r['row'] == 1 && r['why'].include?('Tầng 2') } }
  raises('nothing filled in', 'ít nhất một') { U.lay_out(nil, two, rows.('', 'bỏ qua'), start) }
  by_hand = U.lay_out(nil, two, [{ 'floors' => '1', 'clip' => told['plans'][0]['clip'] }, { 'floors' => '2', 'clip' => [19_000, -1000, 27_000, 6000] }], start)
  check('a plan marked by hand lies over the others too') { by_hand['list'][1].values_at('x', 'y', 'sure', 'clip') == [-20_000.0, 0.0, true, [19_000, -1000, 27_000, 6000]] }

  # A DWG goes through AutoCAD when there is one. Here a script plays AutoCAD.
  dwg = File.join(dir, 'nha.dwg')
  File.binwrite(dwg, "AC1032#{dir}")
  runs = 0
  U.define_singleton_method(:autocad) { 'C:/accoreconsole.exe' }
  U.define_singleton_method(:to_dxf) { |_, from, work| (runs += 1) && from == dwg && FileUtils.cp(two, File.join(work, 'sheet.dxf')) }
  U.define_singleton_method(:import) { |*| raise 'SketchUp must not read it' }
  check('a DWG keeps its texts by way of AutoCAD') { U.plan_list(nil, dwg)['plans'].map { |p| p['floors'] } == ['Tầng 1', 'Tầng 2'] }
  U.instance_variable_set(:@dwg, nil)
  check('and is not converted twice') { U.drawing(nil, dwg)[:file]['name'] == 'nha.dwg' && runs == 1 }
  U.open(nil, dwg)
  %i[@dwg @plans].each { |v| U.instance_variable_set(v, nil) }
  U.define_singleton_method(:drawing) { |*| raise 'not needed again' }
  check('opened again it needs neither AutoCAD nor the drawing') { U.open(nil, dwg)['kind'] == 'lines' && U.plan_list(nil, dwg)['plans'].map { |p| p['floors'] } == ['Tầng 1', 'Tầng 2'] }
  U.singleton_class.send(:remove_method, :drawing)
  load File.expand_path('../ai_sketch_bridge/underlay.rb', __dir__)
  U.define_singleton_method(:autocad) { 'C:/accoreconsole.exe' }
  File.binwrite(dwg, "AC1032 #{dir}")
  U.define_singleton_method(:to_dxf) { |*| nil }
  U.define_singleton_method(:import) { |*| { entities: [], blocks: {}, scale: 1.0 } }
  check('SketchUp reads it when AutoCAD could not') { U.drawing(nil, dwg)[:entities] == [] }

  tight = [{ 'id' => 'W1', 'type' => 'wall', 'x_from' => 0, 'x_to' => 3000, 'y_from' => 0, 'y_to' => 200 }, { 'id' => 'W2', 'type' => 'wall', 'x_from' => 0, 'x_to' => 200, 'y_from' => 200, 'y_to' => 600 }]
  doors = [{ 'id' => 'D1', 'type' => 'door', 'in' => 'W1', 'x_from' => 2100, 'x_to' => 3000, 'y_from' => 0, 'y_to' => 200 }, { 'id' => 'D2', 'type' => 'door', 'in' => 'W2', 'x_from' => 0, 'x_to' => 200, 'y_from' => 200, 'y_to' => 600 }]
  kept, notes = U.keep_ends(tight + doors)
  check('a door at the end of its wall leaves a little of it, one without room is said') { kept.size == 3 && kept[2]['x_to'] == 2990 && notes.size == 1 && notes[0].include?('D2') }

  # A SketchUp matrix turned by 90 degrees and mirrored, 10 inches to the right.
  put = U.insert('A', '0', [0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 10, 0, 0, 1])
  check('a mirrored block of a DWG lands in place') do
    got = AISketchBridge::Drawing.transform_point([100, 0], put, [0, 0]) + AISketchBridge::Drawing.transform_point([0, 100], put, [0, 0])
    got.zip([254, 100, 354, 0]).all? { |a, b| (a - b).abs < 1e-6 }
  end
  p = [[0, 0], [200, 0], [200, 400], [0, 400], [900, 0]].each_with_index.map { |q, i| [i, q] }
  turned = [[[300.0, 40.0], 90.0, 1.0, 1.0], [[-20.0, 5.0], 33.0, -1.5, 0.5]].map { |q, a, sx, sy| { p: q, rot: a, sx: sx, sy: sy } }
  check('a block within a block lands where two steps take it') do
    d = AISketchBridge::Drawing
    one = d.mover(d.moving(d.moving(nil, turned[0], [7, 9]), turned[1], [3, 4])).([11, 13])
    two = d.transform_point(d.transform_point([11, 13], turned[1], [3, 4]), turned[0], [7, 9])
    one.zip(two).all? { |a, b| (a - b).abs < 1e-6 }
  end
  loose = [[0, 1], [2, 1], [2, 3], [3, 0]].map { |i, j| ['COT', p[i], p[j]] } + [['COT', p[4], [9, [900, 900]]], ['TUONG', p[0], p[1]]]
  out = U.outlines(loose)
  check('loose edges of a DWG become an outline again') { out.map { |e| [e[:type], e[:layer]] } == [%w[POLYLINE COT], %w[LINE COT], %w[LINE TUONG]] && out[0][:pts] == [[0, 0], [200, 0], [200, 400], [0, 400]] }
  check('what was unclear is said in Vietnamese') { U.said('Openings read from unclear lines: D1, S2.', 'D1' => 'D7') == 'Cửa đọc từ nét chưa rõ: D7, S2.' }
  check('dashed walls too') { U.said('2 pieces of wall are drawn dashed and were not read: x 10..20 y -5..9; x 1..2 y 3..4. Ask the user.') == '2 đoạn tường, vách vẽ nét đứt chưa đọc, đoạn dài nhất ở x 10..20 y -5..9. Có thể là vách của tầng trên.' }
  check('and windows without a wall') { U.said('4 window frames stand in no wall and were not read: x 10..20 y -5..9; x 1..2 y 3..4. Show them.') == '4 cửa sổ nằm ngoài tường nên chưa đọc, cái đầu ở x 10..20 y -5..9. Cần vẽ đoạn tường chứa nó.' }
  check('other notes stay with the AI') { U.said('Heights, sills and head heights are not in a floor plan.').nil? }
  raises('other files are refused', 'DXF, DWG') { U.open(nil, File.join(dir, 'a.txt')) }
  raises('a missing file is named', 'mat.png') { U.open(nil, File.join(dir, 'mat.png')) }
  png = File.join(dir, 'anh.png')
  File.binwrite(png, 'x')
  check('a picture comes as data') { U.open(nil, png) == { 'kind' => 'picture', 'data' => 'data:image/png;base64,eA==' } }
  check('files on other computers wait for a click') { U.elsewhere?('\\\\may-chu\\bv.dxf') && !U.elsewhere?('E:/bv.dxf') }
end
puts 'underlay: OK'
