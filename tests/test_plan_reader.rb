# frozen_string_literal: true

# Tests for the floor plan reader. Plain Ruby, no SketchUp. All drawings are written by this test:
# one known house, drawn in the different ways draughtsmen draw it.
require 'json'
require_relative '../ai_sketch_bridge/drawing'
require_relative '../ai_sketch_bridge/plan_reader'
require_relative '../ai_sketch_bridge/sheet_plans'

R = AISketchBridge::PlanReader
$failures = 0

def check(label, cond, extra = nil)
  puts "#{cond ? 'ok  ' : 'FAIL'} #{label}#{extra && !cond ? " => #{extra}" : ''}"
  $failures += 1 unless cond
end

# 8 x 12 m house, walls 200 outside and 100 inside. Openings: [wall, from, to, kind].
WALLS = { 'south' => [:x, 0, 200, 0, 8000], 'north' => [:x, 11_800, 12_000, 0, 8000], 'west' => [:y, 0, 200, 200, 11_800],
          'east' => [:y, 7800, 8000, 200, 11_800], 'mid' => [:x, 5000, 5100, 200, 7800], 'part' => [:y, 3900, 4000, 5100, 11_800] }.freeze
OPENINGS = [['south', 1000, 1900, :door], ['south', 3500, 5900, :window], ['north', 5000, 6800, :window], ['west', 7000, 8200, :window],
            ['mid', 4700, 5600, :door], ['part', 9000, 9800, :door]].freeze

class Sheet
  attr_reader :out, :blocks

  def initialize(scale: 1.0, turn: 0.0, at: [0, 0])
    @scale, @turn, @at = scale, turn * Math::PI / 180, at
    @out = []
    @blocks = []
  end

  def move(at) = @at = at

  def pt(x, y)
    x += @at[0]
    y += @at[1]
    [(x * Math.cos(@turn) - y * Math.sin(@turn)) * @scale, (x * Math.sin(@turn) + y * Math.cos(@turn)) * @scale]
  end

  def line(layer, x1, y1, x2, y2)
    a, b = pt(x1, y1), pt(x2, y2)
    @out += [0, 'LINE', 8, layer, 10, a[0], 20, a[1], 11, b[0], 21, b[1]]
  end

  def poly(layer, pts, closed: true)
    @out += [0, 'LWPOLYLINE', 8, layer, 90, pts.size, 70, closed ? 1 : 0] + pts.flat_map { |p| q = pt(*p); [10, q[0], 20, q[1]] }
  end

  def arc(layer, x, y, r, a0, a1)
    c = pt(x, y)
    t = @turn * 180 / Math::PI
    @out += [0, 'ARC', 8, layer, 10, c[0], 20, c[1], 40, r * @scale, 50, a0 + t, 51, a1 + t]
  end

  def text(layer, x, y, h, value)
    p = pt(x, y)
    @out += [0, 'TEXT', 8, layer, 10, p[0], 20, p[1], 40, h * @scale, 1, value]
  end

  # Unit door: hinge at 0,0, opening along +x, swinging to +y.
  def door_block(name)
    @blocks += [0, 'BLOCK', 2, name, 10, 0, 20, 0, 0, 'LINE', 8, '0', 10, 0, 20, 0, 11, 0, 21, 1,
                0, 'ARC', 8, '0', 10, 0, 20, 0, 40, 1, 50, 0, 51, 90, 0, 'ENDBLK']
  end

  def insert(layer, name, x, y, sx, sy, rot)
    p = pt(x, y)
    @out += [0, 'INSERT', 8, layer, 2, name, 10, p[0], 20, p[1], 41, sx * @scale, 42, sy * @scale, 50, rot + @turn * 180 / Math::PI]
  end

  def doc(units: 4)
    all = [0, 'SECTION', 2, 'HEADER', 9, '$ACADVER', 1, 'AC1021', 9, '$INSUNITS', 70, units, 0, 'ENDSEC',
           0, 'SECTION', 2, 'BLOCKS', *@blocks, 0, 'ENDSEC', 0, 'SECTION', 2, 'ENTITIES', *@out, 0, 'ENDSEC', 0, 'EOF']
    AISketchBridge::Drawing.parse(all.each_slice(2).map { |c, v| "#{c}\n#{v}\n" }.join)
  end
end

def xy(axis, along, across) = axis == :x ? [along, across] : [across, along]

