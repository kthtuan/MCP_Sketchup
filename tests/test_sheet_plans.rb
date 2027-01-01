# frozen_string_literal: true

# Plans of several floors in one file, without SketchUp: ruby tests/test_sheet_plans.rb
# The drawings are synthetic and written by this test.
require 'json'
%w[drawing plan_reader sheet_plans].each { |f| require_relative "../ai_sketch_bridge/#{f}" }
SP = AISketchBridge::SheetPlans

def check(label, got = nil)
  raise "FAILED: #{label} #{got.inspect}" unless yield

  puts "ok - #{label}"
end

def words(title)
  SP.floors(SP.plain(title))
end

{ 'MẶT BẰNG TẦNG TRỆT' => [0], 'MẶT BẰNG LẦU 1' => [1], 'Mặt bằng tầng 3' => [3], 'MẶT BẰNG TẦNG 2-4 ĐIỂN HÌNH' => [2, 3, 4], 'MB LẦU 2, 3 VÀ 5' => [2, 3, 5], 'MẶT BẰNG LẦU 2 ĐẾN LẦU 4' => [2, 3, 4],
  'TẦNG LỬNG' => [0.5], 'TẦNG HẦM' => [-1], 'MẶT BẰNG LÁT GẠCH TẦNG HẦM 3' => [-3], 'HẦM 1-2' => [-1, -2], 'TẦNG ĐIỂN HÌNH TẦNG 4-6,8-9' => [4, 5, 6, 8, 9], 'MẶT BẰNG MÁI' => [99], 'SÂN THƯỢNG' => [90], 'MẶT BẰNG TẦNG HAI' => [2], 'GROUND FLOOR PLAN' => [0], '2ND FLOOR' => [2], 'PHÒNG NGỦ' => [],
  'MẶT BẰNG HẦM B2' => [-2], 'MẶT BẰNG TẦNG ĐIỂN HÌNH T5-T19' => (5..19).to_a, 'MẶT BẰNG TẦNG 1 THƯƠNG MẠI' => [1], 'MAT BANG TANG 1 THUONG MAI' => [1], 'TẦNG 2 CỐT +3.600' => [2], 'TẦNG 1 (DIỆN TÍCH 120M2)' => [1], 'TẦNG 2 (+3.600)' => [2], 'TẦNG 3 - TL 1:100' => [3] }.each do |title, want|
  check("#{title}: #{want.join(', ')}", words(title)) { words(title) == want }
end

# Closed outlines: walls [x0, y0, x1, y1] on TUONG, columns on COT.
class Sheet
  attr_reader :out

  def initialize
    @out = []
  end

  def rect(layer, r, at)
    x0, y0, x1, y1 = r[0] + at[0], r[1] + at[1], r[2] + at[0], r[3] + at[1]
    @out += [0, 'LWPOLYLINE', 8, layer, 90, 4, 70, 1, 10, x0, 20, y0, 10, x1, 20, y0, 10, x1, 20, y1, 10, x0, 20, y1]
  end

  def plan(at, walls, columns, title)
    walls.each { |r| rect('TUONG', r, at) }
    columns.each { |r| rect('COT', r, at) }
    @out += [0, 'TEXT', 8, 'CHU', 10, at[0] + 1000, 20, at[1] - 2000, 40, 400, 1, title] if title
  end

  def doc(unit = 4)
    all = [0, 'SECTION', 2, 'HEADER', 9, '$ACADVER', 1, 'AC1027', 9, '$INSUNITS', 70, unit, 0, 'ENDSEC', 0, 'SECTION', 2, 'ENTITIES', *@out, 0, 'ENDSEC', 0, 'EOF']
    AISketchBridge::Drawing.parse(all.each_slice(2).map { |c, v| "#{c}\n#{v}\n" }.join)
  end
end

GROUND = [[0, 0, 200, 15_000], [4800, 0, 5000, 15_000], [200, 14_800, 4800, 15_000], [200, 6000, 4800, 6100], [200, 9000, 3000, 9100]].freeze
# One floor up: set back 3 m at the front, other rooms.
FIRST = [[0, 3000, 200, 15_000], [4800, 3000, 5000, 15_000], [200, 14_800, 4800, 15_000], [200, 3000, 4800, 3200], [200, 7500, 4800, 7600], [2000, 7600, 2100, 11_000]].freeze
COLUMNS = [[0, 3000], [4800, 3000], [0, 7000], [4800, 7000], [0, 11_000], [4800, 11_000]].map { |x, y| [x, y, x + 200, y + 200] }.freeze
FRONT = [[0, 0], [4800, 0]].map { |x, y| [x, y, x + 200, y + 200] }.freeze

