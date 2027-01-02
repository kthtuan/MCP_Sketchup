# What was changed in 3D goes back into the 2D plan, and a model without a plan is read into one. Without SketchUp:
# ruby tests/test_plan_sync.rb
%w[wall_openings bent_walls structure_fit create_walls plan_check plan_edit plan2d plan_sync].each { |f| require_relative "../ai_sketch_bridge/#{f}" }
S = AISketchBridge::PlanSync
P2 = AISketchBridge::Plan2d
B = AISketchBridge::BentWalls

def check(label)
  raise "FAILED: #{label}" unless yield

  puts "ok - #{label}"
end

def part(id, type, x0, x1, y0, y1, more = {})
  { 'id' => id, 'type' => type, 'storey' => 1, 'x_from' => x0, 'x_to' => x1, 'y_from' => y0, 'y_to' => y1 }.merge(more)
end

TYPES = { 'wall' => [{ 'id' => 'g220', 'name' => 'Tường gạch 200', 'thick' => 200 }, { 'id' => 'Tường 300', 'name' => 'Tường 300', 'thick' => 300 }],
          'door' => [{ 'id' => 'Cửa 900x2200', 'name' => 'Cửa 900x2200', 'wide' => 900, 'height' => 2200 }] }.freeze

def doc(*more)
  JSON.parse(JSON.generate('version' => 1, 'types' => TYPES, 'grids' => [],
                           'storeys' => [{ 'storey' => 1, 'name' => 'Tầng 1', 'base_mm' => 0, 'top_mm' => 3480 }, { 'storey' => 2, 'name' => 'Tầng 2', 'base_mm' => 3600, 'top_mm' => 6900 }],
                           'parts' => [part('W1', 'wall', 0, 6000, 0, 200, 'kind' => 'g220'), part('W2', 'wall', 0, 200, 200, 4000, 'kind' => 'g220'),
                                       part('D1', 'door', 1000, 1900, 0, 200, 'in' => 'W1', 'height_mm' => 2200, 'kind' => 'Cửa 900x2200'),
                                       part('S1', 'window', 3000, 4200, 0, 200, 'in' => 'W1', 'height_mm' => 1400, 'base_mm' => 900), *more]))
end

# The model as the plan built it: links, and the solids in it.
def built(doc)
  links = P2.bodies(doc)[0].each_with_index.map { |b, i| S.link([b[:id]], i + 1, 'PLAN-2D', S.expected(b)) }
  [links, links.to_h { |l| [l['entity'], JSON.parse(JSON.generate(l.slice(*S::SHAPE)))] }]
end

def of(doc, id) = doc['parts'].find { |p| p['id'] == id }

def box(doc, id) = of(doc, id)&.values_at('x_from', 'x_to', 'y_from', 'y_to')

def entity(links, id) = links.find { |l| l['ids'] == [id] }['entity']

def shift(solid, *by)
  solid['box'] = solid['box'].each_with_index.map { |v, i| v + by[i % 3] }
end

# What the model shows is what a build of the drawing would give.
def agrees?(doc, links, now)
  bodies = P2.bodies(doc)[0].to_h { |b| [b[:id], S.expected(b)] }
  links.all? { |l| l['ids'].all? { |id| bodies[id] && S.same?(bodies[id], now[l['entity']]) } } && bodies.size == links.sum { |l| l['ids'].size }
end

plan = doc
links, now = built(plan)
check('nothing changed, nothing to take') { S.pull(plan, links, now).then { |d, _, did| d == plan && !S.any?(did) } }

shift(now[entity(links, 'W1')], 0, -500, 0)
moved, after, did = S.pull(plan, links, now)
check('a wall moved in 3D moves in the plan, with its doors') { box(moved, 'W1') == [0, 6000, -500, -300] && box(moved, 'D1') == [1000, 1900, -500, -300] && did['changed'] == ['W1'] }
check('it keeps its type, and the walls beside it stay') { of(moved, 'W1')['kind'] == 'g220' && box(moved, 'W2') == box(plan, 'W2') && of(moved, 'W1')['height_mm'].nil? }
check('a build would leave it as it is') { agrees?(moved, after, now) }
check('the drawing that was sent is not touched') { box(plan, 'W1') == [0, 6000, 0, 200] }
shift(now[entity(links, 'W1')], 0, 500, 0)
check('Undo in 3D brings the plan back') { S.pull(moved, after, now)[0] == plan }

