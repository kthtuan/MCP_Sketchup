# The door library: specs, plans, the place of a unit in its wall, and the whole of place_doors on a
# small stand-in for SketchUp (drawing itself is tested in SketchUp). ruby tests/test_door_library.rb
require 'json'

class Numeric
  def mm = to_f
  def to_mm = to_f
end

module Geom
  class Vector3d
    attr_accessor :x, :y, :z

    def initialize(x = 0, y = 0, z = 0) = (@x, @y, @z = x.to_f, y.to_f, z.to_f)
    def length = Math.sqrt(x * x + y * y + z * z)
    def cross(o) = Vector3d.new(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    def transform(t) = Vector3d.new(*t.turn([x, y, z]))
  end

  class Point3d < Vector3d
    def transform(t) = Point3d.new(*t.turn([x, y, z]).zip(t.at).map(&:sum))
    def to_a = [x, y, z]
  end

  # Columns of a 3x3 matrix and an origin.
  class Transformation
    attr_reader :axes, :at

    def initialize(axes = [[1, 0, 0], [0, 1, 0], [0, 0, 1]], at = [0, 0, 0])
      axes, at = axes.each_slice(4).map { |c| c[0, 3] }.then { |c| [c[0, 3], c[3]] } if axes.size == 16
      @axes, @at = axes.map { |a| a.map(&:to_f) }, at.map(&:to_f)
    end
    def to_a = [@axes, @at]
    def self.axes(o, x, y, z) = new([x, y, z].map { |v| [v.x, v.y, v.z] }, [o.x, o.y, o.z])
    def turn(v) = (0..2).map { |i| (0..2).sum { |k| axes[k][i] * v[k] } }
    def *(other) = Transformation.new(other.axes.map { |a| turn(a) }, turn(other.at).zip(at).map(&:sum))

    # Rigid or evenly scaled along its own axes, which is all these tests need.
    def inverse
      inv = (0..2).map { |i| (0..2).map { |k| axes[k][i] / axes[k].sum { |v| v * v } } }
      t = Transformation.new(inv)
      Transformation.new(inv, t.turn(at).map(&:-@))
    end
  end

  class BoundingBox
    def initialize = @points = []
    def add(*pts) = @points.concat(pts) && self
    def empty? = @points.empty?
    def min = Point3d.new(*%i[x y z].map { |k| @points.map(&k).min })
    def max = Point3d.new(*%i[x y z].map { |k| @points.map(&k).max })
    def center = Point3d.new((min.x + max.x) / 2, (min.y + max.y) / 2, (min.z + max.z) / 2)
    def width = max.x - min.x
    def height = max.y - min.y
    def depth = max.z - min.z
    def corner(i) = Point3d.new(i[0].zero? ? min.x : max.x, i[1].zero? ? min.y : max.y, i[2].zero? ? min.z : max.z)
    def contains?(p) = %i[x y z].all? { |k| p.public_send(k).between?(min.public_send(k) - 0.01, max.public_send(k) + 0.01) }
  end
end
IDENTITY = Geom::Transformation.new
Z_AXIS = Geom::Vector3d.new(0, 0, 1)

module Fake
  @ids = 0
  def self.id = @ids += 1

  module Attributes
    def set_attribute(_, k, v) = (@attributes ||= {})[k] = v
    def get_attribute(_, k) = (@attributes ||= {})[k]
  end
  Layer = Struct.new(:name)
end

module Sketchup
  class Layers < Array
    def [](key) = key.is_a?(String) ? find { |l| l.name == key } : super
    def add(name) = self[name] || push(Fake::Layer.new(name)).last
  end

  class ComponentInstance
    include Fake::Attributes
    attr_accessor :name, :layer, :transformation, :wall, :parent
    attr_reader :definition, :persistent_id, :entityID

    def initialize(definition, transformation, parent)
      @definition, @transformation, @parent, @name = definition, transformation, parent, ''
      @persistent_id = @entityID = Fake.id
      @layer = MODEL.layers[0]
      definition.instances << self
    end

    def definition=(new)
      @definition.instances.delete(self)
      (@definition = new).instances << self
    end
    def entities = definition.entities
    def valid? = true
  end
  class Group < ComponentInstance; end

  class ComponentDefinition
    include Fake::Attributes
    attr_accessor :name, :size
    attr_reader :entities, :instances

    def initialize(name) = (@name, @entities, @instances = name, Entities.new(self), [])
    def valid? = MODEL.definitions.include?(self)
    def count_used_instances = instances.size
    def bounds = Geom::BoundingBox.new.tap { |b| b.add(Geom::Point3d.new, Geom::Point3d.new(*size)) if size }
  end

  class Entities < Array
    def initialize(owner) = (super(); @owner = owner)
    def add_group = push(Group.new(MODEL.definitions.add('Group'), IDENTITY, @owner)).last
    def add_instance(d, t) = push(ComponentInstance.new(d, t, @owner)).last
  end

  class Definitions < Array
    def add(name) = push(ComponentDefinition.new(name)).last
    def remove(d) = (d.entities.each { |e| e.definition.instances.delete(e) }; delete(d))
  end

  class Model
    include Fake::Attributes
    attr_reader :entities, :definitions, :layers, :selection, :log

    def initialize
      @entities, @definitions, @layers, @selection, @log = Entities.new(self), Definitions.new, Layers.new([Fake::Layer.new('Untagged')]), [], []
    end
    def title = 'Test'
    def active_path = nil
    def start_operation(name, _) = log << name
    def commit_operation = log << :commit
    def abort_operation = log << :abort
  end
  def self.active_model = MODEL
  def self.status_text=(_); end
end

require_relative '../ai_sketch_bridge/tag_names'
require_relative '../ai_sketch_bridge/assembly_checks'
require_relative '../ai_sketch_bridge/curves'
AISketchBridge::SECTION_DICT = 'ai_sketch_bridge' # from sections.rb
require_relative '../ai_sketch_bridge/geometry'
require_relative '../ai_sketch_bridge/extrusions'
require_relative '../ai_sketch_bridge/wall_openings'
require_relative '../ai_sketch_bridge/bent_walls'
require_relative '../ai_sketch_bridge/door_library'
require_relative '../ai_sketch_bridge/company_doors'
require_relative '../ai_sketch_bridge/door_samples'
require_relative '../ai_sketch_bridge/door_units'
L = AISketchBridge::DoorLibrary
B = AISketchBridge
W = AISketchBridge::WallOpenings
MODEL = Sketchup::Model.new

# Stand-ins for the parts of the plugin that need SketchUp.
module AISketchBridge
  class << self
    attr_accessor :questions, :answer, :calls, :server, :drawn

    def model_token(_) = 'token'
    def ensure_root_editing_context(_) = nil
    def check_deadline(request) = request.fetch('deadline') > Time.now.to_f || raise('too late')
    def confirm_edit(text) = (questions << text) && answer
    def apply_tag(model, entity, tag) = entity.layer = model.layers.add(tag)
    def read_wall(entity, _) = entity.wall
    def read_bent_wall(entity, _) = entity.respond_to?(:stretches) ? entity.stretches : []
    def run_plan_cli(_tool, args) = (calls << args) && server.call(args)

    def collect_instances_with_tr(entities, tr = IDENTITY)
      entities.flat_map { |e| [[e, tr]] + collect_instances_with_tr(e.definition.entities, tr * e.transformation) }
    end

    def draw(items)
      items.map { |i| drawn << i; @unit_entities.add_group.tap { |g| g.name = i['name']; apply_tag(MODEL, g, i['tag']) }.persistent_id.to_s }
    end
    def run_made_all?(_) = false

    # The wall as it reads after it was drawn again.
    def rebuild_wall(_model, entity, _tr, wall, openings, outer, holes)
      if wall[:part]
        k = entity.stretches.index { |w| w[:part] == wall[:part] }
        return entity.stretches[k] = entity.stretches[k].merge(state: W.read(outer, holes).then { |s| s.merge(openings: part_numbers(s[:openings], wall[:part])) })
      end
      W.read(outer, holes).then { |s| entity.wall = entity.wall.merge(state: s) if s[:openings].size == openings.size }
    end

    # Every drawing command of the plugin starts with these two.
    def begin_command(args) = args.fetch('model_token') && check_deadline(args)
    def create_extrusions(_, args) = begin_command(args) && { 'created' => draw(args['profiles']) }
    def follow_me(_, args) = begin_command(args) && { 'created' => draw(args['sweeps']).map { |id| { 'id' => id } } }

    def group_entities(model, args)
      begin_command(args)
      d = model.definitions.add(args['group_name'])
      @unit_entities.select { |e| args['target_ids'].include?(e.persistent_id.to_s) }.each { |e| @unit_entities.delete(e); d.entities << e }
      { 'group_id' => @unit_entities.add_instance(d, IDENTITY).tap { |i| i.name = args['group_name'] }.persistent_id.to_s }
    end
  end
  self.questions = []
  self.calls = []
  self.drawn = []
  self.answer = true
  self.server = lambda do |args|
    units = args['openings'].map { |o| { 'name' => o['name'], 'type' => o['type'], 'vi' => 'Cửa mẫu', 'leaves' => 1 } }
    steps = args['openings'].flat_map do |o|
      n = o['name']
      path = %w[Library Unit A-DOOR]
      tag = o['type'] =~ /window|fixed/ ? 'A-WINDOW' : 'A-DOOR'
      [{ 'id' => "#{n}_frame_1", 'tool' => 'create_extrusions', 'args' => { 'parent_path' => path, 'profiles' => [{ 'name' => "#{n}_Frame", 'tag' => 'A-DOOR' }] } },
       { 'id' => "#{n}_leaf_1_parts", 'tool' => 'create_extrusions', 'args' => { 'parent_path' => path, 'profiles' => [{ 'name' => "#{n}_Leaf", 'tag' => 'A-DOOR' }] } },
       { 'id' => "#{n}_leaf_1", 'tool' => 'group_entities', 'args' => { 'parent_path' => path, 'group_name' => "#{n}_Leaf_1", 'as_component' => true, 'tag' => 'A-DOOR' }, 'collect_created_ids_from' => ["#{n}_leaf_1_parts"] },
       { 'id' => "#{n}_unit", 'tool' => 'group_entities', 'args' => { 'parent_path' => path, 'group_name' => n, 'as_component' => true, 'tag' => tag }, 'collect_created_ids_from' => ["#{n}_frame_1", "#{n}_leaf_1"] },
       { 'id' => "#{n}_casing", 'tool' => 'follow_me', 'args' => { 'parent_path' => path, 'sweeps' => [{ 'name' => "#{n}_Casing", 'tag' => 'A-FINISH-WALL' }] } }]
    end
    { 'kind' => 'doors', 'steps' => steps, 'metrics' => { 'units' => units, 'warnings' => ["#{args['openings'][0]['name']}: 2 leaves"] } }
  end
end

$checks = 0
def check(label, ok = true, detail = nil)
  raise "FAILED: #{label} #{detail}" unless ok

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, match)
  yield
  raise "FAILED (no error): #{label}"
