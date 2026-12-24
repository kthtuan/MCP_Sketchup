# Comparing what stands in the model with the plan create_walls built, without SketchUp: ruby tests/test_plan_check.rb
require_relative '../ai_sketch_bridge/wall_openings'
require_relative '../ai_sketch_bridge/plan_check'
C = AISketchBridge::PlanCheck
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

class FakeModel
  attr_accessor :gone

  def initialize
    @attrs = {}
    @gone = []
  end

  def find_entity_by_persistent_id(id)
    @gone.include?(id) ? nil : id
  end

  def get_attribute(dict, key)
    @attrs[[dict, key]]
  end

  def set_attribute(dict, key, value)
    @attrs[[dict, key]] = value
  end
end

def entry(id, box, openings = [], house: nil, origin: [0, 0])
  { 'id' => id, 'entity' => id.delete('^0-9'), 'house' => house, 'origin' => origin, 'box' => box, 'openings' => openings }
end

DOOR = [1000, 1900, 0, 2200].freeze
WINDOW = [3000, 4600, 900, 2300].freeze
PLAN = [
  entry('W1', [0, 0, 0, 6000, 200, 3300], [DOOR, WINDOW]),
  entry('W2', [0, 200, 0, 200, 8000, 3300]),
  entry('W3', [5800, 200, 0, 6000, 8000, 3300]),
  entry('C4', [3000, 4000, 0, 3300, 4300, 3300])
].freeze

def model(plan = PLAN, except: nil)
  plan.reject { |e| e['id'] == except }.to_h { |e| [[e['house'], e['id']], { box: e['box'].dup, openings: e['openings'].map(&:dup), entity: e['entity'] }] }
end

same = C.report(PLAN, model)
check('a model as planned passes') { same.values_at('parts', 'openings', 'pass', 'fail_count', 'missing') == [4, 2, 4, 0, []] && !same.key?('moved_as_a_whole') }

off = model
off[[nil, 'W1']][:openings][0] = [1200, 2100, 0, 2200]
off[[nil, 'W2']][:box][5] = 3000
off[[nil, 'W3']][:openings] = [[500, 1400, 0, 2100]]
r = C.report(PLAN, off)
by = r['fail'].to_h { |f| [f['id'], f['differences']] }
check('a moved door says how far') { by['W1'] == ['opening 1000-1900: from +200, to +200 mm'] }
check('a lower wall says which side') { by['W2'] == ['top -300 mm'] }
check('an added opening is named') { by['W3'] == ['opening 500-1400 is not in the plan'] }
check('the rest passes') { r['pass'] == 1 }

gone = model(PLAN, except: 'W3')
gone[[nil, 'W1']][:openings].pop
r = C.report(PLAN, gone)
check('a deleted wall and a closed window are found') { r['missing'] == ['W3'] && r['fail'][0]['differences'] == ['opening 3000-4600 is not there'] }

moved = model
moved.each_value { |m| m[:box] = m[:box].each_with_index.map { |v, i| v + [500, -100, 0][i % 3] } }
r = C.report(PLAN, moved)
check('a house moved as a whole still matches, and the move is told') { r['pass'] == 4 && r['moved_as_a_whole'] == [{ 'mm' => [500, -100, 0] }] }
moved[[nil, 'W2']][:box] = PLAN[1]['box']
r = C.report(PLAN, moved)
check('a wall left behind stands out') { r['fail'].map { |f| f['id'] } == ['W2'] }

# Shift boxes as if a group had been moved in the model.
def shift(parts, by)
  parts.transform_values { |m| m.merge(box: m[:box].each_with_index.map { |v, i| v + by[i % 3] }) }
end

def at(plan, house, origin)
  plan.map { |e| e.merge('house' => house, 'origin' => origin, 'box' => e['box'].each_with_index.map { |v, i| v + [*origin, 0][i % 3] }) }
end