links, now = built(plan)
now[entity(links, 'W1')]['box'][3] = 7000
longer, after, = S.pull(plan, links, now)
check('a wall made longer') { box(longer, 'W1') == [0, 7000, 0, 200] && box(longer, 'D1') == [1000, 1900, 0, 200] && agrees?(longer, after, now) }
now[entity(links, 'W1')].then { |s| s['box'][0] = -1000; s['openings'].each { |o| o[0] += 1000; o[1] += 1000 } }
both, after, = S.pull(longer, after, now)
check('and at its start: its doors stay where they are') { box(both, 'W1') == [-1000, 7000, 0, 200] && box(both, 'D1') == [1000, 1900, 0, 200] && agrees?(both, after, now) }

links, now = built(plan)
now[entity(links, 'W1')]['box'][4] = 300
thick, after, = S.pull(plan, links, now)
check('a thicker wall keeps its sort: another size of the same type, not any wall as thick') { of(thick, 'W1')['kind'] == 'Tường gạch 300' && thick['types']['wall'].last == { 'id' => 'Tường gạch 300', 'name' => 'Tường gạch 300', 'thick' => 300 } }
check('and its doors with their types') { box(thick, 'D1') == [1000, 1900, 0, 300] && of(thick, 'D1')['kind'] == 'Cửa 900x2200' && of(thick, 'S1') && agrees?(thick, after, now) }

links, now = built(plan)
now[entity(links, 'W1')]['box'][5] = 2600
low, after, = S.pull(plan, links, now)
check('a lower wall gets a height of its own') { of(low, 'W1')['height_mm'] == 2600 && agrees?(low, after, now) }
now[entity(links, 'W1')]['box'][5] = 3480
check('back at the height of the storey it follows the storey again') { of(S.pull(low, after, now)[0], 'W1')['height_mm'].nil? }

links, now = built(plan)
now[entity(links, 'W1')]['openings'] = [[1000, 2000, 0, 2200], [3000, 4200, 600, 2300], [4800, 5400, 900, 1500]]
cut, after, = S.pull(plan, links, now)
check('a door made wider, a lower sill and a new window') { box(cut, 'D1')[0, 2] == [1000, 2000] && of(cut, 'D1')['kind'] == 'Cửa 1000x2200' && of(cut, 'S1').values_at('base_mm', 'height_mm') == [600, 1700] && box(cut, 'S2') == [4800, 5400, 0, 200] && agrees?(cut, after, now) }
now[entity(links, 'W1')]['openings'] = [[3000, 4200, 600, 2300], [4800, 5400, 900, 1500]]
check('a door that was filled goes') { S.pull(cut, after, now)[0].then { |d| of(d, 'D1').nil? && of(d, 'S1') && of(d, 'S2') } }

links, now = built(plan)
now[entity(links, 'W1')] = nil
less, after, did = S.pull(plan, links, now)
check('a wall deleted in 3D goes with its doors') { less['parts'].map { |p| p['id'] } == ['W2'] && did['removed'] == ['W1'] && after.size == 1 }
check('the whole house deleted is no change to the drawing') { S.pull(plan, links, now.transform_values { nil }).then { |d, _, x| x['lost'] && d == plan } }
again = { 'entity' => '90', 'name' => 'W1', 'type' => 'wall', 'house' => 'PLAN-2D', 'solid' => links[0].slice(*S::SHAPE) }
check('cut and pasted in place it is the same wall') { S.pull(plan, links, now, [again]).then { |d, l, x| d == plan && l[0]['entity'] == '90' && x['removed'].empty? } }

