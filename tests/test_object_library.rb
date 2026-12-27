# Objects from the user's library: names, back sides, and where they stand, without SketchUp: ruby tests/test_object_library.rb
require 'tmpdir'
module AISketchBridge; ROOT = Dir.mktmpdir unless const_defined?(:ROOT); end
require_relative '../ai_sketch_bridge/company_doors'
require_relative '../ai_sketch_bridge/object_library'
O = AISketchBridge::ObjectLibrary
$checks = 0
def check(label, got = nil)
  raise "FAILED: #{label} #{got}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, match)
  yield
  raise "FAILED: #{label} was accepted"
rescue ArgumentError => e
  check(label, e.message) { e.message.match?(match) }
end

Dir.mktmpdir do |dir|
  O.home = File.join(dir, 'home')
  lib = File.join(dir, 'Đồ')
  ['Sanitary/Toilet_01.skp', 'Bedroom/King Bed.skp', 'Bedroom/Tủ quần áo.skp', 'Living/Sofa L.skp', 'Living/readme.txt', 'Other/thing.skp'].each do |f|
    FileUtils.mkdir_p(File.dirname(File.join(lib, f)))
    File.write(File.join(lib, f), 'x')
  end
  O.folder = lib
  check('files of the library, folder by folder') { O.files.size == 5 && O.files.include?('Bedroom/King Bed.skp') }
  check('kinds by name, with and without accents') { O.files.map { |f| O.kind(f) }.compact.sort == %w[bed sofa toilet wardrobe] }
  check('search by words') { O.files.select { |f| O.words?(f, 'tu ao') } == ['Bedroom/Tủ quần áo.skp'] }
  check('a word for a kind finds it in the other language, not by the folder') { O.files.select { |f| O.words?(f, 'giường') } == ['Bedroom/King Bed.skp'] && O.files.select { |f| O.words?(f, 'bed') } == ['Bedroom/King Bed.skp'] }
  O.keep('Living/Sofa L.skp', { 'back' => 'left' })
  check('what was measured is kept, until the file changes') do
    kept = O.known('Living/Sofa L.skp')['back'] == 'left'
    File.write(File.join(lib, 'Living/Sofa L.skp'), 'longer')
    kept && O.known('Living/Sofa L.skp').nil?
  end
  refused('a file outside of the library', /inside the object library/) { O.full('../x.skp') }
end

check('the origin in the middle of the back tells the back') { O.back([0, -200, 0], [700, 200, 700], Hash.new(0)) == 'left' }
check('a wardrobe: sides alike, the back flatter than the front') { O.back([0, 0, 0], [1800, 600, 2200], { 'left' => 1.0, 'right' => 1.0, 'front' => 0.1, 'back' => 0.95 }) == 'back' }
check('an origin in a corner is not the back') { O.back([0, 0, 0], [1200, 500, 1500], { 'left' => 0.6, 'right' => 0.6, 'front' => 0.1, 'back' => 0.9 }) == 'back' }
check('nothing tells') { O.back([0, 0, 0], [800, 800, 700], { 'left' => 0.5, 'right' => 0.5, 'front' => 0.5, 'back' => 0.5 }).nil? }

# A room 3000 x 4000 with tiles, a door in the front wall and a window in the back one.
wall = ->(id, *box, openings: []) { { id: id, type: 'wall', box: box.map(&:to_f), openings: openings } }
SOLIDS = [wall.('W1', 0, 0, 0, 3200, 100, 3000, openings: [[500, 1300, 0, 2200]]), wall.('W2', 0, 4100, 0, 3200, 4200, 3000, openings: [[1200, 2000, 900, 2100]]), wall.('W3', 0, 100, 0, 100, 4100, 3000), wall.('W4', 3100, 100, 0, 3200, 4100, 3000),
          { id: 'S', type: 'slab', box: [0.0, 0.0, -120.0, 3200.0, 4200.0, 0.0], openings: [] }].freeze
SHEETS = [[100.0, 100.0, 10.0, 110.0, 4100.0, 2400.0]].freeze
FLOOR = [[100.0, 100.0, 0.0, 3100.0, 4100.0, 10.0]].freeze
TOILET = { 'min' => [0.0, -180.0, 0.0], 'max' => [680.0, 180.0, 700.0], 'back' => 'left' }.freeze
put = ->(more, row = TOILET) { O.place({ 'id' => 'T', 'at_mm' => [1500, 2500] }.merge(more), row, SOLIDS, SHEETS, FLOOR, 0.0) }
left = put.({ 'back_to' => 'left' })
check('against the tiles of the left wall, on the finished floor', left) { left[:turn].zero? && left[:box] == [110, 2320, 10, 790, 2680, 710] && left[:notes].empty? }
right = put.({ 'back_to' => 'right' })
check('against the right wall it is turned round', right) { right[:turn] == 180 && right[:box] == [2420, 2320, 10, 3100, 2680, 710] }
top = put.({ 'back_to' => 'back', 'at_mm' => [2700, 3000] })
check('against the back wall', top) { top[:turn] == 270 && top[:box] == [2520, 3420, 10, 2880, 4100, 710] }
tall = put.({ 'back_to' => 'back' }, TOILET.merge('max' => [680.0, 180.0, 2000.0]))
check('something tall before a window is told') { tall[:notes].any? { |n| n.include?('before the window in W2') } }
door = put.({ 'back_to' => 'left', 'at_mm' => [500, 500] })
check('something in the way of the door is told', door) { door[:notes].any? { |n| n.include?('door in W1') } }
high = put.({ 'back_to' => 'left', 'base_mm' => 1200, 'gap_mm' => 20 })
check('higher up and off the wall') { high[:box].values_at(0, 2) == [130, 1210] }
hung = put.({ 'back_to' => 'left' }, TOILET.merge('min' => [0.0, -180.0, 450.0]))
check('a basin drawn to hang keeps its height') { hung[:box].values_at(2, 5) == [460, 710] }
low = put.({ 'back_to' => 'left' }, TOILET.merge('min' => [0.0, -180.0, -145.0]))
check('what reaches below its origin stands on the floor') { low[:box][2] == 10 }
free = put.({ 'turn_deg' => 90 })
check('without a wall it stands around the point') { free[:box] == [1320, 2160, 10, 1680, 2840, 710] }
refused('a piece that does not fit', /runs into W/) { put.({ 'back_to' => 'left', 'at_mm' => [1500, 300] }, TOILET.merge('min' => [0.0, -600.0, 0.0], 'max' => [680.0, 600.0, 700.0])) }
refused('a back that is not known', /Look at its picture/) { put.({ 'back_to' => 'left' }, TOILET.reject { |k, _| k == 'back' }) }
puts "object library: #{$checks} checks passed"
