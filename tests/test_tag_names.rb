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
require_relative '../ai_sketch_bridge/tag_names'
require_relative '../ai_sketch_bridge/tags'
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

full = B::IFC_BIM_FOLDERS.flat_map { |f| f['tags'] }
loose = B::IFC_TAG_SETS.flat_map { |f| f['tags'] } + B::IFC_MORE_CLASSES.values.flat_map { |_, words| words.each_slice(2).map { |n, _| { 'name' => n } } }
check('every tag has one folder, a colour, and a class of IFC4 where it has one') do
  full.map { |t| t['name'] }.sort == loose.map { |t| t['name'] }.sort && full.map { |t| t['name'] }.uniq.size == full.size &&
    full.all? { |t| t['rgb'].is_a?(Array) && (t['ifc'].nil? || t['ifc'].match?(/\AIfc[A-Z]/)) }
end
folder = ->(name) { B::IFC_BIM_FOLDERS.find { |f| f['tags'].any? { |t| t['name'] == name } }['name'] }
check('the folders are those of the sample') do
  B::IFC_BIM_FOLDERS.map { |f| f['name'] } == ['! INFORMATION', '# BASIC', '(1) SITE', '(2) BUILDINGS', '(3) BUILDING STORIES', '(A) ARCHITECTURAL', '(C) CIVIL', '(E) ELECTRICAL', '(F) FIRE PROTECTION',
                                               '(L) LANDSCAPE', '(M) MECHANICAL', '(P) PLUMBING', '(Q) EQUIPMENT', '(S) STRUCTURAL', '@ MATERIALS', '@ REFERENCES', '@ STATUS'] &&
    { 'ANNO-GRID' => '! INFORMATION', 'edge_dash' => '# BASIC', 'A-OPENING' => '# BASIC', 'A-DOOR' => '(A) ARCHITECTURAL', 'I-SANITARY' => '(Q) EQUIPMENT', 'I-CABINET' => '(A) ARCHITECTURAL', 'L-SHRUB' => '(L) LANDSCAPE',
      'CTX-ROAD' => '(C) CIVIL', 'm_brick#1' => '@ MATERIALS', 'PHASE-NEW' => '@ STATUS', 'REF-CAD' => '@ REFERENCES' }.all? { |n, f| folder.(n) == f }
end
compact = B::TAG_PRESETS['ifc_compact'].flat_map { |f| f['tags'] }.map { |t| t['name'] }
check('the short set has walls, slabs and materials, no roads or ducts') { %w[A-WALL S-SLAB m_brick#1 LVL-01].all? { |n| compact.include?(n) } && compact.none? { |n| n.match?(/\A(CTX|M|face)/) } }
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
check('an empty file gets hyphen names') { tags['A-DOOR'] && tags['A. DOOR'].nil? && tags.size == full.size + 1 }

# The tools ask for A-DOOR and get the tag of the file, whichever way it is written.
model = ->(tags) { Model.new(tags) }
tags = file.call('A. WALL', 'A. DOOR', '3. LEVEL 1', '!grid')
check('a tag is found in either writing') { B.tag_layer(model.(tags), 'A-DOOR').name == 'A. DOOR' && B.tag_layer(model.(tags), 'ANNO-GRID').name == '!grid' && B.tag_layer(model.(tags), 'S-BEAM').nil? }
added = %w[S-BEAM LVL-MONG A-SEAM m_brick#1].map { |n| B.tag_layer!(model.(tags), n) }
check('a new tag is written as the rest of the file') { added.map(&:name) == ['S. BEAM', '3. MONG', 'A-SEAM', 'm_brick#1'] && added.map { |t| B.tag_key(t) } == %w[S-BEAM LVL-MONG A-SEAM m_brick#1] }
check('asking again gives the same tag') { B.tag_layer!(model.(tags), 'S-BEAM').equal?(added[0]) && tags.size == 9 }
tags = file.call('A-WALL', 'A-DOOR', '3. PHASE TWO', 'A. ROOF')
check('numbers of a company are no storeys') { B.tag_key(tags['3. PHASE TWO']) == '3. PHASE TWO' && B.tag_key(nil).nil? }
check('a file with hyphens gets hyphens, its one dot name is used') { B.tag_layer!(model.(tags), 'S-BEAM').name == 'S-BEAM' && B.tag_layer!(model.(tags), 'A-ROOF').name == 'A. ROOF' }
tags = file.call('A-WALL', 'A. WALL', 'A. DOOR', 'A. ROOF', 'S. BEAM')
check('of two, the one written as the rest of the file') { B.tag_layer(model.(tags), 'A-WALL').name == 'A. WALL' }
tags = file.call('A-WALL', 'A-DOOR', 'S-BEAM', '#2d_graphic', '#3d_object', '1. SITE ELEMENT')
B.setup_tags('preset' => 'ifc_bim')
check('the preset makes no second tag beside one written the other way') { tags.size == full.size + 1 && %w[ANNO-2D GEOM-3D SITE].none? { |n| tags[n] } }
check('an unknown way of writing is refused') do
  B.setup_tags('naming' => 'AIA')
  false
rescue ArgumentError
  true
end
puts 'tag names: OK'