rescue ArgumentError, RuntimeError => e
  raise if e.message.start_with?('FAILED')

  check(label, e.message =~ match, e.message)
end

def close(a, b) = a.flatten.zip(b.flatten).all? { |x, y| (x - y).abs < 0.01 }

# --- specs and plans
a = L.spec('alu_door', 899.96, 2200.0, 200, 'hinge' => 'left', 'options' => {}, 'swing' => nil)
check('a spec keeps tidy sizes and only the settings given', a == { 'type' => 'alu_door', 'width_mm' => 900, 'height_mm' => 2200, 'wall_mm' => 200, 'hinge' => 'left' }, a)
check('the key does not depend on the order or on 900 against 900.0', L.key(a) == L.key('hinge' => 'left', 'wall_mm' => 200.0, 'type' => 'alu_door', 'height_mm' => 2200, 'width_mm' => 900))
refused('a type name is checked', /Unknown door type/) { L.spec('../x', 1, 1, 1) }
refused('settings are checked', /open_deg/) { L.spec('alu_door', 900, 2200, 200, 'open_deg' => 120) }
old = { 'type' => 'alu_door', 'hinge' => 'right', 'swing' => 'out', 'options' => { 'profile' => { 'frame_mm' => 60 }, 'handle' => false } }
check('the same type keeps its settings, options are merged', L.settings_for('alu_door', { 'options' => { 'profile' => { 'glass_mm' => 24 } } }, old) ==
  { 'hinge' => 'right', 'swing' => 'out', 'options' => { 'profile' => { 'frame_mm' => 60, 'glass_mm' => 24 }, 'handle' => false } })
check('another type keeps only the hinge side', L.settings_for('wood_flat', {}, old) == { 'hinge' => 'right' })
refused('a plan may not run other commands', /may not run delete_entities/) do
  L.units({ 'kind' => 'doors', 'steps' => [{ 'id' => 'U1_x', 'tool' => 'delete_entities', 'args' => {} }], 'metrics' => { 'units' => [{ 'name' => 'U1' }] } }, ['U1'])
end
check('U1 does not take the steps of U10', L.units({ 'kind' => 'doors', 'steps' => %w[U1_a U10_a].map { |i| { 'id' => i, 'tool' => 'create_mesh', 'args' => {} } }, 'metrics' => { 'units' => [{ 'name' => 'U1' }, { 'name' => 'U10' }] } }, %w[U1 U10])['U1']['steps'].size == 1)
check('errors name type and size, not U1', L.explain('U1: wood_flat is limited', 'U1' => a) == 'alu_door 900 x 2200: wood_flat is limited')
check('tags and part names are made local', L.localize({ 'profiles' => [{ 'name' => 'U1_Frame', 'tag' => 'A-DOOR' }], 'parent_path' => ['A-DOOR'] }, { 'A-DOOR' => 'Cửa đi' }, 'U1', 'D7') ==
  { 'profiles' => [{ 'name' => 'D7_Frame', 'tag' => 'Cửa đi' }], 'parent_path' => ['A-DOOR'] })
check('codes fill the first free number', L.next_code('A-DOOR', %w[D1 D3 W1]) == 'D2' && L.next_code('A-WINDOW', %w[D1 W1]) == 'W2')
check('a type on the floor is planned without a sill, unless asked for', L.plan_arguments('U1' => L.spec('alu_fixed', 2000, 2400, 200, {}, true))['openings'][0].then { |q| q['options'] == { 'sill' => false } && !q.key?('at_floor') } &&
  !L.plan_arguments('U1' => L.spec('alu_window', 1200, 1400, 200))['openings'][0].key?('options'))

# --- where a unit stands
south = { origin: [0, 0, 0], along: [1, 0], length: 6000, thickness: 200 }
north = { origin: [0, 5000, 0], along: [1, 0], length: 6000, thickness: 200 }
opening = { from: 1000.0, to: 1900.0, sill: 500.0, head: 2000.0 }
tiles = ->(kind, x0, x1, y0, y1, z0, z1) { { kind: kind, corners: [x0, x1].product([y0, y1], [z0, z1]) } }
door = { from: 1000, to: 1900, sill: 0, head: 2200, kind: 'door' }
bare = { origin: [0, 5000, 0], along: [1, 0], length: 6000, height: 3000, thickness: 100 }
done = [tiles.('floor', 1000, 1900, 5000, 5100, 0, 10), tiles.('floor', 0, 6000, 5100, 9000, 0, 10), tiles.('wall', 0, 6000, 5100, 5112, 10, 2400), tiles.('wall', 3000, 6000, 4990, 5000, 10, 2400)]
sat = L.seat(bare, door, done)
check('a door stands on the floor that runs through it and is as deep as the wall with its tiles', sat == { flat: bare.merge(origin: [0.0, 5000.0, 0], thickness: 112.0), lift: 10.0 })
check('tiles in front move the front of the unit', L.seat(bare, door, [tiles.('wall', 0, 6000, 4990, 5000, 10, 2400)])[:flat].values_at(:origin, :thickness) == [[0.0, 4990.0, 0], 110.0])
check('a floor beside the wall lifts nothing', L.seat(bare, door, [done[1]])[:lift].zero?)
check('a window is not lifted', L.seat(bare, door.merge(kind: 'window', sill: 5), done)[:lift].zero?)
check('front outside: the left jamb on the front face', L.place(south, opening, 1) == { origin: [1000, 0, 500], x_axis: [1, 0] })
check('back outside: the other jamb on the back face', close(L.place(north, opening, -1).values, [[1900, 5200, 500], [-1, 0]]))
east = { origin: [6000, 0, 0], along: [0, 1], length: 5000, thickness: 200 }
check('a wall along y: front faces +x, the unit goes in to -x', L.place(east, opening, 1) == { origin: [6000, 1000, 500], x_axis: [0, 1] } && close(L.place(east, opening, -1).values, [[5800, 1900, 500], [0, -1]]))
check('outside looks away from the middle of the storey', [L.outward(south, [3000, 2500]), L.outward(north, [3000, 2500]), L.outward(east, [3000, 2500])] == [1, -1, 1])
[[south, 1], [south, -1], [north, -1], [east, 1], [east, -1]].each do |w, o|
  at = L.place(w, opening, o)
  raise 'in_opening?' unless L.in_opening?(w, opening, at[:origin], at[:x_axis], 900) && !L.in_opening?(w, { from: 3000, to: 3900, sill: 500, head: 2000 }, at[:origin], at[:x_axis], 900)