links, now = built(plan)
copy = JSON.parse(JSON.generate(links[0].slice(*S::SHAPE)))
shift(copy, 0, 5000, 0)
more, after, did = S.pull(plan, links, now, [again.merge('solid' => copy)])
check('a copied wall is a new wall of the same type, with new doors') { did['added'] == ['W3'] && of(more, 'W3')['kind'] == 'g220' && more['parts'].count { |p| p['in'] == 'W3' } == 2 && agrees?(more, after, now.merge('90' => copy)) }

# A wall between columns is drawn in pieces.
plan = doc(part('C1', 'column', 2200, 2400, 0, 200))
links, now = built(plan)
check('the plan has one wall, the model two') { links.map { |l| l['ids'][0] }.sort == %w[C1 W1 W1.2 W2] }
now[entity(links, 'W1.2')]['box'][3] = 6500
pulled, after, = S.pull(plan, links, now)
check('the free end of a cut wall') { box(pulled, 'W1') == [0, 6500, 0, 200] && agrees?(pulled, after, now) }
links, now = built(plan)
%w[W1 W1.2].each { |id| now[entity(links, id)]['box'][4] = 100 }
thin, after, = S.pull(plan, links, now)
check('both pieces made thinner are one thinner wall') { box(thin, 'W1') == [0, 6000, 0, 100] && of(thin, 'W1')['kind'] == 'Tường gạch 100' && agrees?(thin, after, now) }
links, now = built(plan)
shift(now[entity(links, 'W1.2')], 0, 900, 0)
apart, after, did = S.pull(plan, links, now)
check('a piece that goes its own way becomes a wall, with its window') { box(apart, 'W1') == [0, 2200, 0, 200] && box(apart, 'W3') == [2400, 6000, 900, 1100] && of(apart, 'S1')['in'] == 'W3' && box(apart, 'S1') == [3000, 4200, 900, 1100] && did['added'] == ['W3'] && agrees?(apart, after, now) }
links, now = built(plan)
now[entity(links, 'W1')] = nil
check('a piece deleted takes its door along') { S.pull(plan, links, now)[0].then { |d| box(d, 'W1') == [2400, 6000, 0, 200] && of(d, 'D1').nil? && of(d, 'S1')['in'] == 'W1' } }

plan = doc(part('SL1', 'slab', 0, 6000, 0, 4000, 'storey' => 2, 'height_mm' => 120), part('B1', 'beam', 0, 6000, 1900, 2100, 'storey' => 2, 'height_mm' => 400))
links, now = built(plan)
now[entity(links, 'B1')]['box'][2] -= 100
now[entity(links, 'SL1')]['box'][4] = 4500
deep, after, = S.pull(plan, links, now)
check('a deeper beam and a larger slab') { of(deep, 'B1')['height_mm'] == 500 && of(deep, 'B1')['top_mm'].nil? && box(deep, 'SL1') == [0, 6000, 0, 4500] && P2.bodies(deep)[0].select { |b| %w[B1 SL1].include?(b[:id]) }.all? { |b| S.same?(S.expected(b), now[entity(after, b[:id])]) } }
now[entity(links, 'SL1')]['points'] = [[0, 0], [6000, 0], [6000, 3000], [3000, 3000], [3000, 4500], [0, 4500]]
check('a corner cut out of a slab') { of(S.pull(deep, after, now)[0], 'SL1')['points_mm'].size == 6 }

links, now = built(plan)
now[entity(links, 'W1')] = { 'box' => [0, 0, 0, 5000, 3000, 3480], 'odd' => 'nghiêng so với trục X, Y' }
odd, after, did = S.pull(plan, links, now)
check('a wall turned askew stays as it was in the plan, and a build asks') { odd == plan && did['odd'] == ['W1'] && !S.same?(after[0], now['1']) }

# ---- a model without a plan
def upright(x0, y0, z0, x1, y1, z1, openings = [])
  { 'box' => [x0, y0, z0, x1, y1, z1], 'along' => x1 - x0 >= y1 - y0 ? 'x' : 'y', 'openings' => openings }
end

def flat(*box) = { 'box' => box, 'openings' => [] }

def found(n, type, solid, more = {}) = { 'entity' => n.to_s, 'name' => '', 'type' => type, 'level' => nil, 'solid' => solid }.merge(more)

