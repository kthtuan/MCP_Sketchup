# The IFC4 tag sets and the two ways to write tag names, without SketchUp: ruby tests/test_tag_names.rb
module Sketchup
  class Color
    def initialize(*) = nil
  end
  def self.active_model = @model
  def self.active_model=(model)
    @model = model
  end
end
require_relative '../ai_sketch_bridge/tags'
require_relative '../ai_sketch_bridge/tag_names'
B = AISketchBridge
N = B::TagNames
def check(label)
  raise "FAILED: #{label}" unless yield

  puts "ok - #{label}"
end

class Tag
  attr_accessor :name, :color
  def initialize(name)
    @name = name
    @notes = {}
  end
  def set_attribute(_, key, value) = @notes[key] = value
  def get_attribute(_, key) = @notes[key]
end
class Tags < Array
  def [](at) = at.is_a?(Integer) ? super : find { |t| t.name == at }
  def add(name) = Tag.new(name).tap { |t| self << t }
end
Model = Struct.new(:layers) do
  def start_operation(*) = nil
  def commit_operation = nil
  def abort_operation = nil
end
file = lambda do |*names|
  tags = Tags.new
  ['Layer0', *names].each { |n| tags.add(n) }
  Sketchup.active_model = Model.new(tags)
  tags
end
names = ->(tags) { tags.map(&:name) }

full = B::IFC_FULL_FOLDERS.flat_map { |f| f['tags'] }
house = B::IFC_BIM_FOLDERS.flat_map { |f| f['tags'] }
check('the full set holds the house set, each name once') { (house - full).empty? && full.map { |t| t['name'] }.uniq.size == full.size }
check('every added tag has a colour and a class of its own') do
  added = full - house
  added.size == 70 && added.all? { |t| t['rgb'].is_a?(Array) && t['ifc'].match?(/\AIfc[A-Z]/) } && added.map { |t| t['ifc'] }.uniq.size == added.size
end
check('every name goes to dots and back, and no two share a dot name') do
  plain = full.map { |t| t['name'] }
  plain.all? { |n| N.hyphen(N.dotted(n)) == n } && plain.map { |n| N.dotted(n) }.uniq.size == plain.size
end
check('dot names as templates write them') do
  { 'A-DOOR' => 'A. DOOR', 'S-GROUND-BEAM' => 'S. GROUND BEAM', 'LVL-02' => '3. LEVEL 2', 'LVL-B1' => '3. BASEMENT 1', 'LVL-MONG' => '3. MONG', 'ANNO-GRID' => '!grid', 'I-SANITARY' => 'Q. SANITARY', 'M-AIR-TERMINAL' => 'M. AIR TERMINAL' }.all? { |a, b| N.dotted(a) == b && N.hyphen(b) == a }
end
check('materials, edges, section tags and the tags of the tools stay') { %w[m_brick#1 edge_center face_glass SF-A A-SEAM A-SECTION-FILL I-BODY-3D].all? { |n| N.dotted(n) == n && N.hyphen(n) == n } }

tags = file.call('A-WALL', 'LVL-1', 'LVL-01', 'm_brick#1', 'My tag')
parts = tags.to_a.dup
out = B.setup_tags('naming' => 'dot')
check('naming alone renames the tags, the same tags') { names.(tags) == ['Layer0', 'A. WALL', '3. 1', '3. LEVEL 1', 'm_brick#1', 'My tag'] && parts.zip(tags).all? { |a, b| a.equal?(b) } && out['naming']['renamed'] == 3 && out['naming_note'] }
B.setup_tags('naming' => 'hyphen')
check('and back to what they were') { names.(tags) == ['Layer0', 'A-WALL', 'LVL-1', 'LVL-01', 'm_brick#1', 'My tag'] }

tags = file.call('A-WALL', 'S-BEAM', 'S-SLAB', '#2d_graphic', 'A-SEAM', 'I-SYMBOL-2D', 'I-BODY-3D', 'SF-A')
before = names.(tags)
B.setup_tags('naming' => 'dot')
check('a dotted file is known by it, whatever tags the tools keep') { N.standard(names.(tags).drop(1)) == 'ifc_dot' }
B.setup_tags('naming' => 'hyphen')
check('a dot name that was there from the start is left alone on the way back') { names.(tags) == before && N.standard(before.drop(1)) == 'ifc_bim' }
tags = file.call('A. WALL', 'S. BEAM', 'S. SLAB', '#2d_graphic')
B.setup_tags('naming' => 'dot')
B.setup_tags('naming' => 'hyphen')
check('a file made with dot names goes to the hyphen whole') { names.(tags) == %w[Layer0 A-WALL S-BEAM S-SLAB ANNO-2D] }
check('the other kinds of file') { [N.standard([]), N.standard(%w[A-WALLS]), N.standard(['Tường'])] == %w[none discipline_codes custom] }

tags = file.call('A-WALL', 'A. WALL')
out = B.setup_tags('naming' => 'dot')
check('two tags are never joined') { names.(tags) == ['Layer0', 'A-WALL', 'A. WALL'] && out['naming']['kept_name_taken'] == ['A-WALL (A. WALL)'] }

tags = file.call('A. WALL', 'A. DOOR', '3. LEVEL 1')
B.setup_tags('preset' => 'ifc_full')
check('a preset follows a file with dot names') { tags.size == full.size + 1 && names.(tags).none? { |n| n.match?(/\A(A|LVL|M)-/) } && tags['M. BOILER'].get_attribute(nil, 'ifc_class') == 'IfcBoiler' }
tags = file.call
B.setup_tags('preset' => 'ifc_bim')
check('an empty file gets hyphen names') { tags['A-DOOR'] && tags['A. DOOR'].nil? && tags.size == house.size + 1 }
check('an unknown way of writing is refused') do
  B.setup_tags('naming' => 'AIA')
  false
rescue ArgumentError
  true
end
puts 'tag names: OK'