# Faces broken where another wall comes in and at every opening, with jamb lines.
def draw(sheet, wall: 'TUONG', door: 'CUA DI', window: 'CUA SO', style: :lines, doors: :arc, finish: nil, through: false)
  WALLS.each do |name, (axis, lo, hi, s, e)|
    cuts = OPENINGS.select { |o| o[0] == name && !(through && o[3] == :window) }.map { |o| o[1, 2] }
    solid = cuts.sort.reduce([[s, e]]) { |list, (a, b)| list[0..-2] + [[list[-1][0], a], [b, list[-1][1]]] }
    if style == :rectangles
      solid.each { |a, b| sheet.poly(wall, [xy(axis, a, lo), xy(axis, b, lo), xy(axis, b, hi), xy(axis, a, hi)]) }
      next
    end
    cuts.flatten.each { |c| sheet.line(wall, *xy(axis, c, lo), *xy(axis, c, hi)) }
    [lo, hi].each do |face|
      ends = WALLS.select { |_, w| w[0] != axis && (w[3] == face || w[4] == face) }.map { |_, w| w[1, 2] }
      ends << [0, 200] << [7800, 8000] if axis == :x && [200, 11_800].include?(face)
      solid.each do |a, b|
        runs = ends.reduce([[a, b]]) { |list, (p, q)| list.flat_map { |x, y| q <= x || p >= y ? [[x, y]] : [[x, p], [q, y]].select { |m, n| n > m } } }
        runs.each { |x, y| sheet.line(wall, *xy(axis, x, face), *xy(axis, y, face)) }
        runs.each { |x, y| [lo - finish, hi + finish].each { |f| sheet.line(wall, *xy(axis, x, f), *xy(axis, y, f)) } } if finish
      end
    end
  end
  [[0, 200], [8000, 200]].each { |x, _| sheet.line(wall, x, 0, x, 12_000) if style == :lines } # outer faces of the side walls run on to the corners
  OPENINGS.each do |name, a, b, kind|
    axis, lo, hi = WALLS[name]
    if kind == :window
      [lo, lo + (hi - lo) / 3.0, hi - (hi - lo) / 3.0, hi].each { |f| sheet.line(window, *xy(axis, a, f), *xy(axis, b, f)) }
    elsif doors == :arc
      r = b - a
      sheet.line(door, *xy(axis, a, hi), *xy(axis, a, hi + r))
      sheet.arc(door, *xy(axis, a, hi), r, 0, 90)
    elsif doors == :block
      axis == :x ? sheet.insert(door, 'D1', a, hi, b - a, b - a, 0) : sheet.insert(door, 'D1', hi, b, b - a, b - a, -90)
    elsif doors == :mirrored
      axis == :x ? sheet.insert(door, 'D1', b, hi, a - b, b - a, 0) : sheet.insert(door, 'D1', hi, a, b - a, a - b, -90)
    end
  end
end

def rects(result, type)
  result['parts'].select { |p| p['type'] == type }.map { |p| p.values_at('x_from', 'x_to', 'y_from', 'y_to') }
end

def close?(a, b, tol = 2) = a.zip(b).all? { |x, y| (x - y).abs <= tol }

def compare(label, r)
  return check("#{label}: draft", false, JSON.generate(r)[0, 400]) unless r['status'] == 'draft'

  want = WALLS.values.map { |axis, lo, hi, s, e| axis == :x ? [s, e, lo, hi] : [lo, hi, s, e] }
  want = want.map { |w| w == [0, 200, 200, 11_800] ? [0, 200] : w.first(4) }
  got = rects(r, 'wall')
  # The long side walls run through the corners, so compare covered area and overlap, not the split at a corner.
  area = got.sum { |a, b, c, d| (b - a) * (d - c) }
  truth = WALLS.values.sum { |_, lo, hi, s, e| (hi - lo) * (e - s) }
  overlap = got.combination(2).sum { |p, q| [[p[1], q[1]].min - [p[0], q[0]].max, 0].max * [[p[3], q[3]].min - [p[2], q[2]].max, 0].max }
  check("#{label}: 6 walls, same floor area, no overlap", want.size == got.size && (area - truth).abs < 12_000 && overlap.zero?, [got, area - truth, overlap].inspect)
  %i[door window].each do |kind|
    list = OPENINGS.select { |o| o[3] == kind }.map { |n, a, b, _| axis, lo, hi = WALLS[n]; axis == :x ? [a, b, lo, hi] : [lo, hi, a, b] }
    found = rects(r, kind.to_s)
    check("#{label}: #{kind}s in place", found.size == list.size && list.all? { |w| found.any? { |f| close?(f, w) } }, found.inspect)
  end
  hosts = r['parts'].to_h { |p| [p['id'], p] }
  check("#{label}: every opening lies in its wall", r['parts'].select { |p| p['in'] }.all? { |o| w = hosts[o['in']]; o['x_from'] >= w['x_from'] && o['x_to'] <= w['x_to'] && o['y_from'] >= w['y_from'] && o['y_to'] <= w['y_to'] })