end
check('a unit is found again in its own opening, whichever side is outside')

# --- the click: the ray meets the nearest wall, and only an opening counts
seen = [{ flat: south.merge(height: 3000), openings: [{ from: 1000, to: 1900, sill: 0, head: 2200 }] }, { flat: north.merge(height: 3000), openings: [{ from: 1000, to: 1900, sill: 0, head: 2200 }] }]
check('a click from the front takes the opening of the front wall', L.hit(seen, [1400, -5000, 1500], [0, 1, 0]) == [0, seen[0][:openings][0]])
check('solid wall in front hides the opening behind', L.hit(seen, [3000, -5000, 1500], [-0.16, 1, 0]).nil?)
check('from the back the back wall comes first', L.hit(seen, [1400, 9000, 1500], [0, -1, 0]) == [1, seen[1][:openings][0]])
check('above the wall, behind the eye and along the wall there is nothing', L.hit(seen, [1400, -5000, 5000], [0, 1, 0]).nil? && L.hit(seen, [1400, -5000, 1500], [0, -1, 0]).nil? && L.hit(seen, [1400, -5000, 1500], [1, 0, 0]).nil?)

check('solid wall tells where it was hit', L.wall_hit(seen, [3000, -5000, 1500], [0, 1, 0]) == [0, nil, 3000.0, 1500.0])
check('a new opening goes near the click, on whole centimetres, clear of the ends', [2003, 0, 6000].map { |u| L.jamb_near(south, u, 900) } == [1550, 50, 5050] && L.jamb_near(south, 0, 5950).nil?)

check('an awning window opens outwards though the doors open in', L.settings_for('alu_window_awning', { 'swing' => 'in' }, nil) == { 'swing' => 'out' } && L.settings_for('wood_flat', { 'swing' => 'in' }, nil) == { 'swing' => 'in' })

# --- tags of an office template
check('tags that look right are suggested', L.suggest_tags(['Untagged', '02_Cửa sổ', '01_Cửa đi', 'Nẹp']) == { 'A-DOOR' => '01_Cửa đi', 'A-WINDOW' => '02_Cửa sổ', 'A-FINISH-WALL' => 'Nẹp' })
check('not when the file has the tag itself or a map', L.suggest_tags(%w[A-DOOR Doors Windows], 'A-WINDOW' => 'Windows') == {})

# --- place_doors on a small house: two walls in a group A-WALL, moved 100 mm up with its storey
def wall(entities, flat, openings)
  d = MODEL.definitions.add('wall')
  e = entities.add_instance(d, IDENTITY)
  e.name = 'W'
  e.layer = MODEL.layers.add('A-WALL')
  o = flat[:origin]
  e.wall = { origin: Geom::Point3d.new(o[0], o[1], o[2] + 100), along: Geom::Vector3d.new(*flat[:along], 0), length: flat[:length], height: 3000.0, thickness: flat[:thickness].to_f,
             state: { base: 0.0, contour: [[0.0, 0.0], [flat[:length].to_f, 0.0], [flat[:length].to_f, 3000.0], [0.0, 3000.0]], openings: openings.each_with_index.map { |(k, f, t, s, h), i| { id: "o#{i + 1}", kind: k, from: f.to_f, to: t.to_f, sill: s.to_f, head: h.to_f, shape: 'rect' } } } }
  e
end
storey = MODEL.entities.add_group
storey.transformation = Geom::Transformation.new(IDENTITY.axes, [0, 0, 100])
walls = storey.entities.add_group
walls.name = 'A-WALL'
w1 = wall(walls.entities, south, [['door', 1000, 1900, 0, 2200], ['door', 2500, 3400, 0, 2200], ['window', 4000, 5200, 900, 2300]])
w2 = wall(walls.entities, north, [['door', 1000, 1900, 0, 2200], ['door', 3000, 3800, 0, 2200]])
ask = ->(q) { B.place_doors(MODEL, { 'model_token' => 'token', 'deadline' => Time.now.to_f + 60 }.merge(q)) }
id = ->(e) { e.persistent_id.to_s }
units = -> { MODEL.definitions.select { |d| B.door_record(d) } }

dry = ask.call('all' => true, 'dry_run' => true)
check('dry_run lists every opening and builds nothing', dry['openings'].size == 5 && dry['openings'][2].values_at('kind', 'width_mm', 'sill_mm') == ['window', 1200, 900] && units.call.empty? && MODEL.log.empty?)
# Cladding has the openings of the wall behind it; all: true does not take it for a wall.
sheets = storey.entities.add_group
sheets.name = 'A-FINISH-WALL'
sheet = wall(sheets.entities, south.merge(thickness: 15), [['door', 1000, 1900, 0, 2200]])
check('all: true leaves tiles and cladding alone', ask.call('all' => true, 'dry_run' => true)['openings'].size == 5)
check('named by its id it can still be chosen', ask.call('wall_ids' => [id.call(sheet)], 'dry_run' => true)['openings'].size == 1)
storey.entities.delete(sheets)
faces = MODEL.entities.add_group
faces.set_attribute('ai_sketch_bridge', 'section_faces', '7')
cut = faces.entities.add_group
cut.name = 'A-FINISH-WALL'
wall(cut.entities, south.merge(thickness: 15), [])
check('the cut faces of a section are no finish', B.door_scene(MODEL)[:finishes].empty? && B.door_scene(MODEL)[:walls].none? { |w| w[:finish] })
faces.set_attribute('ai_sketch_bridge', 'section_faces', nil)
check('  the same group without its mark is one', B.door_scene(MODEL)[:finishes].size == 1)
MODEL.entities.delete(faces)
refused('a wall without a type for its openings', /No type given for this door/) { ask.call('wall_ids' => [id.call(w2)]) }

B.answer = false
refused('No builds nothing', /declined/) { ask.call('all' => true, 'door_type' => 'wood_flat') }
check('and leaves no operation behind', MODEL.log.empty? && units.call.empty?)
B.answer = true
B.calls.clear
r = ask.call('all' => true, 'door_type' => 'wood_flat')
check('the window without a type is reported, the four doors are placed', r['skipped'].size == 1 && r['skipped'][0]['kind'] == 'window' && r['placements'].size == 4, r)
check('equal openings share a component; the plan of a declined call is not asked for twice', r['placements'].map { |p| p['code'] } == %w[D1 D1 D1 D2] && units.call.size == 2 && B.calls.empty?)
check('one operation, one question', MODEL.log == ['Place Doors', :commit] && B.questions.last =~ /3 x wood_flat 900 x 2200/)
beside = storey.entities.find { |e| e.name == 'A-DOOR' }
check('the doors stand in a group beside the walls, in the storey', beside && beside.entities.size == 4 && beside.layer.name == 'A-DOOR')
stands = beside.entities.map { |e| (storey.transformation * beside.transformation * e.transformation).then { |t| [t.at, t.axes[0]] } }
check('each at its own opening, outside on the outside', close(stands, [[[1000, 0, 100], [1, 0, 0]], [[2500, 0, 100], [1, 0, 0]], [[1900, 5200, 100], [-1, 0, 0]], [[3800, 5200, 100], [-1, 0, 0]]]), stands)
d1 = beside.entities[0].definition
check('a unit holds frame, leaf and casing, named by its code', d1.entities.map(&:name) == %w[D1_Frame D1_Leaf_1 D1_Casing] && d1.name == 'D1 Cửa mẫu 900 x 2200', d1.entities.map(&:name))
check('notes of the server come back under the code', r['notes'][0] == 'D1: 2 leaves' && r['notes'][1].start_with?('4 doors stand on the slab'), r['notes'])

