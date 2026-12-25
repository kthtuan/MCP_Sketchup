# The door folder of an office: what is listed, what is shared, and how a file is laid into the
# frame of a unit. ruby tests/test_company_doors.rb
require 'tmpdir'
module AISketchBridge; end
require_relative '../ai_sketch_bridge/company_doors'
require_relative '../ai_sketch_bridge/door_samples'
C = AISketchBridge::CompanyDoors

def check(label, ok, detail = nil)
  raise "FAILED: #{label} #{detail.inspect}" unless ok

  puts "ok - #{label}"
end

def refused(label, match)
  yield
rescue StandardError => e
  check(label, e.message =~ match, e.message)
else
  raise "FAILED (no error): #{label}"
end

Dir.mktmpdir do |tmp|
  C.home = File.join(tmp, 'home')
  check('no folder, no files', C.files == { 'files' => [], 'more' => false } && C.presets == [])
  root = File.join(tmp, 'Cửa [công ty]')
  ['Cửa đi', 'Cửa sổ/Nhôm', '.ẩn'].each { |d| FileUtils.mkdir_p(File.join(root, d)) }
  ['B.skp', 'a.SKP', 'a.skb', 'Cửa đi/D 01.skp', 'Cửa sổ/Nhôm/S1.skp', '.ẩn/x.skp'].each { |f| File.write(File.join(root, f), '') }
  C.folder = root.tr('/', '\\')
  list = C.files['files']
  check('files of all folders, the top first, no backups or hidden folders', list.map { |f| f['file'] } == ['a.SKP', 'B.skp', 'Cửa đi/D 01.skp', 'Cửa sổ/Nhôm/S1.skp'], list)
  check('name and group for the window', list[2].values_at('name', 'group') == ['D 01', 'Cửa đi'] && list[0]['group'] == '')

  C.remember('Cửa đi/D 01.skp', 900, 2200, 'door')
  C.presets = [{ 'name' => 'P', 'type' => 'wood_flat' }]
  C.remember('B.skp', 1200, 1400, 'window')
  check('sizes and saved types share a file without losing each other', C.info('Cửa đi/D 01.skp') == { 'width_mm' => 900, 'height_mm' => 2200, 'kind' => 'door', 'shape' => 'rectangular' } && C.presets.size == 1 && C.files['files'][1]['width_mm'] == 1200)
  check('nothing half written stays behind', Dir.children(root).none? { |f| f.end_with?('.part') })
  C.remember('a.SKP', 1000, 2600, 'door', 'half_round')
  check('an arched file is remembered as one', C.info('a.SKP')['shape'] == 'half_round')
  refused('a size must make sense', /100/) { C.remember('B.skp', 5, 2200, 'door') }
  File.write(File.join(root, C::SHARED), '{"files": {"B.skp": {"width_mm": "9"}}, "presets": "x"}')
  check('a damaged file of the office does no harm', C.info('B.skp').nil? && C.presets == [])
  File.write(File.join(root, C::SHARED), '{')
  check('nor one that cannot be read', C.files['files'].size == 4)

  check('a file of the folder is found', C.path('Cửa đi/D 01.skp') == File.join(root, 'Cửa đi/D 01.skp'))
  ['../x.skp', '/etc/x.skp', 'C:/x.skp', 'Cửa đi\\..\\..\\x.skp', 'a.skb', nil].each { |f| refused("not #{f.inspect}", /inside the company door folder/) { C.path(f) } }
  refused('a file that is gone', /Không thấy file/) { C.path('gone.skp') }

  # What the file dialog and the path field give.
  File.delete(File.join(root, C::SHARED))
  C.folder = nil
  check('pointing at a file takes its folder', C.choose(File.join(root, 'Cửa đi/D 01.skp').tr('/', '\\')) == 'D 01.skp' && C.folder == File.join(root, 'Cửa đi') && C.files['files'].size == 1)
  check('one folder up', C.above == root)
  check('a pasted folder, in quotes, with a slash at the end', C.choose(" \"#{root}/\" ").nil? && C.folder == root)
  refused('a path that is not there', /Không thấy thư mục/) { C.choose(File.join(tmp, 'nowhere')) }
  refused('a file that is not there', /Không thấy file/) { C.choose(File.join(root, 'nothing.skp')) }
  refused('nothing at all', /Chưa có đường dẫn/) { C.choose(' ""') }
  check('a wrong path leaves the folder alone', C.folder == root)
  C.folder = '/'
  check('nothing above the top', C.above.nil?)
  C.folder = root
  %w[1035502 1035777].each { |d| FileUtils.mkdir_p(File.join(root, d)) && File.write(File.join(root, d, '3D.skp'), '') }
  check('files of the same name are told apart by their folder', C.files['files'].map { |f| f['name'] }.then { |n| n.include?('1035502 / 3D') && n.include?('1035777 / 3D') && n.include?('D 01') })

  FileUtils.mkdir_p(File.join(root, 'many'))
  (C::MAX_FILES + 5).times { |i| File.write(File.join(root, 'many', "#{i}.skp"), '') }
  check('a very large folder is cut off and says so', C.files.then { |r| r['files'].size == C::MAX_FILES && r['more'] })
  # A folder with everything in it, as downloaded.
  mixed = File.join(tmp, 'Tai ve')
  ['CỬA ĐI/1141520', '00-Lamp/TUONG', 'LOCK SET/01 door', 'window seat'].each { |d| FileUtils.mkdir_p(File.join(mixed, d)) }
  File.write(File.join(mixed, '._Window.skp'), '')
  doors = ['PENTEK_RP+Hermetic+70FP_SingleLeaf_Glazed_Fire_Door', 'CUANHUA', 'cuavom', 'Cổng sắt', 'CONG HIEN DAI', 'CỬA ĐI/1141520/3D', 'French+Doors', 'Porta_Principal', 'S1', 'Vách kính', 'Window 3', 'Fire door with lock', 'cua+ve+sinh']
  rest = ['Office+Chairs', 'Outdoor+Chair', 'Samsung+Smart+TV', 'tu locker', 'Wooden+floor+2+light', 'Công trình A', 'HB106-K-GNM-GBT', 'giuongdep', 'Portable+Fan', 'Ke_Cong', 'Tấm Kệ Cong', 'MECO cabinet glass doors', 'KARE shelf 2 doors', 'taynamcua', 'Indoor_Door_Handle', 'Door Hinge', 'WindowBlinds', 'urinal_partition', 'COLUMNAS CUADRADAS', 'rem cua trang', 'window seat/SOFABED', '00-Lamp/TUONG/SIMES+WINDOW', 'LOCK SET/01 door/taynam', 'MINI+COOPER+3+PORTE', 'Porte+couteaux']
  (doors + rest).each { |f| File.write(File.join(mixed, "#{f}.skp"), '') }
  C.folder = mixed
  shown = C.files['files'].reject { |f| f['other'] }.map { |f| f['file'].delete_suffix('.skp') }
  check('only what is called a door is offered first', shown.sort == doors.sort, { missing: doors - shown, wrong: shown - doors })
  check('the rest is still there', C.files['files'].size == doors.size + rest.size)
  thing = { min: [0, 0, 0], max: [2543, 700, 1188], whole: true }
  refused('a chair is not placed as a door', /có thể không phải cửa/) { C.guess('Office+Chairs.skp', thing) }
  refused('nor a television that is far too large', /có thể không phải cửa/) { C.guess('Samsung+Smart+TV.skp', { min: [0, 0, 0], max: [26_035, 900, 15_169] }) }
  C.remember('tu locker.skp', 900, 2200, 'door')
  check('a file the office gave a size counts as a door', C.files['files'].find { |f| f['file'] == 'tu locker.skp' }['other'].nil?)
  (C::MAX_FILES + 5).times { |i| File.write(File.join(mixed, "a chair #{i}.skp"), '') }
  check('doors come first where there are too many files', C.files.then { |r| !r['more'] && r['others'] == rest.size - 1 + C::MAX_FILES + 5 && r['files'].size == C::MAX_FILES && r['files'].count { |f| !f['other'] } == doors.size + 1 })
  C.folder = File.join(root, 'many')
  check('nothing is hidden where no name says door', C.files['files'].none? { |f| f['other'] })
  C.folder = File.join(tmp, 'gone')
  refused('a folder that is not there', /Không mở được thư mục/) { C.files }