def placed(sheet, below = {})
  found = SP.find(sheet.doc)
  storeys, named = SP.storeys(found[:plans])
  chosen = storeys.flat_map { |p, list| list.map { |s| [s, p] } }
  spots = SP.place(chosen, below)
  [chosen.sort_by(&:first).map { |s, p| [s, p.title, *spots[p]] }, named, found]
end

s = Sheet.new
s.plan([40_000, 5000], FIRST, COLUMNS, 'MẶT BẰNG LẦU 1')
s.plan([20_000, 5000], GROUND, COLUMNS + FRONT, 'MẶT BẰNG TẦNG TRỆT')
s.plan([60_000, 5000], GROUND, [], 'MẶT CẮT A-A')
s.plan([80_000, 5000], GROUND, COLUMNS, 'MẶT BẰNG ĐIỆN TẦNG TRỆT')
got, named, found = placed(s)
check('titles name the floors, sections and wiring stay out', got) { named && found[:plans].size == 4 && got.map { |r| r[0, 2] } == [[1, 'MẶT BẰNG TẦNG TRỆT'], [2, 'MẶT BẰNG LẦU 1']] }
check('a floor that is set back lies over its columns, not its corner', got) { got.map { |r| r[2] } == [[-20_000.0, -5000.0], [-40_000.0, -5000.0]] && got.all?(&:last) }

s = Sheet.new
s.plan([0, 0], GROUND, [], nil)
s.plan([20_000, 0], FIRST, [], nil)
got, named, = placed(s)
check('without columns the walls do it; without titles the order is a guess', got) { !named && got.map { |r| r[2] } == [[0.0, 0.0], [-20_000.0, 0.0]] }

{ 'TẦNG 2 CỐT +3.600' => false, 'TẦNG 1 (DIỆN TÍCH 120M2)' => false, 'MẶT BẰNG CỘT TẦNG 2' => true, 'MẶT BẰNG ĐIỆN TẦNG 1' => true, 'MẶT BẰNG TẦNG ĐIỂN HÌNH 2-4' => false, 'MẶT BẰNG ĐIỆN TẦNG ĐIỂN HÌNH' => true, 'MAT BANG DIEN TANG 1' => true }.each do |title, extra|
  check("#{title}: #{extra ? 'not a wall plan' : 'a wall plan'}") { SP.plain(title).match?(SP::EXTRA) == extra }
end

def order(*titles)
  plans = titles.map { |t| SP::Plan.new([0, 0, 1, 1], [], [], t, words(t), false) }
  found, = SP.storeys(plans)
  plans.map { |p| found[p] }
end

check('basements from the lowest up', order('TẦNG 1', 'HẦM 1', 'HẦM 2', 'TẦNG 2')) { order('TẦNG 1', 'HẦM 1', 'HẦM 2', 'TẦNG 2') == [[3], [2], [1], [4]] }
check('floors without a plan keep their numbers') { order('TẦNG 4-6,8', 'MÁI') == [[4, 5, 6, 8], [9]] }
check('ground, mezzanine, first floor, terrace, roof') { order('TRỆT', 'LỬNG', 'LẦU 1', 'SÂN THƯỢNG', 'MÁI') == [[1], [2], [3], [4], [5]] }

# Titles that start beside their plan.
s = Sheet.new
s.plan([0, 0], GROUND, [], nil)
s.plan([30_000, 0], FIRST, [], nil)
[[8000, 'TẦNG 1'], [38_500, 'TẦNG 2']].each { |x, t| s.out.concat([0, 'TEXT', 8, 'CHU', 10, x, 20, -4000, 40, 400, 1, t]) }
check('a title to the right under its plan', SP.find(s.doc)[:plans].map(&:title)) { SP.find(s.doc)[:plans].map(&:title) == ['TẦNG 1', 'TẦNG 2'] }

s = Sheet.new
s.plan([0, 0], GROUND, [], 'MẶT BẰNG TẦNG KỸ THUẬT')
s.out.concat([0, 'TEXT', 8, 'CHU', 10, 500, 20, -900, 40, 600, 1, 'CHI TIẾT XEM BẢN VẼ KT-4'])
check('the name of a plan goes before a note') { SP.find(s.doc)[:plans][0].title == 'MẶT BẰNG TẦNG KỸ THUẬT' }