end

s = Sheet.new
draw(s)
s.text('CHU', 1500, 3000, 200, 'PHÒNG KHÁCH')
s.text('CHU', 1500, 2700, 150, '24,5 m2')
s.line('KICH THUOC', 0, -500, 8000, -500)
s.line('KICH THUOC', 0, -700, 8000, -700)
r = R.recognise(s.doc)
compare('face lines, Vietnamese layers', r)
check('size of the house', [r['front_mm'], r['depth_mm'], r['wall_mm'].sort] == [8000, 12_000, [100.0, 200.0]], r.values_at('front_mm', 'depth_mm', 'wall_mm').inspect)
check('room name with its area', r['rooms'] == [{ 'name' => 'PHÒNG KHÁCH', 'at_mm' => [1500, 3000], 'area_m2' => 24.5 }], r['rooms'].inspect)
d = r['openings'].find { |o| o['width_mm'] == 900 && o['id'] == 'D1' || o['width_mm'] == 900 }
check('door hinge and swing', d.values_at('hinge', 'opens_to', 'leaves') == ['left', 'back', 1], d.inspect)

s = Sheet.new
draw(s, style: :rectangles)
compare('one rectangle per wall', R.recognise(s.doc))

s = Sheet.new
s.door_block('D1')
draw(s, doors: :block)
compare('door blocks', R.recognise(s.doc))

s = Sheet.new
s.door_block('D1')
draw(s, doors: :mirrored)
r = R.recognise(s.doc)
compare('mirrored door blocks', r)
check('mirrored door: hinge on the other side', r['openings'].find { |o| o['id'] == 'D1' }.values_at('hinge', 'opens_to') .then { |h, o| %w[right back].include?(h) && %w[back right].include?(o) }, r['openings'].inspect)

s = Sheet.new(scale: 0.001, turn: 0)
draw(s, wall: 'A-WALL', door: 'A-DOOR', window: 'A-GLAZ')
r = R.recognise(s.doc(units: 6))
compare('metres', r)
r = R.recognise(s.doc(units: 0))
compare('metres, unit not written', r)
check('wrong unit is reported', r['mm_per_unit'] == 1000.0 && r['check'].any? { |c| c.include?('unit') }, r['check'].inspect)

s = Sheet.new(turn: 17, at: [5000, -3000])
draw(s)
r = R.recognise(s.doc)
compare('turned 17 degrees', r)
check('turn is reported', (r['turned_deg'] - 17).abs < 0.01, r['turned_deg'])
o = r['origin_mm']
t = 17 * Math::PI / 180
back = R.recognise(s.doc, 'origin_mm' => [o[0] - 2000 * Math.cos(t), o[1] - 2000 * Math.sin(t)])
check('origin_mm on a turned plan', r['parts'].zip(back['parts']).all? { |a, b| (b['x_from'] - a['x_from'] - 2000).abs <= 1 && (b['y_from'] - a['y_from']).abs <= 1 }, back['parts'].first(2).inspect)

s = Sheet.new
draw(s, finish: 15)
r = R.recognise(s.doc)
check('plaster lines: outer faces taken, no thin extra walls', r['status'] == 'draft' && r['counts'].values_at('wall', 'door', 'window') == [6, 3, 3], [r['counts'], r['parts']].inspect)

s = Sheet.new
draw(s, through: true)
compare('windows drawn over unbroken walls', R.recognise(s.doc))

s = Sheet.new
draw(s, wall: 'NET DAM', door: 'NET MANH', window: 'NET MANH')
r = R.recognise(s.doc)
compare('layer names that say nothing', r)
check('guessed wall layer is reported', r['check'].any? { |c| c.include?('NET DAM') }, r['check'].inspect)
r = R.recognise(s.doc, 'layer_roles' => { 'wall' => ['NET DAM'], 'window' => ['net manh'] })
compare('layers named by the user', r)
check('no guess when the user names the layer', r['check'].none? { |c| c.include?('NET DAM') }, r['check'].inspect)

