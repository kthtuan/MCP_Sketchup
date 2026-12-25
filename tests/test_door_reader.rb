# What is read from a door file: the doors in it, their leaves, glass and colour, and the type that
# comes closest. ruby tests/test_door_reader.rb
module AISketchBridge; end
require_relative '../ai_sketch_bridge/company_doors'
require_relative '../ai_sketch_bridge/door_reader'
require 'tmpdir'
AISketchBridge::CompanyDoors.home = Dir.mktmpdir
R = AISketchBridge::DoorReader

def check(label, ok, detail = nil)
  raise "FAILED: #{label} #{detail.inspect}" unless ok

  puts "ok - #{label}"
end

BROWN = [122, 86, 58].freeze
GREY = [58, 60, 63].freeze

def box(x0, x1, y0, y1, z0, z1, rgb = BROWN, glass: false)
  at = ->(*p) { p.map { |i| [[x0, x1][i & 1], [y0, y1][i >> 1 & 1], [z0, z1][i >> 2 & 1]].map(&:to_f) } }
  [[0, 1, 3, 2], [4, 5, 7, 6], [0, 1, 5, 4], [2, 3, 7, 6], [0, 2, 6, 4], [1, 3, 7, 5]].map { |c| { loops: [at.(*c)], glass: glass, look: nil, rgb: rgb } }
end

def frame(x, w, h, rgb = BROWN, side = 50)
  box(x, x + side, 0, 100, 0, h, rgb) + box(x + w - side, x + w, 0, 100, 0, h, rgb) + box(x + side, x + w - side, 0, 100, h - side, h, rgb)
end

# A leaf with stiles round one pane, bars across it when given.
def glazed(x0, x1, z0, z1, rgb, y: 30, foot: 100, bars: 0)
  parts = box(x0, x0 + 90, y, y + 40, z0, z1, rgb) + box(x1 - 90, x1, y, y + 40, z0, z1, rgb) + box(x0 + 90, x1 - 90, y, y + 40, z0, z0 + foot, rgb) + box(x0 + 90, x1 - 90, y, y + 40, z1 - 90, z1, rgb)
  bars.times { |i| parts += box(x0 + 90, x1 - 90, y, y + 40, z0 + foot + (i + 1) * 400, z0 + foot + (i + 1) * 400 + 25, rgb) }
  parts + box(x0 + 90, x1 - 90, y + 15, y + 21, z0 + foot, z1 - 90, [200, 220, 230], glass: true)
end

def flat(x = 0) = frame(x, 900, 2200) + box(x + 53, x + 847, 30, 70, 8, 2147)
def pair(x = 0) = frame(x, 1800, 2200, GREY) + glazed(x + 53, x + 898, 8, 2147, GREY) + glazed(x + 901, x + 1747, 8, 2147, GREY)
floor = [{ loops: [[[-200.0, -900.0, 0.0], [5000.0, -900.0, 0.0], [5000.0, 50.0, 0.0], [-200.0, 50.0, 0.0]]], glass: false, look: nil, rgb: nil }]
seen = ->(faces, name = 'mau.skp') { R.read(faces, name).map { |d| d.values_at('type', 'leaves', 'width_mm', 'height_mm') } }

