# Yes/No boxes, auto-approve and the request loop, without SketchUp: ruby tests/test_approvals.rb
# Runs the real main.rb request loop on real session files with a stand-in SketchUp.
require 'tmpdir'
require 'json'
MB_YESNO = 4
IDYES = 6
IDNO = 7
MF_ENABLED = 0
MF_GRAYED = 1
MF_CHECKED = 8
MF_UNCHECKED = 0
TB_NEVER_SHOWN = -1
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

Object.class_eval do
  def file_loaded?(_path); true; end
end
module UI
  class << self
    attr_accessor :boxes, :answer, :while_open, :picked
    def inputbox(*_args); picked; end

    def messagebox(text, _type = nil)
      (self.boxes ||= []) << text
      while_open&.call
      answer
    end
  end
end
module Sketchup
  class AppObserver; end
  class << self
    attr_accessor :active_model
    def require(_path); end

    def add_observer(_o); end
  end
end

Point = Struct.new(:x, :y, :z)
Box = Struct.new(:center)
Named = Struct.new(:name)
Tr = Struct.new(:to_a)
Edge = Struct.new(:length, :bounds)
Definition = Struct.new(:entities)
class Part
  attr_accessor :persistent_id, :name, :layer, :material, :transformation, :definition

  def initialize(id, edges = 12)
    @persistent_id = id
    @name = "part #{id}"
    @layer = Named.new('A-WALL')
    @transformation = Tr.new([1.0, 0.0, 0.0])
    @definition = Definition.new(Array.new(edges) { |i| Edge.new(i + 1.0, Box.new(Point.new(i, 0, 0))) })
  end

  def hidden?; false; end

  def locked?; false; end

  def valid?; true; end
end
class FakeModel
  attr_reader :parts

  def initialize; @parts = {}; end

  def path; ''; end

  def find_entity_by_persistent_id(id); parts[id]; end
end

DIR = File.expand_path('../ai_sketch_bridge', __dir__)
load File.join(DIR, 'receipts.rb')
load File.join(DIR, 'approvals.rb')
main = File.join(DIR, 'main.rb')
eval(File.read(main, encoding: 'UTF-8').sub(/^require 'sketchup.rb'\r?\n/, ''), TOPLEVEL_BINDING, main)

B = AISketchBridge
module AISketchBridge
  class << self
    attr_accessor :built
    def open_session(dir)
      @session = dir
      @heartbeat = File.join(dir, 'alive')
      File.write(@heartbeat, '')
    end

    def reload_if_updated!; end

    # Stands in for the drawing code; asking, approving and the deadline are the real ones.
    def dispatch_tool(model, request)
      case request['tool']
      when 'model_info'
        info = { 'title' => '', 'selected_count' => 0 }
        info['receipt'] = receipt_lookup(model, request['receipt_id']) if request['receipt_id']
        info
      when 'create_boxes'
        raise 'User declined in SketchUp.' unless confirm_edit("Create these boxes?\n\nA")

        check_deadline(request)
        self.built = built.to_i + 1
        id = 100 + built
        model.parts[id] = Part.new(id)
        { 'created' => [id.to_s] }
      when 'delete_entities'
        matched = request['target_ids'].map { |i| model.parts[i.to_i] }.compact
        raise 'User declined in SketchUp.' unless confirm_edit("Delete #{matched.size}?", always_ask: !run_made_all?(matched))

        check_deadline(request)
        matched.each { |e| model.parts.delete(e.persistent_id) }
        @run_parts&.forget(matched.map(&:persistent_id))
        { 'deleted_count' => matched.size }
      end
    end
  end
end

$serial = 0
def send_request(dir, tool, args = {}, seconds = 5)
  id = format('%032x', $serial += 1)
  File.write(File.join(dir, "#{id}.request"), JSON.generate({ 'tool' => tool, 'request_id' => id, 'deadline' => Time.now.to_f + seconds }.merge(args)))
  id
end

def reply(dir, id)
  path = File.join(dir, "#{id}.response")
  File.file?(path) ? JSON.parse(File.read(path)) : nil
end