model = [found(1, 'wall', upright(0, 0, 0, 8000, 200, 3480, [[1000, 1900, 0, 2200], [3000, 4200, 900, 2300]]), 'name' => 'W1'),
         found(2, nil, upright(0, 200, 0, 200, 2900, 3480)),
         found(3, 'column', upright(7800, 200, 0, 8000, 500, 3480)),
         found(4, 'slab', flat(0, 0, 3480, 8000, 6000, 3600)),
         found(5, 'beam', upright(0, 2900, 3200, 8000, 3100, 3480)),
         found(6, 'wall', upright(0, 0, 3600, 8000, 200, 6900)),
         found(7, 'slab', flat(0, 0, 6900, 8000, 6000, 7020)),
         found(8, nil, flat(1000, 1000, 0, 1600, 1500, 750)),
         found(9, 'wall', { 'box' => [0, 0, 0, 100, 100, 3000], 'odd' => 'nghiêng so với trục X, Y' })]
got = S.recognise(model)
read, = AISketchBridge::PlanEdit.merge(nil, got['ops'])
check('the storeys of a house') { read['storeys'].map { |s| s.values_at('storey', 'name', 'base_mm', 'top_mm') } == [[1, 'Tầng 1', 0, 3480], [2, 'Tầng 2', 3600, 6900], [3, 'Mái', 7020, 10_020]] }
check('its walls, columns, slabs, beams, doors and windows') { read['parts'].map { |p| p['type'] }.tally == { 'wall' => 3, 'door' => 1, 'window' => 1, 'column' => 1, 'slab' => 2, 'beam' => 1 } }
check('a slab is the floor of the storey over it') { read['parts'].select { |p| p['type'] == 'slab' }.map { |p| p['storey'] } == [2, 3] }
check('furniture is left out, a slanted wall is counted') { got['links'].none? { |l| l['entity'] == '8' } && got['left_out'] == { 'nghiêng so với trục X, Y' => 1 } }
now = model.to_h { |f| [f['entity'], f['solid']] }
S.sizes_back(read, got['links'], now, read['parts'].map { |p| p['id'] })
check('heights the storey gives are left to it') { read['parts'].none? { |p| p['type'] == 'wall' && p['height_mm'] } }
check('a build of what was read would give the same solids') { agrees?(read, got['links'], now) }
check('what is in the plan already gets other names') { S.recognise([found(1, 'wall', upright(0, 9000, 0, 800, 9200, 3000), 'name' => 'W1')], doc)['ops'].then { |o| o['add'][0]['id'] == 'W3' && o['storeys'].nil? } }
levels = [['LVL-01', 0], ['LVL-02', 3600]].each_with_index.map { |(n, z), i| found(i + 1, 'wall', upright(0, 0, z, 5000, 200, z + 3000), 'level' => n) }
check('storeys keep the names of their groups') { S.recognise(levels)['ops']['storeys'].map { |s| s['name'] } == %w[LVL-01 LVL-02] }

check('names and tags say what a part is') { ['A-WALL', 'Tường 220', 'S-COLUMN', 'Cột C1', 'D. BEAM', 'Dầm D1', 'Sàn tầng 2', 'vach BTCT'].map { |t| S.named(t) } == %w[wall wall column column beam beam slab wall] }
check('or that it is none') { ['A-FINISH-WALL', 'A-DOOR', 'Cầu thang', 'S-GROUND-BEAM', 'Lát sàn'].none? { |t| S.named(t) } && S.named('Group#12').nil? && S.never?('A-FINISH-FLOOR') && !S.never?('A-DOOR') }
check('storey groups') { ['LVL-ROOF', 'Tầng 2', 'Hầm B1', 'Trệt'].all? { |t| S.storey?(t) } && !S.storey?('Nhà mái Thái') }

# An L of walls, one body: outer corner at zero, 6 m along x, 4 m along y, 200 thick.
ring = [[0, 0], [6000, 0], [6000, 200], [200, 200], [200, 4000], [0, 4000]]
faces = ring.zip(ring.rotate).map do |a, b|
  long = Math.hypot(b[0] - a[0], b[1] - a[1])
  { ring: [[*a, 0.0], [*b, 0.0], [*b, 3000.0], [*a, 3000.0]], holes: [], normal: [(b[1] - a[1]) / long, -(b[0] - a[0]) / long, 0.0] }
