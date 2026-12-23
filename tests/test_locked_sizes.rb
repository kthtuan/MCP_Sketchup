# Approved (locked) sizes, without SketchUp: ruby tests/test_locked_sizes.rb
# Small stand-ins for the few SketchUp classes the size check uses.
class Float
  def to_mm
    self * 25.4
  end
end

class Integer
  def to_mm
    to_f * 25.4
  end
end

module Geom
  class Point3d
    attr_reader :x, :y, :z

    def initialize(x, y, z)
      @x = x.to_f
      @y = y.to_f
      @z = z.to_f
    end

    # Like SketchUp: a point is moved by a transformation, not the other way round.
    def transform(tr)
      tr.apply(self)
    end

    def distance(o)
      Math.sqrt((x - o.x)**2 + (y - o.y)**2 + (z - o.z)**2)
    end
  end

  # Scale + translation only, enough for the test.
  class Transformation
    attr_reader :s, :t

    def initialize(s = [1, 1, 1], t = [0, 0, 0])
      @s = s
      @t = t
    end

    def *(o)
      Transformation.new(s.zip(o.s).map { |a, b| a * b }, [0, 1, 2].map { |i| t[i] + s[i] * o.t[i] })
    end

    def apply(p)
      Point3d.new(p.x * s[0] + t[0], p.y * s[1] + t[1], p.z * s[2] + t[2])
    end
  end

  class BoundingBox
    attr_reader :min, :max

    def initialize(min, max)
      @min = min
      @max = max
    end

    def empty?
      false
    end
  end
end

module Sketchup
  Definition = Struct.new(:name, :bounds, :entities)
  class Group
    attr_reader :name, :definition, :transformation, :persistent_id

    def initialize(name, id, size_in, children = [], transformation = Geom::Transformation.new)
      @name = name
      @persistent_id = id
      @transformation = transformation
      box = Geom::BoundingBox.new(Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(*size_in))
      @definition = Definition.new("Group##{id}", box, children)
    end
  end

  class ComponentInstance < Group; end
end

class FakeModel
  attr_reader :entities

  def initialize(entities, attrs = {})
    @entities = entities
    @attrs = attrs
  end

  def get_attribute(_dict, key)
    @attrs[key]
  end
end

require_relative '../ai_sketch_bridge/project'

P = AISketchBridge::Project
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def raises(label, match)
  yield
  raise "FAILED (no error): #{label}"
rescue ArgumentError => e
  raise "FAILED (wrong message '#{e.message}'): #{label}" unless e.message =~ match

  $checks += 1
  puts "ok - #{label}"
end

GOOD = { 'target' => 'Stair_Tread_01', 'axis' => 'x', 'value_mm' => 1200, 'tolerance_mm' => 2, 'source' => 'A-201 dimension' }.freeze

# Validation: good and bad shapes.
v = P.validate_locked_sizes([GOOD, GOOD.merge('axis' => 'z', 'value_mm' => 30.5, 'tolerance_mm' => 0)])
check('valid list is kept as sent') { v.size == 2 && v[0]['target'] == 'Stair_Tread_01' && v[1]['value_mm'] == 30.5 }
check('empty list clears') { P.validate_locked_sizes([]) == [] }
check('names are trimmed') { P.validate_locked_sizes([GOOD.merge('target' => '  Wall_A  ')])[0]['target'] == 'Wall_A' }
raises('not a list', /at most 64/) { P.validate_locked_sizes('Wall') }
raises('too many', /at most 64/) { P.validate_locked_sizes(Array.new(65) { |i| GOOD.merge('target' => "P#{i}") }) }
raises('unknown field', /Unknown locked size field: unit/) { P.validate_locked_sizes([GOOD.merge('unit' => 'mm')]) }
raises('bad axis', /axis/) { P.validate_locked_sizes([GOOD.merge('axis' => 'w')]) }
raises('zero size', /value_mm/) { P.validate_locked_sizes([GOOD.merge('value_mm' => 0)]) }
raises('text size', /value_mm/) { P.validate_locked_sizes([GOOD.merge('value_mm' => '1200')]) }
raises('negative tolerance', /tolerance_mm/) { P.validate_locked_sizes([GOOD.merge('tolerance_mm' => -1)]) }
raises('missing source', /source/) { P.validate_locked_sizes([GOOD.reject { |k, _| k == 'source' }]) }
raises('empty target', /target/) { P.validate_locked_sizes([GOOD.merge('target' => '  ')]) }
raises('same part and axis twice', /listed twice/) { P.validate_locked_sizes([GOOD, GOOD.merge('value_mm' => 1100)]) }