s = Sheet.new
draw(s)
s.text('CHU', 3000, -2500, 400, 'MẶT BẰNG TẦNG 1')
s.move([20_000, 0])
draw(s)
s.text('CHU', 3000, -2500, 400, 'MẶT BẰNG TẦNG 2')
s.text('CHU', 1500, 3000, 200, 'PHÒNG NGỦ')
r = R.recognise(s.doc)
check('two plans on one sheet: both listed with titles', r['status'] == 'choose_region' && r['plans'].map { |p| p['title'] } == ['MẶT BẰNG TẦNG 1', 'MẶT BẰNG TẦNG 2'], JSON.generate(r)[0, 500])
r = R.recognise(s.doc, 'region' => r['plans'][1]['region_mm'], 'storey' => 2)
compare('second plan by its region', r)
check('ids carry the storey', r['parts'].all? { |p| p['id'].start_with?('F2_') && p['storey'] == 2 })

check('a storey says where its x and y start', r['check'].any? { |c| c.include?('call again with origin_mm') }, r['check'].inspect)

# A smaller storey is measured from the house corner the user or the AI names, not from its own walls.
own = r
corner = [own['origin_mm'][0] - 1500, own['origin_mm'][1] - 6400]
region = R.recognise(s.doc)['plans'][1]['region_mm']
r = R.recognise(s.doc, 'region' => region, 'storey' => 2, 'origin_mm' => corner)
moved = own['parts'].zip(r['parts']).all? { |a, b| a['id'] == b['id'] && b['x_from'] - a['x_from'] == 1500 && b['x_to'] - a['x_to'] == 1500 && b['y_from'] - a['y_from'] == 6400 && b['y_to'] - a['y_to'] == 6400 }
check('origin_mm moves walls, openings and columns', moved, r['parts'].first(3).inspect)
check('origin_mm moves the rooms', own['rooms'].any? && own['rooms'].zip(r['rooms']).all? { |a, b| b['at_mm'] == [a['at_mm'][0] + 1500, a['at_mm'][1] + 6400] }, r['rooms'].inspect)
check('origin_mm is returned, sizes stay', r['origin_mm'] == corner && r['front_mm'] == own['front_mm'] && r['depth_mm'] == own['depth_mm'], r['origin_mm'].inspect)
check('no hint once origin_mm is given', r['check'].none? { |c| c.include?('origin_mm') }, r['check'].inspect)
far = R.recognise(s.doc, 'region' => region, 'storey' => 2, 'origin_mm' => [own['origin_mm'][0] - 200_000, 0])
check('an origin of another plan is reported', far['check'].any? { |c| c.include?('far from this plan') }, far['check'].inspect)
begin
  R.recognise(s.doc, 'region' => region, 'origin_mm' => [1])
  check('a bad origin_mm is refused', false)
rescue ArgumentError => e
  check('a bad origin_mm is refused', e.message.include?('origin_mm'))
end

r = R.recognise(s.doc(units: 1))
r = R.recognise(s.doc(units: 1), 'region' => r['plans'][1]['region_mm'])
compare('second plan of a file with the wrong unit', r)

# Every opening is the same plain symbol on one layer, without swings. The front view of each window lies
# beside it; dashed beams cross the open passages; a sliding door has its pockets drawn in an unbroken wall.
def symbol(sheet, x1, y1, x2, y2) = sheet.poly('CUA', [[x1, y1], [x2, y1], [x2, y2], [x1, y2]])

def front_view(sheet, name, w, d)
  lines = [[0, 0, w, 0], [w, 0, w, d], [w, d, 0, d], [0, d, 0, 0], [60, 0, 60, d], [w - 60, 0, w - 60, d], [0, 60, w, 60], [0, d - 60, w, d - 60]]
  sheet.blocks.concat([0, 'BLOCK', 2, name, 10, 0, 20, 0] + lines.flat_map { |a, b, c, e| [0, 'LINE', 8, '0', 10, a, 20, b, 11, c, 21, e] } + [0, 'ENDBLK'])
end