# another type for one door: replaced where it stands, same entity
MODEL.log.clear
door = beside.entities[1]
r = ask.call('door_ids' => [id.call(door)], 'type' => 'wood_panel', 'hinge' => 'right')
check('a change of type keeps the entity and its place', r['placements'] == [{ 'id' => id.call(door), 'code' => 'D3', 'type' => 'wood_panel', 'replaced' => true, 'wall_id' => id.call(w1), 'opening_id' => 'o2' }] && beside.entities.size == 4 && close(door.transformation.at, [2500, 0, 0]), r)
check('the others stay as they were', beside.entities[0].definition.equal?(d1) && d1.instances.size == 2)

# the wall opening was made wider and moved: the unit follows, with its own type and hinge
w1.wall[:state][:openings][1].merge!(from: 2600.0, to: 3700.0)
r = ask.call('door_ids' => [id.call(door)])
spec = B.door_record(door.definition)['spec']
check('after the opening changed the unit is built for its new size', spec.values_at('type', 'width_mm', 'hinge') == ['wood_panel', 1100, 'right'] && close(door.transformation.at, [2600, 0, 0]), spec)
check('the type nobody uses any more is gone', units.call.size == 3 && MODEL.definitions.none? { |d| d.name.start_with?('D3 ') && d.instances.empty? }, units.call.map(&:name))

# flip
ask.call('openings' => [{ 'wall_id' => id.call(w1), 'opening_id' => 'o1', 'flip' => true }])
check('flip turns the unit round in its opening', close([beside.entities[0].transformation.at, beside.entities[0].transformation.axes[0]], [[1900, 200, 0], [-1, 0, 0]]) && beside.entities.size == 4)
ask.call('openings' => [{ 'wall_id' => id.call(w1), 'opening_id' => 'o1' }])
check('and it stays that way until flipped again', close(beside.entities[0].transformation.at, [1900, 200, 0]))

# a stretched unit without a wall is rebuilt at its new width
loose = MODEL.entities.add_instance(d1, Geom::Transformation.new([[1.5, 0, 0], [0, 1, 0], [0, 0, 1]], [0, 20_000, 0]))
ask.call('door_ids' => [id.call(loose)])
check('a unit stretched by hand becomes a true unit of that width', B.door_record(loose.definition)['spec']['width_mm'] == 1350 && close(loose.transformation.axes, IDENTITY.axes))

# leaves drawn open: another component, the same code
r = ask.call('door_ids' => [id.call(beside.entities[3])], 'open_deg' => 60)
check('an open door keeps its code', r['placements'][0]['code'] == 'D2' && beside.entities[3].definition.name.end_with?('mở 60°'), r)
r = ask.call('openings' => [{ 'wall_id' => id.call(w2), 'opening_id' => 'o2', 'open_deg' => 0, 'type' => 'alu_fixed' }])
check('fixed glass on the floor is a window by code and tag', r['placements'][0]['code'] == 'W1' && beside.entities[3].layer.name == 'A-WINDOW', r)
ask.call('openings' => [{ 'wall_id' => id.call(w2), 'opening_id' => 'o2', 'type' => 'wood_flat' }])

# --- arches and circles
half = L.spec('wood_arch', 900.4, 2200, 200, {}, true, 'arch_rise_mm' => 450.2)
check('a half round is exactly half the width', half.values_at('width_mm', 'arch_rise_mm') == [900.4, 450.2] && L.spec('wood_arch', 901, 2200, 200, {}, true, 'arch_rise_mm' => 450.3)['arch_rise_mm'] == 450.5)
check('a round unit is as high as wide', L.spec('round_fixed', 900, 899.8, 200, {}, false, 'round' => true).values_at('height_mm', 'round') == [900, true])
check('sizes in words', [L.size_text(half), L.size_text('width_mm' => 900, 'height_mm' => 900, 'round' => true)] == ['900 x 2200 vòm 450', 'Ø900'])
check('scaled by hand: half round stays half round, a low arch scales', L.as_opening(half, 1350, 2200)[:rise] == 675 && L.as_opening(half.merge('arch_rise_mm' => 150), 900, 4400)[:rise] == 300)

at = ->(w, i) { w.wall[:state][:openings][i] }
gable = wall(walls.entities, east, [['door', 500, 1500, 0, 2400], ['window', 2500, 3500, 900, 2100]])
r = ask.call('openings' => [{ 'wall_id' => id.call(gable), 'opening_id' => 'o1', 'type' => 'wood_arch', 'opening_shape' => 'arched' }, { 'wall_id' => id.call(gable), 'opening_id' => 'o2', 'type' => 'round_fixed', 'opening_shape' => 'round' }])
check('a rectangular opening becomes a half round, another one a circle, in one step', at.call(gable, 0).values_at(:shape, :head).then { |s, h| s == 'arch' && (h - 2400).abs < 0.5 } && at.call(gable, 1)[:shape] == 'round' && r['walls_redrawn'].size == 1, r)
check('the question says so', B.questions.last =~ /1 wall gets new or changed openings/ && B.questions.last =~ /wood_arch 1000 x 2400 vòm 500/ && B.questions.last =~ /round_fixed Ø1000/, B.questions.last)
check('the schedule names the arch and the circle', r['types'].map { |t| t.values_at('arch_rise_mm', 'round') } == [[500, nil], [nil, true]], r['types'])
arched = MODEL.definitions.find { |d| B.door_record(d)&.dig('spec', 'type') == 'wood_arch' }.instances[0]
circle = MODEL.definitions.find { |d| B.door_record(d)&.dig('spec', 'type') == 'round_fixed' }.instances[0]
arch_code = arched.name
r = ask.call('door_ids' => [id.call(arched)], 'type' => 'alu_arch')
check('the only unit of its code keeps the code with another type', r['placements'][0]['code'] == arch_code && r['types'].size == 1, r)
check('another type in the same arch leaves the wall alone', !r.key?('walls_redrawn') && B.door_record(arched.definition)['spec'].values_at('type', 'arch_rise_mm') == ['alu_arch', 500], r)
gable.wall[:state] = W.read(*W.rings(gable.wall[:state], W.change(gable.wall[:state], [{ 'id' => 'o1', 'to_mm' => 1700 }, { 'id' => 'o2', 'from_mm' => 2400, 'to_mm' => 3600 }])))
ask.call('wall_ids' => [id.call(gable)])
check('wider openings: the units follow with new arcs', B.door_record(arched.definition)['spec'].values_at('width_mm', 'arch_rise_mm') == [1200, 600] && B.door_record(circle.definition)['spec'].values_at('width_mm', 'height_mm', 'round') == [1200, 1200, true])
ask.call('door_ids' => [id.call(arched)], 'type' => 'wood_flat', 'opening_shape' => 'rectangular')
check('back to a straight head', at.call(gable, 0)[:shape] == 'rect' && !B.door_record(arched.definition)['spec'].key?('arch_rise_mm'))
refused('an unknown shape', /opening_shape must be/) { ask.call('door_ids' => [id.call(arched)], 'opening_shape' => 'star') }
r = ask.call('door_ids' => [id.call(arched)], 'width_mm' => 1000, 'height_mm' => 2300)
check('a new size changes the opening and the unit together', at.call(gable, 0).values_at(:from, :to, :head).map(&:round) == [600, 1600, 2300] && B.door_record(arched.definition)['spec'].values_at('width_mm', 'height_mm') == [1000, 2300] && r['walls_redrawn'].size == 1, r)
r = ask.call('openings' => [{ 'wall_id' => id.call(gable), 'from_mm' => 3700, 'width_mm' => 800, 'height_mm' => 2100, 'type' => 'wood_flat' }, { 'wall_id' => id.call(gable), 'from_mm' => 1700, 'width_mm' => 600, 'height_mm' => 600, 'sill_mm' => 1500, 'type' => 'alu_window' }])
check('openings are cut into solid wall with their units', gable.wall[:state][:openings].size == 4 && r['placements'].map { |p| p['opening_id'] }.sort == %w[o2 o4] && r['placements'].none? { |p| p['replaced'] }, r)
refused('a new opening over a door', /overlap/) { ask.call('openings' => [{ 'wall_id' => id.call(gable), 'from_mm' => 3900, 'width_mm' => 800, 'height_mm' => 2100, 'type' => 'wood_flat' }]) }
refused('a new opening needs a size', /width_mm/) { ask.call('openings' => [{ 'wall_id' => id.call(gable), 'from_mm' => 3900, 'type' => 'wood_flat' }]) }
coarse = (0..6).map { |i| Math::PI * (1 - i / 6.0) }.map { |a| [2000 + 400 * Math.cos(a), 1800 + 400 * Math.sin(a)] }
gable.wall[:state] = W.read([[0, 0], [1600, 0], *coarse, [2400, 0], [5000, 0], [5000, 3000], [0, 3000]], [])
r = ask.call('wall_ids' => [id.call(gable)], 'type' => 'wood_arch')
check('a coarse arc drawn by hand is drawn finer when a unit goes in', r['walls_redrawn'].size == 1 && at.call(gable, 0)[:ring].size > 12 && W.refined(at.call(gable, 0), 0.0).nil?, r)
gable.wall[:state] = W.read([[0, 0], [1600, 0], [1600, 1800], [2000, 2600], [2400, 1800], [2400, 0], [5000, 0], [5000, 3000], [0, 3000]], [])
refused('a gothic opening is refused with the way out', /free shape.*opening_shape/) { ask.call('wall_ids' => [id.call(gable)], 'type' => 'wood_arch') }
r = ask.call('wall_ids' => [id.call(gable)], 'type' => 'wood_arch', 'opening_shape' => 'half_round')
check('and changed when asked', r['placements'].size == 1 && at.call(gable, 0)[:shape] == 'arch')
MODEL.definitions.select { |d| B.door_record(d)&.dig('spec', 'type') =~ /arch|round/ }.each do |d|
  d.instances.dup.each { |e| [storey, *storey.entities].each { |g| g.entities.delete(e) if g.is_a?(Sketchup::Group) } && d.instances.delete(e) }
  MODEL.definitions.remove(d)
