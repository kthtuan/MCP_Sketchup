# Lines between parts of one plane, without SketchUp: ruby tests/test_seams.rb
require_relative '../ai_sketch_bridge/seams'
S = AISketchBridge::SeamPlan
$checks = 0
def check(label, got = nil)
  raise "FAILED: #{label} #{got}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

# A box as SketchUp holds it: six faces, twelve edges named by their corners.
def part(name, x0, y0, z0, x1, y1, z1, look = nil)
  c = [x0, x1].product([y0, y1], [z0, z1]).map { |p| p.map(&:to_f) }
  sides = [[[-1, 0, 0], [0, 1, 3, 2]], [[1, 0, 0], [4, 6, 7, 5]], [[0, -1, 0], [0, 4, 5, 1]], [[0, 1, 0], [2, 3, 7, 6]], [[0, 0, -1], [0, 2, 6, 4]], [[0, 0, 1], [1, 5, 7, 3]]]
  edges = (0..7).to_a.combination(2).select { |a, b| [1, 2, 4].include?(a ^ b) }.map do |a, b|
    { id: "#{name}#{a}#{b}", a: c[a], b: c[b], faces: sides.each_index.select { |i| ([a, b] - sides[i][1]).empty? } }
  end
  { faces: sides.map { |n, k| { normal: n.map(&:to_f), rings: [k.map { |i| c[i] }], look: look } }, edges: edges }
end

# A wall 100 thick beside a column of 200, flush in front.
column = part('c', 0, 0, 0, 200, 200, 3000)
wall = part('w', 200, 0, 0, 2000, 100, 3000)
got = S.find([column, wall])
check('the upright between a column and a wall is a seam on both, in front only', got.keys) { %w[c45 w01].all? { |k| got[k] == [[0.0, 3000.0]] } && !got.key?('c67') && !got.key?('w23') }
check('and where tops and undersides go on') { got['w13'] == [[0.0, 100.0]] && got['c57'] == [[0.0, 100.0]] && got['c46'] == [[0.0, 100.0]] }
check('nothing else') { got.keys.sort == %w[c45 c46 c57 w01 w02 w13] }
check('another colour keeps its line') { S.find([column, part('w', 200, 0, 0, 2000, 100, 3000, 'Red')]).empty? }
check('the same colour does not') { S.find([part('c', 0, 0, 0, 200, 200, 3000, 'Red'), part('w', 200, 0, 0, 2000, 100, 3000, 'Red')]).key?('c45') }
check('a wall set back keeps its line in front') { !S.find([column, part('w', 200, 10, 0, 2000, 110, 3000)]).key?('c45') }
check('parts that only come close keep theirs') { S.find([column, part('w', 203, 0, 0, 2000, 100, 3000)]).empty? }
part_way = S.find([column, part('w', 200, 0, 500, 2000, 100, 1500)])
check('a line is a seam only as far as the wall reaches') { part_way['c45'] == [[500.0, 1500.0]] }
check('two walls one over the other join into one') { S.find([column, part('w', 200, 0, 0, 2000, 100, 1500), part('v', 200, 0, 1500, 2000, 100, 3000)])['c45'] == [[0.0, 3000.0]] }

inner = S.find([column, wall, part('t', 0, -2000, 0, 200, 0, 3000)])
check('the inner corner where another wall stands against the column keeps its line', inner.keys) { %w[c45 w01 t67].none? { |k| inner.key?(k) } }
half = S.find([column, wall, part('t', 0, -2000, 0, 200, 0, 1200)])
check('above that wall the line is a seam again') { half['c45'] == [[1200.0, 3000.0]] && half['w01'] == [[1200.0, 3000.0]] }