# Two rows. The upper floors are set back, their titles stay in line: far from their plan, nearer to the row below.
s = Sheet.new
s.plan([0, 0], GROUND, COLUMNS, 'MẶT BẰNG TẦNG 1')
s.plan([20_000, 0], FIRST, COLUMNS, 'MẶT BẰNG TẦNG 2')
s.plan([0, 26_000], FIRST.map { |r| [r[0], [r[1], 8000].max, r[2], [r[3], 8200].max] }, [], 'MẶT BẰNG TẦNG 3')
check('a title far under a floor that is set back is found', SP.find(s.doc)[:plans].map(&:title)) { SP.find(s.doc)[:plans].map(&:floors) == [[3], [1], [2]] }

s = Sheet.new
s.plan([0, 0], GROUND, COLUMNS, 'MẶT BẰNG TẦNG 1')
s.plan([20_000, 0], FIRST, COLUMNS, 'MẶT BẰNG TẦNG 2-4')
got, = placed(s)
check('one plan for several floors', got) { got.map(&:first) == [1, 2, 3, 4] && got[1..].map { |r| r[2] }.uniq == [[-20_000.0, 0.0]] }

s = Sheet.new
s.plan([0, 0], GROUND, COLUMNS, 'MẶT BẰNG TẦNG 1')
s.plan([30_000, 0], [[0, 0, 9000, 100], [0, 100, 100, 7000], [8900, 100, 9000, 7000], [100, 6900, 8900, 7000]], [], 'MẶT BẰNG TẦNG 2')
got, = placed(s)
check('a plan of another house is said to be a guess', got) { got[0][3] && !got[1][3] }

parts = GROUND.map { |r| { 'type' => 'wall', 'x_from' => r[0] + 700, 'y_from' => r[1] - 300, 'x_to' => r[2] + 700, 'y_to' => r[3] - 300 } }
s = Sheet.new
s.plan([20_000, 5000], GROUND, [], 'TẦNG 1')
s.plan([40_000, 5000], FIRST, [], 'TẦNG 2')
got, = placed(s, 1 => SP.of_parts(parts))
check('walls that are drawn already are the measure', got) { got.map { |r| r[2] } == [[-19_300.0, -5300.0], [-39_300.0, -5300.0]] }
check('the region goes around one plan') { found[:plans].none? { |p| p.region.nil? } && found[:plans][0].region['max_mm'][0] < 40_000 }
# A car park is a few cores and columns far apart, with its name in large letters below; the title block says it again.
big = Sheet.new
house = GROUND.map { |a, b, c, d| [a * 4, b * 4, a * 4 + (c - a) * 4, b * 4 + (d - b > 200 ? (d - b) * 4 : d - b)] }.map { |a, b, c, d| c - a == 800 ? [a, b, a + 200, d] : [a, b, c, d] }
big.plan([0, 0], house, [], 'MẶT BẰNG TẦNG 2')
cores = [[0, 0], [28_000, 0], [0, 24_000], [28_000, 24_000]].flat_map { |x, y| [[x, y, x + 5000, y + 200], [x, y + 200, x + 200, y + 4800], [x + 4800, y + 200, x + 5000, y + 4800], [x, y + 4800, x + 5000, y + 5000]] }
cores.each { |r| big.rect('TUONG', r, [100_000, 0]) }
big.out.concat([0, 'TEXT', 8, 'CHU', 10, 112_000, 20, -4000, 40, 1200, 1, 'MẶT BẰNG HẦM B1'], [0, 'TEXT', 8, 'CHU', 10, 160_000, 20, -4000, 40, 300, 1, 'MẶT BẰNG HẦM B1'])
floors = SP.find(big.doc)[:plans].map { |p| [p.floors, (p.box[2] - p.box[0]).round] }
check('the scattered cores of a car park are one plan under its title', floors) { floors.map(&:first).sort == [[-1], [2]] && floors.to_h[[-1]].between?(33_000, 41_000) }

# What a user writes beside a plan.
{ 'Hầm B2' => [-2], 'B1' => [-1], 'Tầng hầm' => [-1], 'hầm 1-2' => [-2, -1], 'Hầm B2, B1' => [-2, -1], 'Tầng 4' => [4], '4' => [4], 'T4' => [4], 'Tầng 5-33' => (5..33).to_a, '5 - 7' => [5, 6, 7], 'tầng 2 đến tầng 4' => [2, 3, 4],
  '2, 4' => [2, 4], 'Hầm B1, Tầng 1' => [-1, 1], 'Trệt' => [0], 'lửng' => [0.5], 'Mái' => [99], 'sân thượng' => [90], '' => [], 'bỏ qua' => [], 'Phòng 3' => nil, 'abc' => nil, '0' => nil, '61' => nil, '1.5' => nil }.each do |text, want|
  check("written as #{text.inspect}: #{want.inspect}", SP.read_floors(text)) { SP.read_floors(text)&.sort == want }