def symbol_plan(own_linetype: true)
  s = Sheet.new
  [0, 200, 7800, 8000].each { |y| s.line('TUONG', y.between?(1, 7999) ? 200 : 0, y, y.between?(1, 7999) ? 9800 : 10_000, y) }
  [0, 200, 9800, 10_000].each { |x| s.line('TUONG', x, x.between?(1, 9999) ? 200 : 0, x, x.between?(1, 9999) ? 7800 : 8000) }
  # Inside wall with an open passage from 3000 to 5000 under a beam, then solid with a sliding door.
  [4000, 4200].each do |y|
    s.line('TUONG', 200, y, 3000, y)
    s.line('TUONG', 5000, y, 9800, y)
    s.line(own_linetype ? '0' : 'BEAM', 3000, y, 5000, y)
    s.out.concat([6, 'HIDDEN2']) if own_linetype
  end
  [3000, 5000].each { |x| s.line('TUONG', x, 4000, x, 4200) }
  symbol(s, 6500, 4000 - 8, 7700, 4200 + 8)
  symbol(s, 5700, 4050, 6500, 4150)
  symbol(s, 7700, 4050, 8500, 4150)
  front_view(s, '*U7', 1500, 2200)
  front_view(s, '*U8', 2600, 2700)
  [1000, 4000, 7000].each do |x| # windows
    symbol(s, x, 7800, x + 1500, 8000)
    s.insert('CUA', '*U7', x, 7900, 1, 1, 0)
  end
  symbol(s, 1000, 0, 1900, 200)   # door, no front view
  symbol(s, 5000, 0, 7600, 200)   # terrace door, tall front view that runs across the plan
  s.insert('CUA', '*U8', 5000, -2600, 1, 1, 0)
  s
end
r = R.recognise(symbol_plan.doc)
near = ->(type) { rects(r, type).sort }
check('same symbol everywhere: windows are those with the usual front view', near.('window').map { |b| b[0, 2] } == [[1000, 2500], [4000, 5500], [7000, 8500]], r['parts'].inspect)
check('same symbol everywhere: the others are doors, sliding door at its true width', near.('door').map { |b| b[0, 2] } == [[1000, 1900], [5000, 7600], [6500, 7700]], r['parts'].inspect)
check('the way doors were told apart is reported', r['check'].any? { |c| c.include?('front views') }, r['check'].inspect)
check('dashed beam is no window: passage stays open and is asked about', r['check'].any? { |c| c.include?('Break of 2000 mm') && c.include?('beam') }, r['check'].inspect)
check('front views make no walls', r['counts']['wall'] == 6 && r['front_mm'] == 10_000 && r['depth_mm'] == 8000, r['parts'].inspect)
d = symbol_plan(own_linetype: false).doc
d[:layers]['BEAM'] = { name: 'BEAM', flags: 0, color: 7, ltype: 'DASHED' }
r2 = R.recognise(d)
check('dashed by layer reads the same', r2['parts'] == r['parts'] && r2['check'] == r['check'], r2['check'].inspect)
table = AISketchBridge::Drawing.parse([0, 'SECTION', 2, 'TABLES', 0, 'TABLE', 2, 'LAYER', 0, 'LAYER', 2, 'BEAM', 70, 0, 62, 7, 6, 'HIDDEN', 0, 'ENDTAB', 0, 'ENDSEC', 0, 'EOF'].each_slice(2).map { |c, v| "#{c}\n#{v}\n" }.join)
check('layer linetype is read', table[:layers]['BEAM'][:ltype] == 'HIDDEN', table[:layers].inspect)

# A thick wall that thins to 100 for a cupboard, and two walls back to back sharing a face.
s = Sheet.new
[[0, 0, 9000, 0], [0, 200, 9000, 200], [0, 0, 0, 200], [9000, 0, 9000, 200]].each { |l| s.line('TUONG', *l) }
[[3000, 200, 3000, 6000], [3200, 200, 3200, 2000], [3200, 3800, 3200, 6000], [3100, 2000, 3100, 3800], [3100, 2000, 3200, 2000], [3100, 3800, 3200, 3800], [3000, 6000, 3200, 6000]].each { |l| s.line('TUONG', *l) }
s.line('TU GIAY', 3150, 2000, 3150, 3800)
[[6000, 200, 6000, 5000], [6200, 200, 6200, 5000], [6300, 1500, 6300, 2500], [6200, 1500, 6300, 1500], [6200, 2500, 6300, 2500], [6000, 5000, 6200, 5000]].each { |l| s.line('TUONG', *l) }
r = R.recognise(s.doc)
walls = rects(r, 'wall').sort
check('cupboard: the thin wall takes over, no opening, no overlap', r['counts'].values_at('door', 'window') == [0, 0] && [[3000, 3200, 200, 2000], [3000, 3100, 2000, 3800], [3000, 3200, 3800, 6000]].all? { |w| walls.include?(w) }, [walls, r['check']].inspect)
check('walls back to back are both read', [[6000, 6200, 200, 5000], [6200, 6300, 1500, 2500]].all? { |w| walls.include?(w) }, walls.inspect)