end
faces << { ring: ring.reverse.map { |p| [*p, 0.0] }, holes: [], normal: [0.0, 0.0, -1.0] } << { ring: ring.map { |p| [*p, 3000.0] }, holes: [], normal: [0.0, 0.0, 1.0] }
bent = S.bent(B.stretches(faces), 6000 * 200 + 3800 * 200)
check('a wall that turns a corner is two walls that meet') { bent.map { |s| s['box'] }.sort == [[0, 0, 0, 6000, 200, 3000], [0, 200, 0, 200, 4000, 3000]] || bent.map { |s| s['box'] }.sort == [[0, 0, 0, 200, 4000, 3000], [200, 0, 0, 6000, 200, 3000]] }
check('what straight walls do not make up is not read') { S.bent(B.stretches(faces), 5_000_000).nil? }
whole = { 'box' => [0, 0, 0, 6000, 4000, 3000], 'openings' => [], 'stretches' => bent }
got = S.recognise([found(1, 'wall', whole)])
read, = AISketchBridge::PlanEdit.merge(nil, got['ops'])
check('one solid stands for both') { got['links'][0]['ids'] == %w[W1 W2] && read['parts'].size == 2 }
gone = JSON.parse(JSON.generate(whole))
shift(gone, 0, 700, 0)
gone['stretches'].each { |s| shift(s, 0, 700, 0) }
went, after, = S.pull(read, got['links'], { '1' => gone })
check('and both move with it') { went['parts'].zip(read['parts']).all? { |a, b| a['y_from'] == b['y_from'] + 700 && a['x_from'] == b['x_from'] } && S.same?(after[0], gone) }

# ---- deleted in 3D, and back with Undo
plan = doc
links, now = built(plan)
all = now.dup
at = entity(links, 'W1')
now[at] = nil
less, after, = S.pull(plan, links, now)
kept = S.lost([plan, links], [less, after], now)
back, again, ids = S.returned(less, after, kept)
check('a wall that Undo brings back is the same wall, with its doors') { kept.keys == [at] && less['parts'].size == 1 && ids.sort == %w[D1 S1 W1] && back['parts'].sort_by { |p| p['id'] } == plan['parts'].sort_by { |p| p['id'] } && agrees?(back, again, all) }
back, again, ids = S.returned(plan, after, kept)
check('an undo in the panel was first: only its solid is tied to it again') { back == plan && ids.empty? && agrees?(back, again, all) }
other = JSON.parse(JSON.generate(less))
other['parts'] << part('W1', 'wall', 9000, 9900, 0, 200)
check('another wall drawn under its name since is left alone') { S.returned(other, after, kept) == [other, after, []] }

# ---- what was read from a model is never cut or taken away by what stands around it
steps = [[0, 0], [5000, 0], [5000, 2800], [2000, 2800], [2000, 3100], [0, 3100]]
model = [found(1, 'wall', upright(0, 0, 0, 900, 200, 2000), 'name' => 'GF_T4'),
         found(2, 'column', upright(-200, -200, 0, 1000, 1000, 3000), 'name' => 'C9'),
         found(3, 'wall', upright(0, 4000, 0, 5000, 4200, 3100).merge('contour' => steps), 'name' => 'T5'),
         found(4, 'beam', upright(0, 4000, 2600, 5000, 4200, 3000), 'name' => 'B9'), found(5, 'slab', flat(0, 0, 3000, 5000, 5000, 3120), 'name' => 'SL9')]
