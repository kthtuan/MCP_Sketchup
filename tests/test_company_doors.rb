# The door folder of an office: what is listed, what is shared, and how a file is laid into the
# frame of a unit. ruby tests/test_company_doors.rb
require 'tmpdir'
module AISketchBridge; end
require_relative '../ai_sketch_bridge/company_doors'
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
refused('a file needs its own size', /own_mm/) { C.options('options' => { 'file' => 'a.skp' }) }
puts 'company doors: OK'
