# Doors and windows in check_model: every bar and pane is measured against the frame of its own opening.
# Run: ruby tests/test_opening_units.rb
class Numeric
  def to_mm = to_f
end

Point = Struct.new(:x, :y, :z) do
  def transform(_) = self
end
Box = Struct.new(:lo, :hi) do
  def corner(i) = Point.new(*(0..2).map { |a| i[a].zero? ? lo[a] : hi[a] })
end
Layer = Struct.new(:name)
Definition = Struct.new(:name, :bounds)
Entity = Struct.new(:name, :layer, :definition, :material)
Model = Struct.new(:layers)

require_relative '../ai_sketch_bridge/tag_names'
require_relative '../ai_sketch_bridge/assembly_checks'
B = AISketchBridge
MODEL = Model.new([Layer.new('Untagged')])
WINDOW = Layer.new('A-WINDOW')

$failed = 0
def check(label, ok, detail = nil)
  puts "#{ok ? 'ok  ' : 'FAIL'} #{label}#{" => #{detail}" if !ok && detail}"
  $failed += 1 unless ok
end

def group(name, layer = MODEL.layers[0]) = Entity.new(name, layer, Definition.new(name, nil), nil).tap { |e| def e.==(other) = equal?(other) }

def part(name, lo, hi, *around, layer: WINDOW)
  e = Entity.new(name, layer, Definition.new(name, Box.new(lo, hi)), nil)
  { entity: e, chain: around + [e], tr: nil }
end

def rows(*parts) = B.check_opening_units(MODEL, parts.flatten).transform_values { |l| l.map { |p| p[:entity].name } }.reject { |_, l| l.empty? }

# A window in the front wall (depth along y) and one in a side wall (depth along x), as separate units.
def front(unit, x, y: 60, bar_y: nil, z: 0)
  by = bar_y || y + 22
  [part("#{unit.name}_Frame", [x, y, z], [x + 1800, y + 80, z + 2000], unit),
   part("#{unit.name}_Mullion", [x + 880, by, z + 40], [x + 920, by + 36, z + 1960], unit),
   part("#{unit.name}_Glass", [x + 40, by + 12, z + 40], [x + 1760, by + 24, z + 1960], unit)]
end

side = group('SIDE', WINDOW)
turned = [part('SIDE_Frame', [12_000, 0, 0], [12_080, 1200, 1500], side), part('SIDE_Mullion', [12_022, 580, 40], [12_058, 620, 1460], side)]
check('a turned window does not claim the parts of another one', rows(turned, front(group('A', WINDOW), 0)).empty?, rows(turned, front(group('A', WINDOW), 0)).inspect)
check('the order of the parts makes no difference', rows(front(group('A', WINDOW), 0), turned).empty?)

moved = rows(turned, front(group('A', WINDOW), 0, bar_y: 0))
check('a bar moved out of its own frame is still reported', moved == { 'bar_outside_frame_depth' => ['A_Mullion'], 'glass_outside_frame_depth' => ['A_Glass'] }, moved.inspect)

far = rows(turned, front(group('A', WINDOW), 0, bar_y: 3000))
check('also when it was moved far away', far['bar_outside_frame_depth'] == ['A_Mullion'], far.inspect)

near = rows(front(group('A', WINDOW), 0), front(group('B', WINDOW), 0, y: 260))
check('two windows behind each other keep their own parts', near.empty?, near.inspect)

house = group('House')
loose = [part('W1_Frame', [0, 5000, 900], [1800, 5080, 2900], house), part('W2_Frame', [0, 0, 900], [1800, 80, 2900], house), part('W2_Mullion', [880, 22, 940], [920, 58, 2860], house)]
check('parts without a unit of their own go to the nearest frame', rows(loose).empty?, rows(loose).inspect)

alone = rows(turned, part('X_Mullion', [880, 22, 40], [920, 58, 1460], house))
check('a bar with no frame near it is reported as such', alone == { 'opening_part_without_frame' => ['X_Mullion'] }, alone.inspect)

past = rows(front(group('A', WINDOW), 0), part('A2_Mullion', [880, 82, 100], [920, 118, 2400]))
check('a bar running past its frame is reported', past == { 'bar_past_frame' => ['A2_Mullion'] }, past.inspect)

# A casing kept inside a door group is reported; inside a unit of the door library it belongs there.
Bare = Struct.new(:entities)
nested = group('A-DOOR', Layer.new('A-DOOR'))
unit = group('D1')
unit.definition.define_singleton_method(:get_attribute) { |dict, key| dict == 'AISketchBridge' && key == 'door_spec' ? '{}' : nil }
casings = ->(*around) { B.check_structure(Bare.new([]), [part('U1_Casing', [0, 0, 0], [70, 20, 2200], *around, layer: Layer.new('A-FINISH-WALL'))])['molding_inside_wall_or_opening'].size }
check('a casing inside a door group is reported', casings.call(nested) == 1)
check('but not the casing of a library door', casings.call(unit, nested).zero?)

abort "#{$failed} checks failed" if $failed.positive?
puts 'All checks passed.'