end

box = { min: [-50.0, 0.0, 0.0], max: [950.0, 100.0, 2250.0] }
put = ->(m, p) { (0..2).map { |i| (m[i] * p[0] + m[4 + i] * p[1] + m[8 + i] * p[2] + m[12 + i]).round(3) } }
spec = { 'width_mm' => 900, 'height_mm' => 2200, 'wall_mm' => 200 }
m = C.matrix(box, [900, 2200], spec, 'door')
check('own size: moved only, over the opening on both sides, in the middle of the wall', put.call(m, box[:min]) == [-50, 50, 0] && put.call(m, box[:max]) == [950, 150, 2250], m)
m = C.matrix(box, [900, 2200], spec.merge('width_mm' => 1800), 'door')
check('stretched along the wall only', put.call(m, [0, 0, 0]) == [0, 50, 0] && put.call(m, [900, 100, 2200]) == [1800, 150, 2200], m)
tall = { min: [0.0, 0.0, 0.0], max: [100.0, 1000.0, 2250.0] }
m = C.matrix(tall, [900, 2200], spec, 'door')
check('a file drawn along y is turned, not mirrored', put.call(m, [0, 0, 0]) == [-50, 150, 0] && put.call(m, [100, 1000, 0]) == [950, 50, 0], m)
window = { min: [0.0, 0.0, 0.0], max: [1300.0, 100.0, 1500.0] }
check('the trim of a window goes below its opening too', put.call(C.matrix(window, [1200, 1400], { 'width_mm' => 1200, 'height_mm' => 1400, 'wall_mm' => 200 }, 'window'), [0, 0, 0]) == [-50, 50, -50])
check('door or window by folder and name', ['Cửa sổ/A.skp', 'W1.skp', 'Vách kính.skp', "Cu\u031B\u0309a so\u0302\u0309/A.skp", 'D1.skp', 'Cửa đi/Gỗ.skp'].map { |f| C.guess(f, box)['kind'] } == %w[window window window window door door])
check('a name that says both is settled by the height', { 'door_window_1.skp' => 2200, 'window_door.skp' => 1200, 'frame_grid.skp' => 900, 'CUANHUA.skp' => 2250, 'window_hung.skp' => 2200 }.map { |f, h| C.guess(f, { min: [0, 0, 0], max: [900, 100, h] })['kind'] } == %w[door window window door window])