end
check('floors are written back the same way') { SP.label([5, 6, 7, 9]) == 'Tầng 5-7, 9' && SP.label([-2]) == 'Hầm B2' && [[-2, 0, 0.5, 99], [4, 5]].all? { |f| SP.read_floors(SP.label(f)).sort == f } }

def floor(n, name, base, top)
  { 'storey' => n, 'name' => name, 'base_mm' => base, 'top_mm' => top }
end

new = [floor(1, 'Tầng 1', 0, 3480), floor(2, 'Tầng 2', 3600, 6880)]
stack, at = SP.stack([-2, -1, 1, 4, *5..33, 99], new, true)
check('a tower with two basements', stack.first(4)) { stack.size == 36 && stack.map { |s| s['storey'] } == (1..36).to_a && at.values_at(-2, 1, 33, 99) == [1, 3, 35, 36] && stack[2]['base_mm'] == 0 && stack[0]['base_mm'] == -7200 }
check('every storey stands on the one below') { stack.each_cons(2).all? { |a, b| b['base_mm'] - a['top_mm'] == 120 } }
stack, at = SP.stack([0, 0.5, 1], new, true)
check('ground floor and mezzanine') { stack.map { |s| s['name'] } == %w[Trệt Lửng Tầng\ 1] && at == { 0 => 1, 0.5 => 2, 1 => 3 } }
stack, at = SP.stack([-1, 2, 3], new, false)
check('what is drawn keeps its number and level', stack) { stack.map { |s| s.values_at('storey', 'name', 'base_mm') } == [[3, 'Hầm B1', -3600.0], [1, 'Tầng 1', 0], [2, 'Tầng 2', 3600], [4, 'Tầng 3', 7000.0]] && at == { -1 => 3, 2 => 2, 3 => 4 } }
begin
  SP.stack([0.5], new, false)
  raise 'FAILED: no room'
rescue ArgumentError => e
  check('no room between two floors is said') { e.message.include?('Tầng 1 và Tầng 2') }
end

puts 'sheet plans: OK'

# The names of the floors and of the axes are attributes of blocks. The upper floor is set back by half the house, and its
# walls fit as well at the front.
def tagged(sheet, x, y, text, hidden: false)
  sheet.out.concat([0, 'INSERT', 8, 'KY HIEU', 66, 1, 2, 'NHAN', 10, x, 20, y, 0, 'ATTRIB', 8, 'KY HIEU', 10, x, 20, y, 40, 300, 1, text, 2, 'TEN', 70, hidden ? 1 : 0, 0, 'SEQEND', 8, 'KY HIEU'])
end

def grid(sheet, at, ends: 1)
  { '1' => 0, '2' => 5000 }.each { |n, x| ends.times { |i| tagged(sheet, at[0] + x, at[1] - 3000 + i * 20_000, n) } }
  { 'A' => 0, 'B' => 6400, 'C' => 12_800 }.each { |n, y| ends.times { |i| tagged(sheet, at[0] - 3000 + i * 11_000, at[1] + y, n) } }
end
HALF = [[0, 0, 200, 6400], [4800, 0, 5000, 6400], [200, 0, 4800, 200], [200, 6200, 4800, 6400]].freeze
WHOLE = [[0, 0, 200, 12_800], [4800, 0, 5000, 12_800], [200, 0, 4800, 200], [200, 6200, 4800, 6400]].freeze
upper = HALF.map { |r| [r[0], r[1] + 6400, r[2], r[3] + 6400] }

s = Sheet.new
s.plan([0, 0], WHOLE, [], nil)
s.plan([30_000, 0], upper, [], nil)
check('without names of axes the smaller floor goes to the front', placed(s)[0][1]) { placed(s)[0][1][2] == [-30_000.0, -6400.0] }
grid(s, [0, 0])
grid(s, [30_000, 0], ends: 2)
tagged(s, -7500, -3000, 'MẶT BẰNG TẦNG 1') # a symbol by the corner of the sheet, further off than the plan is wide
tagged(s, 22_500, -3000, 'MẶT BẰNG TẦNG 2')
tagged(s, 32_000, -2500, 'MẶT CẮT ẨN', hidden: true)
tagged(s, 1500, -2000, 'A') # the mark of a section
s.out.concat([0, 'TEXT', 8, 'CHU', 10, 2000, 20, -2000, 40, 900, 1, 'NHÀ MẪU'])
got, named, = placed(s)
check('floors are named by attributes, and axes of the same name lie over one another', got) { named && got.map { |r| r[1, 3] } == [['MẶT BẰNG TẦNG 1', [0.0, 0.0], true], ['MẶT BẰNG TẦNG 2', [-30_000.0, 0.0], true]] }