end
walls.entities.delete(gable)

# the tool of the window: what a click on solid wall or on an opening does
module Sketchup
  class SelectionObserver; end
  class Color
    def initialize(*) = nil
  end
end
CONSTRAIN_MODIFIER_MASK = 4
require_relative '../ai_sketch_bridge/door_picker'
require_relative '../ai_sketch_bridge/door_dialog'
D = B::DoorDialog
def D.say(text, ok = true) = (@said = [text, ok]) && nil
def D.said = @said
def D.fetch(specs)
  B.fetch_door_plans(specs) { |args| B.run_plan_cli('plan_doors', args) }
  yield nil
end
def D.push_selection = nil
view = Object.new
def view.invalidate = nil
def view.pickray(x, z) = [Geom::Point3d.new(x, 20_000, z), Geom::Vector3d.new(0, -1, 0)]
tool_wall = wall(MODEL.entities, { origin: [0, 10_000, -100], along: [1, 0], length: 6000, thickness: 200 }, [])
tool_wall.wall[:state] = W.read([[0, 0], [500, 0], [500, 2200], [1400, 2200], [1400, 0], [6000, 0], [6000, 3000], [0, 3000]], [])
tool = B::DoorTool.new
tool.send(:read)
click = ->(x, z, choice, flags = 0) { D.instance_variable_set(:@choice, choice) && tool.onLButtonUp(flags, x, z, view) }
cut = { 'type' => 'wood_flat', 'kind' => 'door', 'cut' => { 'width_mm' => 900, 'height_mm' => 2200, 'sill_mm' => 0 } }
click.call(3000, 1000, cut)
check('a click on solid wall cuts an opening there with its door', tool_wall.wall[:state][:openings].map { |o| o.values_at(:from, :to, :head).map(&:round) } == [[500, 1400, 2200], [2550, 3450, 2200]] && D.said[0].include?('900 x 2200'), D.said)
click.call(3000, 1000, cut.merge('type' => 'wood_panel', 'width_mm' => 1000))
check('a click on that opening with a width changes both', tool_wall.wall[:state][:openings][1].values_at(:from, :to).map(&:round) == [2500, 3500] && tool.instance_variable_get(:@scene)[:doors].any? { |d| d[:record]['spec'].values_at('type', 'width_mm') == ['wood_panel', 1000] }, D.said)
click.call(1800, 1000, cut)
check('no opening over another one', D.said[0].include?('đè lên') && tool_wall.wall[:state][:openings].size == 2, D.said)
click.call(4800, 1500, 'type' => 'round_fixed', 'kind' => 'window', 'opening_shape' => 'round', 'cut' => { 'width_mm' => 1000, 'height_mm' => 1000, 'sill_mm' => 1200 })
check('a round window is cut as a circle', tool_wall.wall[:state][:openings][2].values_at(:shape, :sill, :head).then { |s, a, b| s == 'round' && (a - 1200).abs < 1 && (b - 2200).abs < 1 }, D.said)
click.call(4800, 1500, 'type' => 'alu_window', 'kind' => 'window', 'opening_shape' => 'not_round')
check('an ordinary window in the round opening makes it a rectangle again', tool_wall.wall[:state][:openings][2][:shape] == 'rect', D.said)
look = ->(i) { tool_wall.wall[:state][:openings][i].values_at(:kind, :from, :to, :sill, :head).map { |v| v.is_a?(Numeric) ? v.round : v } }
window = { 'type' => 'alu_window', 'kind' => 'window', 'opening_shape' => 'not_round', 'stand' => 'sill' }
door = cut.merge('stand' => 'floor')
click.call(3000, 1000, window)
check('a window in place of a door gets a sill, the head stays', look.call(1) == ['window', 2500, 3500, 900, 2200] && tool.instance_variable_get(:@scene)[:doors].any? { |d| d[:record]['spec'].values_at('type', 'height_mm') == ['alu_window', 1300] && !d[:record]['spec']['at_floor'] }, [look.call(1), D.said])
click.call(3000, 1500, window.merge('type' => 'wood_window'))
check('another window leaves the opening alone', look.call(1) == ['window', 2500, 3500, 900, 2200], [look.call(1), D.said])
click.call(3000, 1500, door)
check('a door in place of a window goes down to the floor', look.call(1) == ['door', 2500, 3500, 0, 2200], [look.call(1), D.said])
click.call(3000, 1000, window.merge('sill_mm' => 0))
check('a window down to the floor when the sill is given as 0', look.call(1) == ['door', 2500, 3500, 0, 2200], [look.call(1), D.said])
click.call(3000, 1000, window.merge('options' => { 'handle' => 'lever' }))
check('and it stays there when only a setting changes', look.call(1) == ['door', 2500, 3500, 0, 2200], [look.call(1), D.said])
click.call(3000, 1000, door)
click.call(3000, 1000, window.merge('height_mm' => 1100, 'width_mm' => 1200))
check('a height that was given is measured from the new sill', look.call(1) == ['window', 2400, 3600, 900, 2000], [look.call(1), D.said])
click.call(900, 1000, window.reject { |k, _| k == 'stand' }.merge('type' => 'alu_fixed'))
check('a glass wall may stand on the floor', look.call(0) == ['door', 500, 1400, 0, 2200], [look.call(0), D.said])
click.call(4800, 1500, 'type' => 'round_fixed', 'kind' => 'window', 'opening_shape' => 'round')
click.call(4800, 1500, door.merge('opening_shape' => 'not_round'))
check('a door in a circle', look.call(2).then { |k, _, _, sill, head| k == 'door' && sill == 0 && (head - 2200).abs <= 1 } && tool_wall.wall[:state][:openings][2][:shape] == 'rect', [look.call(2), D.said])
click.call(5000, 9000, cut)
check('beside the wall nothing happens', D.said[1] == false)
MODEL.definitions.select { |d| B.door_record(d) }.each do |d|
  d.instances.select { |e| MODEL.entities.include?(e) && !e.equal?(loose) }.each { |e| MODEL.entities.delete(e) && d.instances.delete(e) }
  MODEL.definitions.remove(d) if d.instances.empty?
end
MODEL.entities.delete(tool_wall)

# --- distances, typed numbers and arrow keys of the tool
class String
  def to_l = Float(self)
end
class Numeric
  def to_l = self == to_i ? to_i : self
  def degrees = self * Math::PI / 180
end
GL_POLYGON = GL_LINE_LOOP = GL_LINES = TextAlignCenter = 1
module Sketchup
  class << self
    attr_accessor :vcb_label, :vcb_value
    def status_text=(t)
      @said = t
    end
    def status_text = @said
  end
end
module Geom
  class Vector3d
    def dot(o) = x * o.x + y * o.y + z * o.z
  end
  class Point3d
    def -(o) = Vector3d.new(x - o.x, y - o.y, z - o.z)
  end