# Two walls in one line on both sides of a stair hall. The swing of a door elsewhere falls between them.
s = Sheet.new
[0, 200].each { |y| s.line('TUONG', 0, y, 9000, y) }
[0, 200, 3000, 3200, 7000, 7200, 8800, 9000].each { |x| s.line('TUONG', x, 200, x, 7000) }
[7000, 7200].each { |y| s.line('TUONG', 0, y, 9000, y) }
[4000, 4100].each { |y| [[200, 3000], [7200, 8800]].each { |a, b| s.line('TUONG', a, y, b, y) } }
s.arc('CUA', 5000, 4150, 760, 0, 90)
r = R.recognise(s.doc)
check('no wall across the stair hall', rects(r, 'wall').none? { |b| b[0].between?(3100, 6900) && b[2] == 4000 } && r['counts']['door'].zero?, r['parts'].inspect)

# A big sheet: twelve floors and a lot of furniture lines.
s = Sheet.new
12.times do |n|
  s.move([(n % 4) * 20_000, (n / 4) * 25_000])
  draw(s)
  1500.times { |k| s.line('NOI THAT', 500 + k % 70 * 100, 500 + k, 560 + k % 70 * 100, 500 + k) }
  1500.times { |k| s.line('0', 500 + k % 70 * 100, 500 + k * 3, 560 + k % 70 * 100, 540 + k * 3) }
end
big = s.doc
t = Time.now
r = R.recognise(big)
check('twelve plans are listed', r['plans']&.size == 12, JSON.generate(r)[0, 300])
compare('one of twelve plans', R.recognise(big, 'region' => r['plans'][7]['region_mm']))
check('fast enough for a big sheet', Time.now - t < 15, Time.now - t)
puts "     36 000 lines twice: #{(Time.now - t).round(1)} s"

# Columns standing in the wall line, a door hard against a crossing wall, an unexplained break.
s = Sheet.new
[0, 200].each { |y| [[300, 3850], [4150, 5000], [6000, 8000]].each { |a, b| s.line('TUONG', a, y, b, y) } }
[[0, 0], [3850, -50]].each { |x, y| s.poly('COT', [[x, y], [x + 300, y], [x + 300, y + 300], [x, y + 300]]) }
[8000, 8200].each { |x| s.line('TUONG', x, 0, x, 6000) }
s.line('TUONG', 8000, 6000, 8200, 6000)
[3000, 3100].each { |y| s.line('TUONG', 4000, y, 7100, y) }
s.arc('CUA', 8000, 3000, 900, 180, 270)
s.line('CUA', 8000, 3000, 8000, 2100)
r = R.recognise(s.doc)
check('wall runs on through a column', r['parts'].any? { |p| p['type'] == 'wall' && p['x_from'] <= 300 && p['x_to'] == 5000 }, r['parts'].inspect)
check('columns found', r['counts']['column'] == 2, r['counts'].inspect)
check('break without a door is asked about, not filled', r['check'].any? { |c| c.include?('Break of 1000 mm') }, r['check'].inspect)
check('door hard against the crossing wall', rects(r, 'door').any? { |b| close?(b, [7100, 8000, 3050, 3150]) || close?(b[0, 2], [7100, 8000]) }, r['parts'].inspect)

# A double door 200 mm from the walls beside it: its open leaves stand as far from them as a wall is thick.
s = Sheet.new
[[0, 0, 200, 5000], [3400, 0, 3600, 5000], [200, 4800, 3400, 5000], [200, 0, 400, 200], [3200, 0, 3400, 200]].each { |a, b, c, d| s.poly('TUONG', [[a, b], [c, b], [c, d], [a, d]]) }
s.line('TUONG', 400, 200, 400, 1600)
s.line('TUONG', 3200, 200, 3200, 1600)
s.arc('CUA', 400, 200, 1400, 0, 90)
s.arc('CUA', 3200, 200, 1400, 90, 180)
r = R.recognise(s.doc)
check('open leaves are no walls', r['counts'].values_at('wall', 'door') == [4, 1] || r['counts'].values_at('wall', 'door') == [5, 1], r['parts'].inspect)
check('the double door is found at its size', rects(r, 'door').any? { |b| close?(b[0, 2], [400, 3200]) }, r['parts'].inspect)

s = Sheet.new
s.line('TUONG', 0, 0, 5000, 0)
r = R.recognise(s.doc)
check('one line is no wall', r['status'] == 'no_walls')