got = S.recognise(model)
read, = AISketchBridge::PlanEdit.merge(nil, got['ops'])
now = model.to_h { |f| [f['entity'], f['solid']] }
S.sizes_back(read, got['links'], now, read['parts'].map { |p| p['id'] })
check('a wall inside of a column, a beam in a wall, a stepped top: all as they are') { agrees?(read, got['links'], now) }
more = JSON.parse(JSON.generate(read))
more['parts'] << part('W1', 'wall', -3000, 3000, 4050, 4150, 'kind' => 'g')
ids = P2.bodies(more)[0].to_h { |b| [b[:id], S.expected(b)] }
check('a wall drawn across them is cut, they are not') { model.all? { |f| S.same?(ids[f['name']], f['solid']) } }
wide = JSON.parse(JSON.generate(read))
of(wide, 'T5')['x_to'] = 10_000
check('a stepped top stretches with its wall') { S.expected(P2.bodies(wide)[0].find { |b| b[:id] == 'T5' })['contour'].map(&:first).sort == [0, 0, 4000, 4000, 10_000, 10_000] }
old = JSON.parse(JSON.generate(read))
old['parts'].each { |p| p.delete('as_is') || true }.each { |p| p.delete('top_points_mm') }
check('a file of 1.35.0 gets the marks when it is opened') { agrees?(S.marked(old, got['links']), got['links'], now) }

# ---- tags of templates, old and new, and a house that carries its storeys on tags
check('the tags of a template say the same in each writing') { [%w[4_wall 6_partition], ['A. WALL'], ['5_column', 'S. COLUMN'], ['5_beam', 'S. BEAM'], ['5_slab', 'S. SLAB']].map { |l| l.map { |t| S.named(t) }.uniq } == [['wall'], ['wall'], ['column'], ['beam'], ['slab']] }
check('linings, footings, rooms and holes are no parts') { ['7_finishing_wall', 'A. COVERING WALL', 'A. CURTAIN WALL', '6_curtain_wall', '5_footing', '4_zones', '6_opening', '#opening'].all? { |t| S.never?(t) } }
check('doors are known as doors') { ['7_doors', '6_window', 'A. DOOR', 'A-WINDOW', 'Cửa D1'].all? { |t| S.door?(t) } && !S.door?('A. WALL') }
check('stairs by tag and name') { ['4_stair', 'A. STAIR', 'Cầu thang 1'].all? { |t| S.stair?(t) } && ['GF_wallstair', 'Lan can cầu thang', 'Thang máy'].none? { |t| S.stair?(t) } }
check('storeys by tag') { ['3_01-GF', '3_99-RF', '3. LEVEL 1', '3. GROUND', 'LVL-02'].all? { |t| S.storey?(t) } && ['3----------BUILDING STOREY', '4_wall', '3 cửa'].none? { |t| S.storey?(t) } && S.level_name('3_03-1F') == '1F' && S.level_name('3. LEVEL 1') == 'LEVEL 1' }
floor = ->(n, tag, z) { [found(n, 'wall', upright(0, 0, z, 15_000, 200, z + 3200), 'level' => tag), found(n + 1, 'column', upright(0, 0, z, 200, 300, z + 3200), 'level' => tag), found(n + 2, 'slab', flat(0, 0, z - 150, 15_000, 5000, z), 'level' => tag), found(n + 3, 'beam', flat(2000, 0, z + 2200, 4000, 200, z + 2400), 'level' => tag)] }
model = floor.call(1, '3_01-GF', 0) + floor.call(11, '3_03-1F', 3600) + [found(30, 'column', flat(-400, -400, -1250, 800, 800, -500), 'level' => '3_01-GF'), found(31, 'slab', flat(0, 0, 6850, 15_000, 5000, 7000), 'level' => '3_99-RF'), found(32, 'slab', flat(0, 0, 1650, 1200, 2400, 1800), 'level' => '3_01-GF')]
got = S.recognise(model)
check('two storeys and a roof, none for a lintel or a landing') { got['ops']['storeys'].map { |s| s.values_at('name', 'base_mm') } == [['GF', 0], ['1F', 3600], ['Mái', 7000]] }
check('footings and lintels are left out and told') { got['left_out'] == { 'là móng' => 1, 'là đà cửa, lanh tô' => 2 } && got['ops']['add'].map { |p| p['type'] }.tally == { 'wall' => 2, 'column' => 2, 'slab' => 4 } }
puts 'plan sync: OK'