end
def D.js(name, value) = (@js ||= []) << [name, value]
# Looks along -y from y = 20 000, a little down: x grows to the left of the screen, farther is higher.
def view.camera = Struct.new(:eye, :direction) { def perspective? = false }.new(Geom::Point3d.new(0, 40_000, 1500), Geom::Vector3d.new(0, -1, -0.2))
def view.screen_coords(p) = Geom::Point3d.new(-p.x, p.y * 0.2 - p.z, 0)
def view.written = @written ||= []
def view.draw_text(_at, text, **_) = written << text
%i[draw draw2d].each { |m| view.define_singleton_method(m) { |*| nil } }
%i[drawing_color= line_width= line_stipple= tooltip=].each { |m| view.define_singleton_method(m) { |_| nil } }
def view.pickray(x, z) = [Geom::Point3d.new(x, 40_000, z), Geom::Vector3d.new(0, -1, 0)]
line = wall(MODEL.entities, { origin: [0, 30_000, -100], along: [1, 0], length: 6000, thickness: 200 }, [])
line.wall[:state] = W.read([[0, 0], [500, 0], [500, 2200], [1400, 2200], [1400, 0], [6000, 0], [6000, 3000], [0, 3000]], [])
aim = B::DoorTool.new
aim.send(:read)
D.instance_variable_set(:@choice, cut.dup)
aim.onMouseMove(0, 3000, 1000, view)
aim.draw(view)
check('the distances on both sides stand on the wall', view.written == ['1150', '2550', 'Mặt ngoài'], view.written)
check('the nearer one is offered for typing: to the opening beside it', [Sketchup.vcb_label, Sketchup.vcb_value] == ['Cách ô bên cạnh', '1150 mm'], Sketchup.vcb_label)
held = -> { aim.instance_variable_get(:@over)[1].values_at(:from, :to).map(&:round) }
aim.onUserText('700', view)
check('a typed number puts the opening there', held.call == [2100, 3000] && Sketchup.status_text.include?('giữ chỗ'), held.call)
aim.onMouseMove(0, 5000, 1000, view)
check('and it stays there whatever the mouse does', held.call == [2100, 3000])
aim.onCancel(0, view)
check('Esc lets it go', held.call == [4550, 5450] && [Sketchup.vcb_label, Sketchup.vcb_value] == ['Cách đầu tường', '550 mm'], held.call)
aim.onKeyDown(9, 1, 0, view)
aim.onUserText('2000', view)
check('Tab measures from the other side', held.call == [3400, 4300], held.call)
aim.onCancel(0, view)
aim.onUserText('=', view)
check('= puts it in the middle of what is free', held.call == [3250, 4150], held.call)
aim.onUserText(' 1000,5 ', view)
check('a decimal comma is read', (aim.instance_variable_get(:@over)[1][:from] - 4099.5).abs < 0.01, held.call)
aim.onUserText('=', view)
aim.onUserText('9000', view)
check('too far is refused', D.said[0].include?('vượt khỏi') && held.call == [3250, 4150], D.said)
aim.onUserText('x', view)
check('so is what is no number', D.said[0].include?('Không đọc được'))
aim.onReturn(view)
stood = -> { MODEL.entities.select { |e| B.door_record(e.definition) && !e.equal?(loose) } }
placed = -> { stood.call.map { |e| [e.transformation.at, e.transformation.axes[0], B.door_record(e.definition)['spec']['hinge']] }.last }
auto = placed.call
check('Enter places it where it was held', line.wall[:state][:openings][1].values_at(:from, :to).map(&:round) == [3250, 4150] && stood.call.size == 1, D.said)
check('a click with no keys stands as before', [[3250, 30_000, -0], [4150, 30_200, 0]].any? { |x, y, _| auto[0][0].round == x && auto[0][1].round == y } && auto[2].nil?, auto)

# the door that stands there, and the next one
aim.onMouseMove(0, 3700, 1000, view)
now = -> { aim.send(:facing, aim.instance_variable_get(:@over)) }
first = now.call
jamb = ->(f) { L.swings(aim.instance_variable_get(:@over)[0][:flat], aim.instance_variable_get(:@over)[1], f[:outward], f[:hinge], f[:swing], 1)[0][:hinge] }
aim.onKeyDown(37, 1, 0, view)
left = jamb.call(now.call)
aim.onKeyDown(39, 1, 0, view)
right = jamb.call(now.call)
check('left and right arrow: the hinge at that side of the screen', left[0].round == 4150 && right[0].round == 3250, [left, right])
aim.onKeyDown(39, 1, 0, view)
check('pressed again nothing changes', jamb.call(now.call) == right)
aim.onKeyDown(38, 1, 0, view)
far = [now.call, jamb.call(now.call)]
aim.onKeyDown(40, 1, 0, view)
near = [now.call, jamb.call(now.call)]
check('up and down: the leaf on the far or the near face, the hinge at the same jamb', far[1].map(&:round) == [3250, 30_000, -0] && near[1].map(&:round) == [3250, 30_200, 0] && far[0][:outward] == -near[0][:outward], [far, near])
aim.onKeyDown(38, 1, 0, view) if first[:outward] == near[0][:outward]
want = now.call
aim.onLButtonUp(0, 3700, 1000, view)
turned = placed.call
check('a click gives the standing door what was shown', turned[1][0].round == want[:outward] && turned[2] == want[:hinge] && stood.call.size == 1, [turned, want])
aim.onMouseMove(0, 3700, 1000, view)
check('and it is not turned again by looking at it', now.call[:outward] == want[:outward])

# a placed door, with the buttons of the window
unit_at = -> { stood.call[0].then { |e| [e.transformation.at.map(&:round), e.transformation.axes[0].map(&:round), B.door_record(e.definition)['spec']['hinge']] } }
aim.deactivate(view)
MODEL.selection.replace([stood.call[0]])
before = unit_at.call
D.send(:turn, 'hinge')
check('the hinge of the selected door changes, the door stays', unit_at.call[0, 2] == before[0, 2] && unit_at.call[2] != before[2], [before, unit_at.call, D.said])
mid = unit_at.call
D.send(:turn, 'side')
check('the other side of the wall: turned round, hinge at the same jamb', unit_at.call[1][0] == -mid[1][0] && unit_at.call[2] != mid[2] && B.door_record(stood.call[0].definition)['spec']['type'] == 'wood_flat', [mid, unit_at.call])
D.send(:turn, 'side')
check('and back', unit_at.call == mid, unit_at.call)
MODEL.selection.clear
D.send(:turn, 'side')
check('nothing selected is told', D.said[1] == false && D.said[0].include?('Chọn cửa'))

# pairs, sliding doors
info = { 'leaves' => [1, 2], 'width_mm' => [600, 2200] }
check('the leaves as the server counts them', [L.leaves('wood_flat', info, 900), L.leaves('wood_flat', info, 1200), L.leaves('wood_flat', info, 1200, 1), L.leaves('wood_side', info, 1500), L.leaves('x', nil, 900)] == [1, 2, 1, 1, 1])
check('types without a hinge side', %w[alu_sliding roller alu_fixed alu_window_awning glass_block lift_door company_file].none? { |t| L.hinged?(t) } && %w[wood_flat wood_louvre alu_folding wood_window_louvre glass_door].all? { |t| L.hinged?(t) })
def D.known_types = [{ 'id' => 'wood_flat', 'leaves' => [1, 2], 'width_mm' => [550, 2200] }]
pair = { 'type' => 'wood_flat', 'width_mm' => 1600, 'hinge' => 'right' }
single = pair.merge('width_mm' => 900)
[pair, single].each { |x| D.send(:pair_hinges, x) }
check('a pair never hangs from one jamb', !pair.key?('hinge') && single['hinge'] == 'right')
both = L.swings({ origin: [0, 0, 0], along: [1, 0], thickness: 200 }, { from: 1000, to: 2600, sill: 0 }, 1, 'left', 'in', 2)
check('a pair opens from both jambs, inwards', both.map { |x| x[:hinge] } == [[1000, 200, 0], [2600, 200, 0]] && both.all? { |x| x[:arc].last[1].round == 1000 }, both)
stood.call.each { |e| MODEL.entities.delete(e) && e.definition.instances.delete(e) }
MODEL.definitions.select { |d| B.door_record(d) && d.instances.empty? }.each { |d| MODEL.definitions.remove(d) }
MODEL.entities.delete(line)

# a wall that turns: two stretches of one part
bend = MODEL.entities.add_group
bend.name = 'L'
side = lambda do |part, origin, along, length|
  { part: part, blocked: [], origin: Geom::Point3d.new(*origin), along: Geom::Vector3d.new(*along, 0), length: length.to_f, height: 3000.0, thickness: 200.0,
    state: { base: 0.0, contour: [[0.0, 0.0], [length.to_f, 0.0], [length.to_f, 3000.0], [0.0, 3000.0]], openings: [] } }