check('one flat door', seen.(flat) == [['wood_flat', 1, 900, 2200]], seen.(flat))
row = R.read(flat + pair(1200) + floor, '2 CÁNH CỬA ĐI.skp')
check('two doors side by side, a plate under both', row.map { |d| d.values_at('type', 'leaves', 'width_mm') } == [['wood_flat', 1, 900], ['alu_door', 2, 1800]], row)
check('each with its place in the file', row.map { |d| d['piece_mm'] } == [[0, 0, 900, 100], [1200, 0, 3000, 100]], row.map { |d| d['piece_mm'] })
turned = (flat + pair(1200)).map { |f| f.merge(loops: f[:loops].map { |l| l.map { |x, y, z| [-y, x, z] } }) }
check('also drawn along y', seen.(turned) == [['wood_flat', 1, 900, 2200], ['alu_door', 2, 1800, 2200]], seen.(turned))
check('colour of the leaf', row[0]['options']['materials']['leaf'] == { 'name' => 'Mau_7A563A', 'rgb' => BROWN })
foot = frame(0, 900, 2200, GREY) + glazed(53, 847, 8, 2147, GREY, foot: 700)
check('a solid foot', seen.(foot)[0][0] == 'alu_door_kick', seen.(foot))
bars = frame(0, 900, 2200) + glazed(53, 847, 8, 2147, BROWN, bars: 4)
check('glazing bars', seen.(bars)[0][0] == 'wood_glass_bars', seen.(bars))
slide = frame(0, 1800, 2200, GREY) + glazed(53, 940, 8, 2147, GREY, y: 5) + glazed(860, 1747, 8, 2147, GREY, y: 50)
check('panes one behind the other slide', seen.(slide)[0].first(2) == ['alu_sliding', 2], seen.(slide))
window = frame(0, 1200, 1400, GREY) + box(50, 1150, 45, 51, 0, 1350, [200, 220, 230], glass: true)
check('glass right behind the frame is fixed', seen.(window)[0][0] == 'alu_fixed', seen.(window))
check('the name of the file counts', seen.(frame(0, 900, 1400, GREY) + glazed(53, 847, 8, 1347, GREY), 'cua so hat.skp')[0][0] == 'alu_window_awning')
open_leaf = frame(0, 900, 2200) + box(50, 90, -800, 30, 8, 2147)
types = [{ 'id' => 'wood_flat', 'vi' => 'Cửa gỗ phẳng', 'leaf_mm' => [550, 1100], 'leaves' => [1, 2] }]
check('an open leaf leaves the size alone', R.read(open_leaf, 'cua di.skp', types)[0].values_at('type', 'leaves', 'width_mm') == ['wood_flat', 1, 900])
wide = frame(0, 1600, 2200) + box(53, 1547, 30, 70, 8, 2147)
check('leaves without a joint are counted by what the type can be', R.read(wide, 'cua di.skp', types)[0]['leaves'] == 2)
check('a type the server does not have is not offered', R.read(pair, 'x.skp', types)[0]['type'].nil?)
long = frame(0, 4877, 2400) + (0..3).flat_map { |i| box(60 + i * 1190, 60 + i * 1190 + 590, 30, 70, 8, 2340) + box(653 + i * 1190, 653 + i * 1190 + 590, 30, 70, 8, 2340) }
row = R.read(long, '2 canh cua di.skp', types)
check('a long row gives its look, not its size', row.size == 1 && row[0]['style_only'] && row[0]['type'] == 'wood_flat' && !row[0]['options'].key?('leaves'), row)
sign = box(100, 1700, 0, 0, 2600, 3040) + box(3000, 4600, 0, 0, 100, 540)
check('signs next to a door are not doors', seen.(flat(6000) + sign).size == 1, seen.(flat(6000) + sign))
check('there is no gate in the library', R.read(flat, 'Gate_FREE_002.skp', types)[0]['type'].nil?)
half_glass = frame(0, 1800, 2200, GREY) + [[55, 95], [890, 930]].flat_map { |a, b| box(a, b, -850, 30, 8, 2147, GREY) + box(a + 15, a + 21, -780, -60, 108, 2050, [200, 220, 230], glass: true) }
got = R.read(half_glass, 'cua nhom.skp')[0]
check('leaves that stand open are counted, and their glass is seen', got['leaves'] == 2 && got['type'] == 'alu_door', got.reject { |k, _| k == 'sketch' })
curtain = frame(0, 1300, 2400, GREY) + (0...30).map { |i| z = 10 + i * 76; { loops: [[[50, 40, z], [1250, 40, z], [1250, 55, z + 40], [50, 55, z + 40]]], glass: false, look: nil, rgb: GREY } } +
          box(50, 1250, 50, 52, 0, 2340, GREY)
check('a curtain from guide to guide is a roller door, also a narrow one', R.read(curtain, 'bo cua.skp')[0]['type'] == 'roller', R.read(curtain, 'bo cua.skp').map { |d| d['type'] })
rolled = frame(0, 1300, 2400, GREY) + box(50, 1250, 50, 52, 0, 2340, GREY) + (0...20).map { |i| z = 2100 + i * 12; { loops: [[[50, 40, z], [1250, 40, z], [1250, 50, z + 10], [50, 50, z + 10]]], glass: false, look: nil, rgb: GREY } }
check('a plain curtain is known by where it is rolled up', R.read(rolled, 'bo cua.skp')[0]['type'] == 'roller', R.read(rolled, 'bo cua.skp').map { |d| d['type'] })
wide = frame(0, 1150, 2400) + box(53, 1097, 30, 70, 8, 2347)
check('a wide door without a joint has one leaf', R.read(wide, 'cua go.skp', types)[0]['leaves'] == 1, R.read(wide, 'cua go.skp', types)[0]['leaves'])
row = R.read(flat + flat(1500), '1 canh cua di.skp', types, true)
check('single doors drawn along a path keep their size', row.size == 2 && row.none? { |d| d['style_only'] })
check('nothing in an empty file', R.read([], 'x.skp') == [] && R.read(floor, 'x.skp') == [])
puts 'door reader: OK'
