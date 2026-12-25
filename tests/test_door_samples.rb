# The finished doors of an office: where they are kept, how a door of a file becomes one, and what an AI
# app may decide about the ones that wait. ruby tests/test_door_samples.rb
require 'tmpdir'
module AISketchBridge; end
require_relative '../ai_sketch_bridge/company_doors'
require_relative '../ai_sketch_bridge/door_reader'
require_relative '../ai_sketch_bridge/door_samples'
C = AISketchBridge::CompanyDoors
S = AISketchBridge::DoorSamples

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

ROW = { 'name' => 'Lá sách 1', 'width_mm' => 900, 'height_mm' => 2200, 'kind' => 'door', 'leaves' => 1, 'opening_shape' => 'rectangular', 'type' => 'wood_flat', 'options' => { 'leaves' => 1 } }.freeze
TYPES = [{ 'id' => 'wood_flat' }, { 'id' => 'wood_panel' }].freeze

Dir.mktmpdir do |tmp|
  C.home = File.join(tmp, 'home')
  office = File.join(tmp, 'Tải về')
  FileUtils.mkdir_p(office)
  File.write(File.join(office, '3D.skp'), 'raw')
  C.folder = office
  check('no samples yet, in a folder of this computer', S.list == [] && S.waiting == [] && S.folder == File.join(C.home, 'door_samples'))

  from = ->(i) { { 'file' => File.join(office, '3D.skp'), 'piece' => [i, 0, i + 1, 1, 0, 1] } }
  one = S.standard(ROW, 'Cửa phòng', 'plugin')
  S.add(one.merge('from' => from.(1)))
  check('a door rebuilt with a type keeps its settings and the size it was drawn in', S.find('Cửa phòng').values_at('type', 'options', 'sample') == ['wood_flat', { 'leaves' => 1 }, { 'type' => 'wood_flat', 'width_mm' => 900, 'height_mm' => 2200, 'sill_mm' => 0 }], S.list)
  check('a window stands above the floor', S.standard(ROW.merge('kind' => 'window', 'height_mm' => 1400), 'x', 'ai')['sample']['sill_mm'] == 900)
  check('a row of any length gives no size', !S.standard(ROW.merge('style_only' => true), 'x', 'ai').key?('sample'))
  refused('without a type there is nothing to rebuild', /Chưa có loại nào/) { S.standard(ROW.merge('type' => nil), 'x', 'plugin') }

  save = lambda do |file, ends = %w[.skp .png]|
    FileUtils.mkdir_p(File.dirname(File.join(S.folder, file)))
    ends.each { |e| File.write(File.join(S.folder, file.sub('.skp', e)), e) }
    file
  end
  name = S.file_name('Hoa văn: a/b?')
  check('a file name Windows takes', name == 'Hoa văn- a-b-.skp', name)
  S.add(S.kept(ROW, 'Hoa văn', save.(name), 'plugin').merge('from' => from.(2)))
  kept = S.find('Hoa văn')
  check('a door kept as drawn points at its own file', kept['type'] == 'company_file' && kept['options'] == { 'file' => "~/#{name}", 'own_mm' => [900, 2200], 'kind' => 'door' } && C.path(kept['options']['file']) == File.join(S.folder, name))
  check('and shows the picture drawn from it', S.picture(kept) == File.join(S.folder, name.sub('.skp', '.png')) && S.picture(S.find('Cửa phòng')).nil?)
  check('a second file does not write over it', S.file_name('Hoa văn: a/b?') == 'Hoa văn- a-b- (2).skp')
  ['~/../x.skp', '~//x.skp', '~/C:/x.skp', '~/x.txt'].each { |f| refused("not #{f}", /saved samples/) { C.path(f) } }
  check('names stay apart, also from capitals', S.free_name('cửa phòng') == 'cửa phòng (2)' && S.free_name('Cửa phòng', from.(1)) == 'Cửa phòng')
  refused('a sample needs a name', /cần có tên/) { S.tidy(" \n ") }

  S.add(S.standard(ROW, 'Hoa văn mới', 'plugin').merge('from' => from.(2)))
  check('the same door converted again takes the place of the first, with its file', S.list.map { |p| p['name'] } == ['Cửa phòng', 'Hoa văn mới'] && !File.exist?(File.join(S.folder, name)), S.list)
  S.drop('Hoa văn mới')
  check('a sample can go', S.list.size == 1)
  check('the files of the office were only read', Dir.children(office) == ['3D.skp'])

  # --- the doors that wait for an AI app
  wait = ->(i, more = {}) { S.wait_for(ROW.merge('name' => "3D #{i}", 'from' => from.(i), 'file' => "~/#{save.("#{S::WAITING}/#{i}.skp", %w[.skp .png -3d.png])}", 'picture' => "p#{i}.png").merge(more)) }
  check('doors get an id each', [3, 4, 5].map { |i| wait.(i) } == %w[s1 s2 s3])
  check('the same door waits once', wait.(5) == 's4' && S.waiting.map { |r| r['id'] } == %w[s1 s2 s4])
  seen = S.overview
  check('the AI app gets numbers and pictures, no path of the office', seen['waiting'][0].values_at('id', 'width_mm', 'suggested_type', 'picture') == ['s1', 900, 'wood_flat', 'p3.png'] && !seen.to_s.include?(office), seen)
  got = S.cover([{ 'id' => 's1', 'how' => 'standard', 'name' => 'Pano 2 cánh', 'type' => 'wood_panel', 'options' => { 'leaves' => 2 } },
                 { 'id' => 's2', 'how' => 'keep', 'name' => 'Chấn song', 'width_mm' => 1250 },
                 { 'id' => 's4', 'how' => 'standard', 'type' => 'no_such' }, { 'id' => 's9', 'how' => 'keep' }, 'x'], TYPES)
  check('one mistake does not lose the others', got['results'].map { |r| r.key?('error') } == [false, false, true, true, true] && got['still_waiting'] == ['s4'], got)
  check('what it decided is what is saved', S.find('Pano 2 cánh').values_at('type', 'options', 'by') == ['wood_panel', { 'leaves' => 2 }, 'ai'] && S.find('Chấn song')['options']['own_mm'] == [1250, 2200])
  check('the kept file moved out of the queue, the other one is gone', File.file?(File.join(S.folder, 'Chấn song.skp')) && File.file?(File.join(S.folder, 'Chấn song.png')) && Dir.children(File.join(S.folder, S::WAITING)).sort == ['5-3d.png', '5.png', '5.skp', 'cho-ai.json'], Dir.children(File.join(S.folder, S::WAITING)))
  wait.(6, 'options' => { 'leaves' => 1, 'materials' => { 'leaf' => 'nâu' } })
  S.cover([{ 'id' => S.waiting.last['id'], 'how' => 'standard', 'name' => 'Màu', 'type' => 'wood_panel', 'options' => { 'leaves' => 2 } }], TYPES)
  check('the colour that was read stays', S.find('Màu')['options'] == { 'leaves' => 2, 'materials' => { 'leaf' => 'nâu' } }, S.find('Màu'))
  refused('covers is a list', /1 to 60/) { S.cover([], TYPES) }
  check('a size must make sense', S.cover([{ 'id' => 's4', 'how' => 'keep', 'width_mm' => 5 }], TYPES)['results'][0]['error'] =~ /100/)

  shared = File.join(tmp, 'mạng')
  FileUtils.mkdir_p(shared)
  S.folder = shared
  check('a folder of the network can hold them', S.folder == shared && S.list == [])
  refused('it has to be there', /Không thấy thư mục/) { S.folder = File.join(tmp, 'nowhere') }
end
puts 'door samples: OK'