end
parts = [side[1, [0, 50_000, 0], [1, 0], 4800], side[2, [5000, 50_200, 0], [0, 1], 3800]]
bend.define_singleton_method(:stretches) { parts }
def view.pickray(x, z) = [Geom::Point3d.new(x, 70_000, z), Geom::Vector3d.new(0, -1, 0)]
aim.send(:read)
[1500, 3500].each { |x| aim.onLButtonUp(0, x, 1000, view) }
check('doors go into one stretch of a wall that turns', parts[0][:state][:openings].map { |o| o.values_at(:id, :from, :to) } == [['o101', 1050, 1950], ['o102', 3050, 3950]] && parts[1][:state][:openings].empty?, [parts[0][:state][:openings], D.said])
ask.call('openings' => [{ 'wall_id' => id.call(bend), 'opening_id' => 'o102', 'flip' => true }])
check('an id says which stretch is meant', stood.call.map { |e| e.transformation.axes[0][0].round }.sort == [-1, 1], stood.call.map { |e| e.transformation.axes[0] })
refused('a new opening by wall id alone is refused, as there are two stretches', /turns corners/) { ask.call('openings' => [{ 'wall_id' => id.call(bend), 'from_mm' => 100, 'width_mm' => 900, 'height_mm' => 2200, 'type' => 'wood_flat' }]) }
stood.call.each { |e| MODEL.entities.delete(e) && e.definition.instances.delete(e) }
MODEL.definitions.select { |d| B.door_record(d) && d.instances.empty? }.each { |d| MODEL.definitions.remove(d) }
MODEL.entities.delete(bend)
MODEL.log.clear

# a door of another library in an opening
foreign = walls.entities.add_instance(MODEL.definitions.add('Door 2D'), Geom::Transformation.new(IDENTITY.axes, [4000, 50, 900]))
foreign.definition.size = [1200, 60, 1400]
foreign.name = 'Old window'
r = ask.call('wall_ids' => [id.call(w1)], 'window_type' => 'alu_window')
check('an opening with something else in it is left alone and reported', r['skipped'].any? { |s| s['reason'] =~ /'Old window'.*already stands/ } && r['placements'].none? { |p| p['opening_id'] == 'o3' }, r['skipped'])
walls.entities.delete(foreign)

# tags of the company, a selection, a failing build
MODEL.selection << walls
r = ask.call('selection' => true, 'window_type' => 'alu_window', 'tag_map' => { 'A-WINDOW' => 'Cửa sổ' })
window = storey.entities.find { |e| e.name == 'Cửa sổ' }
check('the selection reaches the walls inside the group; tag_map names the tag', window && window.entities[0].layer.name == 'Cửa sổ' && window.entities[0].name == 'W1' && r['placements'].size == 5, r)
check('the file remembers the tags', B.door_tag_map(MODEL) == { 'A-WINDOW' => 'Cửa sổ' })
MODEL.log.clear
def B.follow_me(*) = raise('no sweep')
refused('an error undoes the whole step', /no sweep/) { ask.call('all' => true, 'type' => 'alu_fixed') }
check('and closes the unit', MODEL.log == ['Place Doors', :abort] && B.instance_variable_get(:@unit_entities).nil?)
B.server = ->(_) { raise 'The planning server did not answer in time. Try again.' }
refused('without the server nothing starts', /did not answer/) { ask.call('all' => true, 'type' => 'hidden') }
check('no operation was opened', MODEL.log.size == 2)

# --- doors from the .skp files of an office
require 'tmpdir'
C = B::CompanyDoors
office = Dir.mktmpdir
C.home = File.join(office, 'home')
FileUtils.mkdir_p(File.join(office, 'cua', 'Cửa sổ'))
['cua/D01.skp', 'cua/Cửa sổ/S01.skp'].each { |f| File.write(File.join(office, f), 'x') }
C.folder = File.join(office, 'cua')
module Sketchup
  def self.version = '24.0'
  class Definitions
    # The door of the file: 1000 x 100 x 2250 with its trim, drawn away from the origin.
    def load(path, allow_newer: false) = find { |d| d.name == path } || add(path).tap { |d| d.size = [1000, 100, 2250] }
  end
end
B.server = ->(_) { raise 'the server was asked' }
B.instance_variable_set(:@door_plans, nil)
file = { 'type' => 'company_file', 'kind' => 'door', 'options' => { 'file' => 'D01.skp', 'own_mm' => [900, 2200], 'kind' => 'door' }, 'cut' => { 'width_mm' => 900, 'height_mm' => 2200, 'sill_mm' => 0 }, 'stand' => 'floor' }
yard = wall(MODEL.entities, { origin: [0, 30_000, -100], along: [1, 0], length: 6000, thickness: 200 }, [['door', 500, 1500, 0, 2300]])
yard_tool = B::DoorTool.new
yard_tool.send(:read)
def view.pickray(x, z) = [Geom::Point3d.new(x, 40_000, z), Geom::Vector3d.new(0, -1, 0)]
hit = ->(x, z, choice) { D.instance_variable_set(:@choice, choice) && yard_tool.onLButtonUp(0, x, z, view) }
in_yard = -> { MODEL.entities.select { |e| B.door_record(e.definition)&.dig('spec', 'type') == 'company_file' } }
hit.call(1000, 1000, file.merge('width_mm' => 900, 'height_mm' => 2200))
unit = in_yard.call[0]
check('a company file goes into the opening, which takes its size, without the server', unit && yard.wall[:state][:openings][0].values_at(:from, :to, :head).map(&:round) == [550, 1450, 2200], D.said)
inner = unit.definition.entities[0]
check('its trim reaches over the opening on both sides, it stands on the floor in the middle of the wall', close([inner.transformation.axes, inner.transformation.at], [[[1, 0, 0], [0, 1, 0], [0, 0, 1]], [-50, 50, 0]]), inner.transformation.to_a)
check('it has a code and a tag like the others', unit.name =~ /\AD\d+\z/ && unit.layer.name == 'A-DOOR' && inner.name == "#{unit.name}_D01" && D.said[0].include?(unit.name), D.said)
hit.call(3000, 1000, file)
check('on solid wall it is cut in, and shares the component', in_yard.call.size == 2 && in_yard.call.map(&:definition).uniq.size == 1, D.said)
hit.call(3000, 1000, file.merge('width_mm' => 1800))
check('another width stretches the file for that opening only', in_yard.call.map { |e| e.definition.entities[0].transformation.axes[0][0] }.sort == [1, 2], D.said)
arch = wall(MODEL.entities, { origin: [0, 32_000, -100], along: [1, 0], length: 6000, thickness: 200 }, [])
arch.wall[:state] = W.read([[0, 0], [500, 0], *(0..24).map { |i| Math::PI * (1 - i / 24.0) }.map { |a| [1000 + 500 * Math.cos(a), 2100 + 500 * Math.sin(a)] }, [1500, 0], [6000, 0], [6000, 3000], [0, 3000]], [])
yard_tool.send(:read)
hit.call(1000, 1000, file.merge('width_mm' => 900, 'height_mm' => 2200, 'opening_shape' => 'rectangular'))
check('a file with a straight head makes an arched opening straight', arch.wall[:state][:openings][0].values_at(:shape, :from, :to, :head).then { |s, *n| [s, *n.map(&:round)] } == ['rect', 550, 1450, 2200], D.said)
MODEL.entities.delete(arch)
in_yard.call.select { |e| e.transformation.at[1] > 31_000 }.each { |e| MODEL.entities.delete(e) && e.definition.instances.delete(e) }
yard_tool.send(:read)
turned = in_yard.call.find { |e| e.transformation.at[0] < 2000 }
MODEL.selection.replace([turned])
was = [turned.transformation.at, turned.transformation.axes[0]].flatten.map(&:round)
wide = B.door_record(turned.definition)['spec']['width_mm']
D.send(:turn, 'hinge')
over = B.door_stand({ entity: turned, parent_tr: IDENTITY, record: B.door_record(turned.definition) })
check('a company file is turned over in its place, without a new component', turned.transformation.axes[0][0].round == -was[3] && over[:mirror] && [over[:corner], over[:x_axis]].flatten.map(&:round) == [*was[0, 3], *was[3, 2]] && B.door_record(turned.definition)['spec']['width_mm'] == wide, [was, over, D.said])
D.send(:turn, 'side')
check('and to the other side of the wall with its hinge where it was', B.door_stand({ entity: turned, parent_tr: IDENTITY, record: B.door_record(turned.definition) }).then { |x| !x[:mirror] && x[:x_axis][0].round == -was[3] }, D.said)
D.send(:turn, 'side')
D.send(:turn, 'hinge')
check('twice is as before', [turned.transformation.at, turned.transformation.axes[0]].flatten.map(&:round) == was, D.said)
MODEL.selection.clear
B.server = ->(_) { raise 'offline' }
hit.call(3000, 1000, file.merge('options' => file['options'].merge('file' => '../x.skp')))
check('a file outside the folder is refused, the door stays', D.said == ['The file must be a .skp inside the company door folder.', false] && in_yard.call.size == 2, D.said)
module UI
  class << self
    attr_accessor :answer
    def inputbox(*) = answer
  end