# A drawing office that puts what lies below the cut, doors, glass and furniture, on a layer called KHUAT.
sheet = Sheet.new
draw(sheet, door: 'A-KHUAT', window: 'A-KHUAT')
r = R.recognise(sheet.doc)
check('doors on a KHUAT layer are doors', r['counts'].values_at('door', 'window') == [3, 3], r['counts'].inspect)

# Names AutoCAD gives to pasted blocks say nothing, also when they hold CD or CS.
check('a pasted block has no role by its name', ['A$C1CD5C04E2', 'xref$0$A$C5CS'.sub('S', '5'), '*U12'].all? { |n| R.role_of(n).nil? } && R.role_of('CD1') == :door, R.role_of('A$C1CD5C04E2').inspect)

# Furniture by the hundred thousand strokes, 8 km from zero.
sheet = Sheet.new(at: [8_200_000, -900_000])
draw(sheet)
sheet.out.concat((0...130_000).flat_map { |i| [0, 'LINE', 8, 'DO DAC', 10, 8_200_300 + (i % 300) * 10, 20, -894_800 + (i / 300) * 14, 11, 8_200_304 + (i % 300) * 10, 21, -894_797 + (i / 300) * 14] })
busy = sheet.doc
t = Time.now
r = R.recognise(busy, 'origin_mm' => [8_200_000, -900_000])
check('a drawing full of furniture is read all the same', r['counts'].values_at('wall', 'door', 'window') == [6, 3, 3] && r['parts'][0]['x_from'].abs < 20_000, [r['counts'], r['parts'][0]].inspect)
check('and soon enough', Time.now - t < 20, Time.now - t)

# The columns of a tower are larger than those of a house.
sheet = Sheet.new
draw(sheet)
sheet.poly('COT', [[1000, 7000], [1800, 7000], [1800, 9000], [1000, 9000]])
r = R.recognise(sheet.doc)
check('a column of 800 x 2000', r['counts']['column'] == 1, r['counts'].inspect)

# A stroke of a door layer right along a car park makes no door of the whole side.
sheet = Sheet.new
[[0, 5000], [60_000, 65_000]].each { |x, y| sheet.poly('TUONG', [[x, 0], [y, 0], [y, 200], [x, 200]]) }
[[0, 200], [64_800, 65_000]].each { |x, y| sheet.poly('TUONG', [[x, 200], [y, 200], [y, 9000], [x, 9000]]) }
sheet.line('CUA DI', 5000, 100, 64_800, 100)
r = R.recognise(sheet.doc)
check('no door of 55 m', (r['parts'] || []).none? { |p| p['type'] != 'wall' && p['x_to'] - p['x_from'] > 8000 }, r['parts'].inspect)

# A DWG comes without texts: nothing says which plan is which floor.
sheet = Sheet.new
draw(sheet)
sheet.move([20_000, 0])
draw(sheet)
r = R.recognise(sheet.doc)
check('plans without any text get no floors', r['plans'].size == 2 && r['plans'].none? { |p| p.key?('storeys') || p.key?('origin_mm') } && r['next_step'].include?('DXF'), r.inspect[0, 400])

# Concrete walls of the tower above, dashed in the plan of the shop floor.
sheet = Sheet.new
draw(sheet)
[[1000, 7000, 1300, 9600], [5600, 7000, 5900, 9600]].each { |a, b, c, d| sheet.poly('VACH KHUAT', [[a, b], [c, b], [c, d], [a, d]]) }
r = R.recognise(sheet.doc)
said = r['check'].grep(/drawn dashed/)
check('dashed walls are not read but said', r['counts']['wall'] == 6 && said.size == 1 && said[0].start_with?('2 pieces') && said[0].include?('x 1000..1300 y 7000..9600'), [r['counts'], r['check']].inspect)