# Judging.
check('inside tolerance passes') { P.judge_size(GOOD, 1201.5)['status'] == 'pass' }
check('on the tolerance passes') { P.judge_size(GOOD, 1198.0)['status'] == 'pass' }
fail_row = P.judge_size(GOOD, 1180.0)
check('outside tolerance fails with the difference') { fail_row['status'] == 'fail' && fail_row['difference_mm'] == -20.0 && fail_row['measured_mm'] == 1180.0 }

# Measuring on a (stand-in) model. Sizes in inches, as SketchUp keeps them.
mm = ->(v) { v / 25.4 }
tread = Sketchup::Group.new('Stair_Tread_01', 501, [mm.(1200), mm.(280), mm.(30)])
inner = Sketchup::Group.new('Baluster', 601, [mm.(40), mm.(40), mm.(900)])
scaled = Sketchup::Group.new('Railing', 602, [mm.(1000), mm.(50), mm.(50)], [inner], Geom::Transformation.new([1, 1, 2]))
dup_a = Sketchup::Group.new('Wall', 701, [mm.(3000), mm.(200), mm.(3000)])
dup_b = Sketchup::Group.new('Wall', 702, [mm.(4000), mm.(200), mm.(3000)])
model = FakeModel.new([tread, scaled, dup_a, dup_b])
specs = P.validate_locked_sizes([
  GOOD,                                                                                  # pass
  GOOD.merge('axis' => 'y', 'value_mm' => 300, 'tolerance_mm' => 5),                     # fail (280)
  { 'target' => 'Baluster', 'axis' => 'z', 'value_mm' => 1800, 'tolerance_mm' => 1, 'source' => 'scaled' },  # pass via parent scale
  { 'target' => '702', 'axis' => 'x', 'value_mm' => 4000, 'tolerance_mm' => 1, 'source' => 'id' },           # pass by id
  { 'target' => 'Wall', 'axis' => 'x', 'value_mm' => 3000, 'tolerance_mm' => 1, 'source' => 'dup' },         # unverified
  { 'target' => 'Door_01', 'axis' => 'z', 'value_mm' => 2100, 'tolerance_mm' => 1, 'source' => 'gone' }      # unverified
])
rows = P.size_checks(model, specs)
check('correct size passes') { rows[0]['status'] == 'pass' && rows[0]['measured_mm'] == 1200.0 }
check('wrong size fails') { rows[1]['status'] == 'fail' && rows[1]['measured_mm'] == 280.0 }
check('nested part measured with the scale of its parent') { rows[2]['status'] == 'pass' && rows[2]['measured_mm'] == 1800.0 }
check('part found by persistent id') { rows[3]['status'] == 'pass' }
check('shared name is not guessed') { rows[4]['status'] == 'unverified' && rows[4]['reason'] =~ /2 parts are named/ }
check('missing part is unverified') { rows[5]['status'] == 'unverified' && rows[5]['reason'] =~ /No group/ && rows[5]['measured_mm'].nil? }
check('no locked sizes gives no rows') { P.size_checks(model, []) == [] }

stored = FakeModel.new([tread], { 'locked_sizes' => JSON.generate([GOOD]) })
check('stored list read back from the model') { P.stored_locked_sizes(stored).size == 1 && P.size_checks(stored)[0]['status'] == 'pass' }
check('damaged stored list reads as empty') { P.stored_locked_sizes(FakeModel.new([], { 'locked_sizes' => '{bad' })) == [] }

puts "locked sizes: OK (#{$checks} checks)"