end
D.instance_variable_set(:@said, nil)
UI.answer = false
D.send(:save_preset, { 'type' => 'wood_flat' })
check('Cancel in the name box says nothing', D.said.nil? && B::DoorSamples.list.empty?)
UI.answer = ['Phòng ngủ']
D.send(:save_preset, { 'type' => 'wood_flat', 'hinge' => 'left', 'width_mm' => 800 })
check('a saved type goes to the finished samples, without the size, and nothing to the folder of the files', B::DoorSamples.list == [{ 'name' => 'Phòng ngủ', 'type' => 'wood_flat', 'hinge' => 'left' }] && C.presets.empty? && D.send(:presets).map { |p| p['name'] } == ['Phòng ngủ'], B::DoorSamples.list)

# --- the picker: a door inside two groups, behind it a wall, in front of it an edge of something else
module Sketchup
  class Face
    attr_reader :plane
    def initialize(plane) = @plane = plane
  end
  class Edge; end
end
view.define_singleton_method(:pick_helper) { @helper }
def view.helper=(h)
  @helper = h
end
helper = Struct.new(:paths) do
  def do_pick(*) = nil
  def count = paths.size
  def path_at(i) = paths[i]
  def transformation_at(i) = paths[i].select { |e| e.respond_to?(:definition) }.map(&:transformation).inject(IDENTITY, :*)
end
floor_group = MODEL.entities.add_group
floor_group.transformation = Geom::Transformation.new(IDENTITY.axes, [0, 0, 500])
room = floor_group.entities.add_group
room.transformation = Geom::Transformation.new(IDENTITY.axes, [100, 0, 0])
deep = room.entities.add_instance(unit.definition, Geom::Transformation.new(IDENTITY.axes, [0, 35_000, 0]))
leaf = Sketchup::Face.new([0, 1, 0, 0])
picker = B::DoorPicker.new
view.helper = helper.new([[yard, Sketchup::Face.new([0, 1, 0, -30_000])], [floor_group, room, deep, deep.definition.entities[0], leaf]])
picker.onLButtonUp(0, 500, 1000, view)
check('one click picks the door inside two groups, in front of the wall', D.picked.size == 1 && D.picked[0][:entity] == deep && D.picked[0][:parent_tr].at == [100, 0, 500], D.picked)
view.helper = helper.new([[unit, unit.definition.entities[0], leaf]])
picker.onLButtonUp(4, 500, 1000, view)
check('Shift adds another', D.picked.map { |p| p[:entity] } == [deep, unit])
picker.onLButtonUp(4, 500, 1000, view)
check('and takes it away again', D.picked.map { |p| p[:entity] } == [deep])
view.helper = helper.new([[unit, unit.definition.entities[0], Sketchup::Face.new([0, 1, 0, 0])], [yard, Sketchup::Face.new([0, 1, 0, -36_000])]])
picker.onLButtonUp(0, 500, 1000, view)
check('a door behind a wall is not picked', D.picked.map { |p| p[:entity] } == [deep] && D.said[0].include?('không có cửa'), D.said)
view.helper = helper.new([[Object.new], [unit, unit.definition.entities[0], leaf]])
picker.onLButtonUp(0, 500, 1000, view)
check('the axes of the model under the cursor do no harm', D.picked.map { |p| p[:entity] } == [unit])
view.helper = helper.new([[Object.new]])
picker.onMouseMove(0, 500, 1000, view)
check('nor on their own', picker.instance_variable_get(:@over).nil?)
view.helper = helper.new([[floor_group, room, deep, deep.definition.entities[0], leaf]])
picker.onLButtonUp(0, 500, 1000, view)
check('what was picked stands in for the selection', D.send(:current, MODEL) == [deep] && B.door_selection(B.door_scene(MODEL), [deep])[:doors].map { |d| d[:entity] } == [deep])
D.picking(false)
check('leaving the picker forgets it', D.picked.empty?)
FileUtils.remove_entry(office)

types = [%w[hidden Cửa\ khung\ ẩn wood], %w[alu_door Cửa\ nhôm alu], %w[wood_flat Cửa\ gỗ\ phẳng wood]].map { |i, v, g| { 'id' => i, 'vi' => v, 'group' => g } }
said = 'hidden 1200 x 2500: hidden is limited to 1000 mm in width. Types that fit 1200 x 2500: alu_door (Cửa nhôm), wood_flat (Cửa gỗ phẳng)'
check('a size that was refused, in Vietnamese', L.refusal_in_vietnamese(said, types) == 'Cửa khung ẩn chỉ rộng tối đa 1000 mm; ô đang là 1200 x 2500. Đổi kích thước ô, hoặc chọn loại vừa ô này: Cửa gỗ phẳng; Cửa nhôm. Muốn giữ loại này thì nhập Số cánh.', L.refusal_in_vietnamese(said, types))
check('nothing fits', L.refusal_in_vietnamese('x 9000 x 2500: hidden is limited to 1000 mm in width. Types that fit 9000 x 2500: none, split the opening', types).include?('chia thành nhiều ô nhỏ hơn.'))
check('refusals of blocks and fins name their own settings', L.refusal_in_vietnamese('glass_block 6000 x 6000 (glass_block): The opening 6000 x 6000 takes too many parts for one screen: use larger blocks (screen.block_mm) or split the opening', types).include?('Cỡ viên gạch') && L.refusal_in_vietnamese('x (lattice): The fins touch each other: use a wider spacing (screen.spacing_mm)', types).include?('Khoảng cách'))
check('the edge round whole blocks, in Vietnamese', L.note_in_vietnamese('W1: Whole blocks leave an edge of 55 mm at the sides and 9 mm above and below. An opening of 810 x 1210 mm fits without.') == 'W1: gạch nguyên viên còn viền trát 55 mm hai bên, 9 mm trên dưới; ô 810 x 1210 thì vừa khít.')
check('doors on a bare slab, in Vietnamese', L.note_in_vietnamese('1 doors stand on the slab, no floor finish runs through them. If one is laid later, call place_doors again.') == '1 cửa đang đứng trên sàn thô; lát sàn sau thì chọn cửa rồi bấm Áp lại để cửa đứng trên lớp lát.')
check('other notes of the server, in Vietnamese', L.note_in_vietnamese('W1: 2 leaves, one would be wider than 900 mm') == 'W1: chia 2 cánh, vì một cánh sẽ rộng hơn 900 mm.' && L.note_in_vietnamese('S1: Fins longer than 3000 mm: check the span or add a support behind them.').include?('độ võng') && L.note_in_vietnamese('new') == 'new')
check('the box of a roller door, in Vietnamese', L.note_in_vietnamese('D1: The box needs 350 mm above the opening and into the room: check the ceiling, beams and side walls there.') == 'D1: hộp cuốn cần 350 mm phía trên ô và vào trong phòng, nên kiểm trần, dầm và tường hai bên.')
check('other messages stay', L.refusal_in_vietnamese('No API token yet.', types) == 'No API token yet.')
check('an answer of the gateway is read from its last line', B.plan_answer({ text: "(node) warning\n{\"ok\":true,\"result\":{\"kind\":\"doors\"}}\n(node) late warning\n" }) == { 'kind' => 'doors' })
refused('its error is passed on', /No API token/) { B.plan_answer({ text: '{"ok":false,"error":"No API token yet."}' }) }
refused('silence is told as silence', /got no answer from it/) { B.plan_answer({ text: '' }) }
refused('other text is shown', /no usable answer: \[LOI\] boom/) { B.plan_answer({ text: "[LOI] boom\n" }) }
refused('a Node.js that does not start is told', /could not be started: nope/) { B.plan_answer({ text: '', error: 'nope' }) }
puts "#{$checks} checks passed"