# The frame in a file, told from open leaves, symbols and trims. A solid is six faces of corners.
solid = lambda do |x0, x1, y0, y1, z0, z1|
  c = ->(*p) { p.map { |i| [[x0, x1][i & 1], [y0, y1][i >> 1 & 1], [z0, z1][i >> 2 & 1]].map(&:to_f) } }
  [c.(0, 1, 3, 2), c.(4, 5, 7, 6), c.(0, 1, 5, 4), c.(2, 3, 7, 6), c.(0, 2, 6, 4), c.(1, 3, 7, 5)]
end
leaf_open = solid.(45, 85, -855, 5, 8, 2150)
jambs = ->(w, h, y0, y1) { solid.(0, 45, y0, y1, 0, h) + solid.(w - 45, w, y0, y1, 0, h) + solid.(0, w, y0, y1, h - 45, h) }
swing = [[[45, 5, 0], [905, 5, 0], [600, -700, 0], [45, -855, 0]].map { |p| p.map(&:to_f) }]
is = ->(box, min, max) { box && box[:min].map(&:round) == min && box[:max].map(&:round) == max }
box = C.frame(jambs.(900, 2200, 0, 100) + leaf_open + swing)
check('an open leaf and its symbol are not the frame', is.(box, [0, 0, 0], [900, 100, 2200]), box)
m = C.matrix(box, [900, 2200], spec, 'door')
check('and the frame stands in the middle of the wall', put.(m, [0, 0, 0]) == [0, 50, 0] && put.(m, [900, 100, 2200]) == [900, 150, 2200], m)
turn = ->(faces) { faces.map { |f| f.map { |x, y, z| [-y, x, z] } } }
check('drawn along y, with two open leaves', is.(C.frame(turn.(jambs.(900, 2200, 0, 100) + leaf_open + solid.(815, 855, -700, 900, 8, 2150))), [-100, 0, 0], [0, 900, 2200]))
trims = ->(y0, y1) { solid.(-60, 5, y0, y1, 0, 2260) + solid.(895, 960, y0, y1, 0, 2260) + solid.(-60, 960, y0, y1, 2195, 2260) }
check('trims on both sides reach over the opening', is.(C.frame(jambs.(900, 2200, 0, 200) + trims.(-15, 0) + trims.(200, 215) + leaf_open), [0, -15, 0], [900, 215, 2200]))
check('trims on one side only', is.(C.frame(jambs.(900, 2200, 0, 200) + trims.(-15, 0) + leaf_open), [0, -15, 0], [900, 200, 2200]))
ring = ->(o, y0, y1) { solid.(-o, 1200 + o, y0, y1, -o, 45) + solid.(-o, 1200 + o, y0, y1, 1355, 1400 + o) + solid.(-o, 45, y0, y1, -o, 1400 + o) + solid.(1155, 1200 + o, y0, y1, -o, 1400 + o) }
check('a window with trims all round', is.(C.frame(ring.(0, 0, 100) + ring.(50, -10, 0) + ring.(50, 100, 110)), [0, -10, 0], [1200, 110, 1400]))
arc = (0..12).map { |i| [600 - 600 * Math.cos(Math::PI * i / 12), 2200 + 600 * Math.sin(Math::PI * i / 12)] }
arch = [0, 100].map { |y| (arc + [[1200, 0], [0, 0]]).map { |x, z| [x, y, z].map(&:to_f) } } + arc.each_cons(2).map { |a, b| [[a[0], 0.0, a[1]], [b[0], 0.0, b[1]], [b[0], 100.0, b[1]], [a[0], 100.0, a[1]]] }
check('an arched frame keeps its full width', is.(C.frame(arch), [0, 0, 0], [1200, 100, 2800]), C.frame(arch))
check('a corner unit has no single frame', C.frame(jambs.(1200, 2200, 0, 100) + turn.(jambs.(700, 2200, 0, 100))).nil?)
check('nor has a drawing on the floor', C.frame(swing).nil?)
under = C.frame(ring.(0, 0, 100) + ring.(50, -10, 0) + ring.(50, 100, 110))
check('as a door it stands on the floor with its lowest trim', C.guess('Cửa đi.skp', under)['height_mm'] == 1450 && put.(C.matrix(under, [1200, 1450], { 'width_mm' => 1200, 'height_mm' => 1450, 'wall_mm' => 200 }, 'door'), [0, 0, -50])[2] == 0)
odd = ->(x, y, z, whole = true) { C.guess('D1.skp', { min: [0, 0, 0], max: [x, y, z], whole: whole })['odd'] }
check('a file that looks wrong says why', odd.(1300, 2552, 500) =~ /nằm/ && odd.(15_500, 400, 19_475, false) =~ /tỷ lệ/ && odd.(12_000, 300, 3150) =~ /hàng rào/ && odd.(910, 900, 2000) =~ /chìa/)
check('an ordinary one does not', [odd.(900, 100, 2200, false), odd.(4200, 100, 2200, false), odd.(900, 200, 2200)].all?(&:nil?))
refused('a drawing without any height', /2D/) { C.guess('window.skp', { min: [0, 0, 0], max: [1250, 900, 0], whole: true }) }
refused('a file needs its own size', /own_mm/) { C.options('options' => { 'file' => 'a.skp' }) }
check('the name of a file says more than its folder', C.guess_kind('4 DOOR/window_hung.skp', 2200) == 'window' && C.guess_kind('Cửa sổ/A.skp', 2200) == 'window')
half = solid.(0, 45, 0, 100, 0, 2200) + solid.(0, 900, 0, 100, 2155, 2200) + solid.(45, 900, 30, 70, 8, 2150) + solid.(0, 900, -15, 0, 2140, 2260) + solid.(0, 900, 100, 115, 2140, 2260)
check('a trim at the top only takes nothing from the sides', is.(C.frame(half), [0, -15, 0], [900, 115, 2200]), C.frame(half))
check('a door drawn flat on the floor is told apart', C.lying?([0, 0, 0], [2552, 1500, 500]) && !C.lying?([0, 0, 0], [900, 900, 2200]) && !C.lying?([0, 0, 0], [1800, 600, 500]) && !C.lying?([0, 0, 0], [1500, 1500, 0]))
puts 'company doors: OK'