Dir.mktmpdir do |dir|
  model = Sketchup.active_model = FakeModel.new
  B.open_session(dir)

  # A Yes that comes after the request's own deadline still runs the edit.
  UI.answer = IDYES
  UI.while_open = -> { sleep 0.4 }
  id = send_request(dir, 'create_boxes', {}, 0.2)
  B.poll
  check('late Yes builds the parts') { reply(dir, id)['ok'] && B.built == 1 }
  check('its receipt says committed') { B.receipt_lookup(model, id)['state'] == 'committed' }

  # A request that was already stale when SketchUp read it never opens a box.
  boxes = UI.boxes.size
  id = send_request(dir, 'create_boxes', {}, -1)
  B.poll
  check('a stale request is refused without a box') { reply(dir, id)['error'] =~ /expired/ && UI.boxes.size == boxes }

  # While the box is open, the timer still runs: clients learn why nothing happens.
  seen = {}
  UI.while_open = lambda do
    File.utime(Time.at(0), Time.at(0), File.join(dir, 'alive'))
    seen[:edit] = send_request(dir, 'create_boxes')
    seen[:info] = send_request(dir, 'model_info', { 'receipt_id' => seen[:asked] })
    B.poll
    seen[:beat] = File.mtime(File.join(dir, 'alive'))
  end
  seen[:asked] = format('%032x', $serial + 1)
  UI.answer = IDNO
  send_request(dir, 'create_boxes')
  B.poll
  check('another edit is refused and names the open box') { reply(dir, seen[:edit])['error'] =~ /waiting for the user.*Create these boxes.*not run/m }
  check('model_info answers and says waiting') { reply(dir, seen[:info])['result']['waiting_for_user'] =~ /does not expire/ }
  check('the receipt says waiting_for_user') { reply(dir, seen[:info])['result']['receipt']['state'] == 'waiting_for_user' }
  check('the bridge still looks alive') { Time.now - seen[:beat] < 5 }
  check('No cancels the edit') { reply(dir, seen[:asked])['error'] == 'User declined in SketchUp.' && B.built == 1 }
  UI.while_open = nil
  B.poll
  check('nothing sent meanwhile runs later') { B.built == 1 }

  # Auto-approve: the user picks how long; cancelling or No leaves it off.
  UI.picked = false
  B.toggle_auto_approve
  check('cancelled choice leaves it off') { !B.auto_approve? }
  UI.picked = ['8 hours']
  UI.answer = IDNO
  B.toggle_auto_approve
  check('No leaves it off') { !B.auto_approve? }
  UI.answer = IDYES
  B.toggle_auto_approve
  check('Yes turns it on for the time picked') { B.auto_approve? && B.instance_variable_get(:@auto_approve_until) - Time.now > 7 * 3600 }
  check('scripts run unasked at first') { B.auto_approve_ruby? }
  B.instance_variable_set(:@auto_approve_since, Time.now - 1801)
  check('scripts ask again after 30 minutes') { B.auto_approve? && !B.auto_approve_ruby? }

  # Deleting: the run's own untouched parts go without a box, everything else asks.
  ask = lambda do |ids|
    before = UI.boxes.size
    rid = send_request(dir, 'delete_entities', { 'target_ids' => ids })
    B.poll
    [UI.boxes.size - before, reply(dir, rid)]
  end
  build = lambda do
    rid = send_request(dir, 'create_boxes')
    B.poll
    reply(dir, rid)['result']['created'].first
  end
  UI.answer = IDNO
  a = build.call
  check('building asks nothing') { model.parts.key?(a.to_i) }
  asked, = ask.call([a])
  check('own untouched part is deleted without asking') { asked.zero? && !model.parts.key?(a.to_i) }

  asked, = ask.call(['101'])
  check('a part from before the run asks') { asked == 1 && model.parts.key?(101) }

  b = build.call
  asked, = ask.call([b, '101'])
  check('one foreign part in the list makes the whole delete ask') { asked == 1 && model.parts.key?(b.to_i) }

  { 'moved' => ->(p) { p.transformation = Tr.new([1.0, 0.0, 5.0]) },
    'painted' => ->(p) { p.material = Named.new('m_wood') },
    'renamed' => ->(p) { p.name = 'mine' },
    'drawn into' => ->(p) { p.definition.entities << Edge.new(99.0, Box.new(Point.new(9, 9, 9))) } }.each do |label, change|
    c = build.call
    change.call(model.parts[c.to_i])
    asked, = ask.call([c])
    check("part #{label} by the user asks") { asked == 1 && model.parts.key?(c.to_i) }
  end

  d = build.call
  kept = model.parts[d.to_i]
  ask.call([d])
  model.parts[d.to_i] = kept
  asked, = ask.call([d])
  check('a part brought back with Undo asks') { asked == 1 && model.parts.key?(d.to_i) }

  house = lambda do |id, parts|
    group = Part.new(id, 0)
    group.definition = Definition.new(parts)
    group
  end
  runs = B::RunParts.new
  wall = Part.new(9101)
  storey = house.call(9102, [wall])
  whole = house.call(9103, [storey])
  runs.record([wall])
  check('a group the run did not make asks, whatever is in it') { !runs.untouched?([whole]) }
  [storey, whole].each { |g| runs.record_container(g) }
  check('a house made by the run with only its own parts is its own') { runs.untouched?([whole]) }
  whole.transformation = Tr.new([1.0, 0.0, 7.0])
  check('a house the user moved asks') { !runs.untouched?([whole]) && runs.untouched?([storey]) }
  whole.transformation = Tr.new([1.0, 0.0, 0.0])
  storey.definition.entities << Part.new(9104)
  check('a part of the user inside it asks') { !runs.untouched?([whole]) }
  storey.definition.entities.pop
  whole.definition.entities << Edge.new(5.0, Box.new(Point.new(0, 0, 0)))
  check('a line drawn loose in the house asks') { !runs.untouched?([whole]) }
  whole.definition.entities.pop
  runs.forget([9101])
  check('so does a part brought back with Undo') { !runs.untouched?([whole]) }

  heavy = Part.new(9000, B::RunParts::MAX_PIECES + 1)
  runs = B::RunParts.new
  runs.record([heavy])
  check('a very heavy part is not remembered') { runs.size.zero? && !runs.untouched?([heavy]) }
  check('an empty list is never "all mine"') { !runs.untouched?([]) }

  e = build.call
  B.bump_model_epoch
  check('opening another file ends the run') { !B.auto_approve? }
  asked, = ask.call([e])
  check('and its parts ask again') { asked == 1 }
end
puts "#{$checks} checks passed"