# Windows in front of the facade, with no wall on their line, and one whose frame reaches 50 mm into its wall.
sheet = Sheet.new
draw(sheet)
frame = ->(x0, y0, x1, y1) { sheet.poly('KINH', [[x0, y0], [x1, y0], [x1, y1], [x0, y1]]); sheet.line('KINH', x0, (y0 + y1) / 2.0, x1, (y0 + y1) / 2.0) }
frame.(1000, -700, 3200, -550)
frame.(5000, -700, 7200, -550)
(0..6).each { |i| sheet.line('BAC', 4500, 6000 + i * 150, 6500, 6000 + i * 150) }
r = R.recognise(sheet.doc)
said = r['check'].grep(/window frames/)
check('windows that stand in no wall are said, steps are not', said.size == 1 && said[0].start_with?('2 window') && said[0].include?('x 1000..3200 y -700..-550') && r['counts']['window'] == 3, [r['counts'], r['check']].inspect)
sheet = Sheet.new
[[0, 0, 200, 3000], [0, 5200, 200, 8000], [200, 0, 6000, 200], [200, 7800, 6000, 8000], [5800, 200, 6000, 7800]].each { |a, b, c, d| sheet.poly('TUONG', [[a, b], [c, b], [c, d], [a, d]]) }
sheet.poly('KINH', [[0, 2950], [150, 2950], [150, 5250], [0, 5250]])
sheet.line('KINH', 75, 2950, 75, 5250)
r = R.recognise(sheet.doc)
check('a frame that reaches into the wall is a window', rects(r, 'window').any? { |b| close?(b[2, 2], [3000, 5200]) }, r['parts'].inspect)

# Chains of dimensions: one runs the whole front, one the whole depth with a number written by hand, one is only part of it.
sheet = Sheet.new(at: [5000, 3000])
draw(sheet)
def dim(sheet, a, b, at, along, text = nil)
  p, q, l = along == :x ? [[a, 0], [b, 0], [b, at]] : [[0, a], [0, b], [at, b]]
  p, q, l = [p, q, l].map { |x, y| sheet.pt(x, y) }
  sheet.out.concat([0, 'DIMENSION', 8, 'DIM', 2, '*D1', 70, 32, 13, p[0], 23, p[1], 14, q[0], 24, q[1], 10, l[0], 20, l[1], *(text ? [1, text] : [])])
end
[[0, 3000], [3000, 5000], [5000, 8000]].each { |a, b| dim(sheet, a, b, -1000, :x) }
[[0, 3000], [3000, 5000]].each { |a, b| dim(sheet, a, b, -1500, :x) }
[[0, 7000, '<>'], [7000, 12_000, '5100']].each { |a, b, t| dim(sheet, a, b, -1000, :y, t) }
got = R.recognise(sheet.doc)['plan_project']
check('chains of dimensions are read', got['dimension_rows'].map { |r| r.values_at('along', 'parts_mm') } == [['front', [3000, 2000, 3000]], ['depth', [7000, 5100]]] && got['no_dimension_rows'] == false, got['dimension_rows'].inspect)

got = R.recognise(sheet.doc, 'region' => { 'min_mm' => [4800, 2800], 'max_mm' => [13_200, 15_200] })['plan_project']
check('chains outside the region around the walls are read too', got['dimension_rows'].size == 2, got['dimension_rows'].inspect)

# More parts than one answer holds.
sheet = Sheet.new
(0..15).each { |i| sheet.poly('TUONG', [[0, i * 2000], [30_200, i * 2000], [30_200, i * 2000 + 200], [0, i * 2000 + 200]]) }
(0...15).each { |j| (0..15).each { |i| sheet.poly('TUONG', [[i * 2000, j * 2000 + 200], [i * 2000 + 200, j * 2000 + 200], [i * 2000 + 200, j * 2000 + 2000], [i * 2000, j * 2000 + 2000]]) } }
few, all = [{}, { 'all' => true }].map { |q| R.recognise(sheet.doc, q) }
check('an answer is cut and says so', few['parts'].size == 200 && few['check'].any? { |c| c.include?("of #{all['parts'].size} parts") }, [few['parts'].size, few['counts']].inspect)
check('the plugin itself gets every part', all['parts'].size == all['counts'].values.sum && all['parts'].size > 200 && all['check'].none? { |c| c.include?('Only the first') }, all['parts'].size)
begin
  R.recognise(s.doc, 'layer_roles' => { 'roof' => ['X'] })
  check('unknown role refused', false)
rescue ArgumentError
  check('unknown role refused', true)
end

{ 'TUONG 200' => :wall, 'Tường xây' => :wall, 'A-WALL-FULL' => :wall, 'KT-CUA SO' => :window, 'CỬA ĐI' => :door, 'Cua' => :opening, 'COT BTCT' => :column,
  'KICH THUOC' => :ignore, 'NOI THAT' => :ignore, 'HATCH TUONG' => :wall, 'Layer1' => nil, 'xref$0$TUONG' => :wall }.each do |name, role|
  check("layer #{name}", R.role_of(name) == role, R.role_of(name).inspect)
end

abort "#{$failures} checks failed" if $failures.positive?
puts 'All checks passed.'