a = at(PLAN, 'A', [0, 0])
b = at(PLAN.first(2), 'B', [30_000, 0])
r = C.report(a + b, shift(model(a), [500, 0, 0]).merge(model(b)))
check('moving one house says nothing about the other') { r['pass'] == 6 && r['moved_as_a_whole'] == [{ 'in' => 'A', 'mm' => [500, 0, 0] }] }
r = C.report(a + b, model(a).merge(model(b)), 'B' => { 'mm' => [0, 900, 0], 'rotated_deg' => 30.0 })
check('a house group that was turned is told and still fits') { r['pass'] == 6 && r['moved_as_a_whole'] == [{ 'in' => 'B', 'mm' => [0, 900, 0], 'rotated_deg' => 30.0 }] }
r = C.report(a + b, model(a).merge(model(b, except: 'W2')))
check('a missing wall says of which house') { r['missing'] == ['B / W2'] && r['pass'] == 5 }
r = C.report(a + b, model(a))
check('a house deleted on purpose is told, not counted as missing walls') { r.values_at('pass', 'fail_count', 'missing', 'deleted_as_a_whole') == [4, 0, [], [{ 'in' => 'B', 'parts' => 2 }]] }

up = PLAN.first(3).map { |e| e.merge('id' => "U#{e['id']}", 'house' => 'A', 'box' => e['box'].each_with_index.map { |v, i| i % 3 == 2 ? v + 3300 : v }) }
right = at(up, 'A', [500, 0])
r = C.report(a + right, shift(model(a), [500, 0, 0]).merge(model(right)))
check('a storey added on the moved house at its new origin fits') { r['pass'] == 7 && r['moved_as_a_whole'] == [{ 'mm' => [500, 0, 0] }] }
r = C.report(a + up, shift(model(a), [500, 0, 0]).merge(model(up)))
check('a storey added at the old place does not') { r['fail'].map { |f| f['id'] } == %w[UW1 UW2 UW3] && r['fail'][0]['differences'] == ['left -500 mm', 'right -500 mm'] }
far = at(up, nil, [30_000, 0])
near = at(PLAN, nil, [0, 0])
r = C.report(near + far, model(near).merge(model(far)))
check('two buildings outside any group, each at its own origin, both fit') { r['pass'] == 7 && !r.key?('moved_as_a_whole') }

blind = model
blind[[nil, 'W1']][:openings] = nil
check('openings that cannot be read are said to be unread, not passed silently') { C.report(PLAN, blind)['openings_not_read'] == ['W1'] }

store = FakeModel.new
check('no plan, nothing to compare') { C.stored(store) == [] }
C.remember(store, PLAN.first(2))
C.remember(store, [entry('W2', [0, 0, 0, 1, 1, 1]), PLAN[2]])
check('a wall built again replaces its old entry') { C.stored(store).map { |e| e['id'] } == %w[W1 W2 W3] && C.stored(store)[1]['box'] == [0, 0, 0, 1, 1, 1] }
other = FakeModel.new
C.remember(other, a)
C.remember(other, b)
check('the same id in another house is another wall') { C.stored(other).size == 6 }
other.gone = [1, 2, 3, 4]
C.remember(other, at([entry('X9', [0, 0, 0, 9, 9, 9])], 'A', [0, 0]))
check('a deleted house that is built again starts afresh') { C.stored(other).map { |e| e.values_at('house', 'id') } == [%w[B W1], %w[B W2], %w[A X9]] }
C.change_openings(store, '1', [{ 'id' => 'o1', 'from_mm' => 100, 'to_mm' => 900, 'sill_mm' => 0, 'head_mm' => 2100 }])
check('edit_openings changes the plan of that wall only') { C.stored(store)[0]['openings'] == [[100, 900, 0, 2100]] && C.stored(store).size == 3 }
C.change_openings(store, '99', [])
check('a wall outside the plan is left alone') { C.stored(store).size == 3 }
store.set_attribute(C::DICT, C::KEY, '{broken')
check('a damaged plan reads as none') { C.stored(store) == [] }
puts "#{$checks} checks passed"