paint = ->(p) { p.merge(faces: p[:faces].map { |f| f.merge(skin: true) }) }
check('a line under paint is a seam as well') { S.find([column, wall, paint.(part('p', 0, -5, 0, 2000, 0, 3000, 'White'))])['c45'] == [[0.0, 3000.0]] }
check('also where one sheet of paint ends and the next begins') { S.find([part('u', 0, 0, 3000, 200, 200, 6000), column, paint.(part('p', 0, -5, 0, 200, 0, 3000, 'White')), paint.(part('q', 0, -5, 3000, 200, 0, 6000, 'White'))])['c15'] == [[0.0, 200.0]] }

sheets = [column, part('u', 0, 0, 3000, 200, 200, 6000), paint.(part('p', 0, -5, 0, 200, 0, 3000, 'White')), paint.(part('q', 0, -5, 3000, 200, 0, 6000, 'White'))]
check('the back edge between two sheets does not shine through either') { S.find(sheets).slice('p37', 'q26').values == [[[0.0, 200.0]]] * 2 }

# A wall that runs 1 mm into the column, with a window up to that column: the back edge of the sill is a corner.
post = part('c', 0, 0, 0, 200, 200, 3000)
under = part('w', 0, 199, 0, 200, 3000, 900)
under[:edges] = [{ id: 'sill', a: [0.0, 200.0, 900.0], b: [200.0, 200.0, 900.0], faces: [6] }]
under[:faces] << { normal: [0.0, 1.0, 0.0], rings: [[[0.0, 200.0, 900.0], [0.0, 200.0, 2100.0], [200.0, 200.0, 2100.0], [200.0, 200.0, 900.0]]], look: nil }
check('a sill keeps its line at the column') { !S.find([post, under]).key?('sill') }

# Its jamb lies in one plane with a wall that goes on beside it: that line is a seam.
jambs = { faces: under[:faces], edges: [{ id: 'jamb', a: [0.0, 200.0, 900.0], b: [0.0, 200.0, 2100.0], faces: [6] }] }
high_end = { normal: [0.0, -1.0, 0.0], rings: [[[0.0, 199.0, 0.0], [200.0, 199.0, 0.0], [200.0, 199.0, 3000.0], [0.0, 199.0, 3000.0]]], look: nil }
check('a window beside a wall in the plane of its jamb leaves no line') { S.find([jambs.merge(faces: jambs[:faces] + [high_end]), part('t', -2000, 0, 0, 0, 200, 3000)])['jamb'] == [[0.0, 1200.0]] }

# The same storey twice, the slab lies on the upper one only.
low, high = [0, 3000].map { |z| part('c', 0, 0, z, 200, 200, z + 3000) }
check('a line of a copied storey is a seam only where it is one in every copy') { !S.find([low, high, part('s', -500, 0, 6000, 900, 900, 6100)]).key?('c04') }

# A house turned by 30 degrees.
turn = ->(p) { c, s = Math.cos(Math::PI / 6), Math.sin(Math::PI / 6); [p[0] * c - p[1] * s, p[0] * s + p[1] * c, p[2]] }
turned = [column, wall].map { |p| { faces: p[:faces].map { |f| f.merge(normal: turn.(f[:normal]), rings: f[:rings].map { |r| r.map(&turn) }) }, edges: p[:edges].map { |e| e.merge(a: turn.(e[:a]), b: turn.(e[:b])) } } }
check('a turned house reads the same') { S.find(turned).keys.sort == got.keys.sort }

many = (0...40).flat_map { |i| (0...30).flat_map { |k| [part("c#{i}.#{k}.", i * 3000, k * 4000, 0, i * 3000 + 200, k * 4000 + 200, 3000), part("w#{i}.#{k}.", i * 3000 + 200, k * 4000, 0, i * 3000 + 3000, k * 4000 + 100, 3000)] } }
t = Time.now
n = S.find(many).size
check('2400 parts in good time', [n, Time.now - t]) { n > 9000 && Time.now - t < 15 }
puts "seams: #{$checks} checks passed in #{(Time.now - t).round(1)} s"
