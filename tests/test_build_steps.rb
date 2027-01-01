# Steps of a building site, without SketchUp: ruby tests/test_build_steps.rb
require_relative '../ai_sketch_bridge/build_steps'
B = AISketchBridge::BuildSteps
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
end

def row(kind, storey, low) = { kind: kind, storey: storey && "LVL-#{storey}", title: storey, low: low }

house = [row('S-BLINDING', 'MONG', -1600), row('S-FOOTING', 'MONG', -1500), row('S-GROUND-BEAM', 'MONG', -900), row('A-PLINTH', 'MONG', -300),
         row('S-SLAB', '02', 3500), row('S-COLUMN', '02', 3600), row('S-COLUMN', '01', -50), row('S-SLAB', '01', -150), row('S-BEAM', '01', 3200),
         row('A-WALL', '01', 0), row('A-WALL', '02', 3600), row('S-LINTEL', '01', 2200), row('A-FINISH-FLOOR', '01', -50), row('A-DOOR', '01', 0), row('A-RAILING', '02', 3600), row('I-SANITARY', '01', 0)]
plan = B.plan(house)
steps = plan[:steps]

check('the order of the site') do
  steps.map { |s| s[:name] } == ['TC 01 Bê tông lót', 'TC 02 Móng', 'TC 03 Dầm móng', 'TC 04 Xây chân tường', 'TC 05 Khung 01', 'TC 06 Khung 02', 'TC 07 Xây tường, lanh tô', 'TC 08 Lát sàn', 'TC 09 Cửa', 'TC 10 Lan can', 'TC 11 Thiết bị, đồ đạc']
end
check('a step keeps all before it') { steps.each_cons(2).all? { |a, b| (a[:kinds] - b[:kinds]).empty? && (a[:storeys] - b[:storeys]).empty? } }
check('the frame grows storey by storey') { steps[4][:storeys] == %w[LVL-MONG LVL-01] && steps[5][:storeys].size == 3 && steps[4][:kinds].include?('S-SLAB') && !steps[5][:kinds].include?('A-WALL') }
check('under the ground only the storey that holds it') { steps[1][:storeys] == ['LVL-MONG'] && steps[1][:kinds] == %w[S-BLINDING S-FOOTING] }
check('the last step shows everything') { (house.map { |r| r[:kind] }.uniq - steps.last[:kinds]).empty? }
check('one scene for a sort of part') { plan[:parts].map { |p| p[:name] } == ['BP Móng', 'BP Cột, dầm', 'BP Sàn', 'BP Tường xây', 'BP Cầu thang', 'BP Lớp hoàn thiện', 'BP Cửa'] && plan[:parts][2][:kinds] == ['S-SLAB'] }

check('without storeys the frame is one step') { B.plan([row('S-COLUMN', nil, 0), row('A-WALL', nil, 0)])[:steps].map { |s| s[:name] } == ['TC 01 Khung', 'TC 02 Xây tường, lanh tô'] }
check('a sort nobody knows comes last and is not lost') { B.plan([row('A-WALL', '01', 0), row('A-PLANTER', '01', 0)])[:steps].last[:kinds].include?('A-PLANTER') }
check('a slab in the storey of the foundation has its step') { B.plan([row('S-FOOTING', 'MONG', -1500), row('S-SLAB', 'MONG', -150), row('S-COLUMN', '01', 0)])[:steps].map { |s| s[:name] } == ['TC 01 Móng', 'TC 02 Khung MONG', 'TC 03 Khung 01'] }
check('sorts of parts and nothing else') { %w[A-WALL S-GROUND-BEAM I-SANITARY].all? { |n| n.match?(B::KIND) } && %w[LVL-01 m_brick#1 W1 A-wall SITE].none? { |n| n.match?(B::KIND) } }
check('necks in the storey of the foundation') { B.plan([row('S-FOOTING', 'MONG', -1500), row('S-COLUMN', 'MONG', -900), row('S-COLUMN', '01', 0)])[:steps].map { |s| s[:name] } == ['TC 01 Móng', 'TC 02 Cổ cột', 'TC 03 Khung 01'] }
check('names fit a scene tab') { B.plan([row('S-SLAB', 'X' * 80, 0)])[:steps].first[:name].size <= 50 }

# SketchUp 2025 cannot save a file over when no scene uses the style it started with.
require_relative '../ai_sketch_bridge/sections'
Look = Struct.new(:name)
Scene = Struct.new(:name, :style)
class Looks < Array
  attr_accessor :selected_style

  def [](key) = key.is_a?(String) ? find { |s| s.name == key } : super
end
class Scenes < Looks
  attr_accessor :looks

  def add(name) = push(Scene.new(name, looks.selected_style))
end
class Paper
  attr_reader :styles, :pages

  def initialize(names, now)
    @styles = Looks.new(names.map { |n| Look.new(n) })
    @styles.selected_style = @styles[now]
    @pages = Scenes.new
    @pages.looks = @styles
    @notes = {}
  end

  def get_attribute(_, key) = @notes[key]
  def set_attribute(_, key, value) = @notes[key] = value
end
file = Paper.new(['Plain'], 'Plain')
check('a scene holds the first style') { AISketchBridge.keep_first_style(file) == 'Ban đầu' && file.pages.map { |p| p.style.name } == ['Plain'] }
check('once is enough') { AISketchBridge.keep_first_style(file).nil? && file.pages.size == 1 }
file.styles << Look.new('Section Hatch TC')
file.styles.selected_style = file.styles.last
file.pages.clear
check('made again when somebody deleted it, and the look on screen stays') { AISketchBridge.keep_first_style(file) && file.pages[0].style.name == 'Plain' && file.styles.selected_style.name == 'Section Hatch TC' }
older = Paper.new(['Plain', 'Section Hatch'], 'Section Hatch')
check('a file made before this is mended too') { AISketchBridge.keep_first_style(older) && older.pages[0].style.name == 'Plain' }
puts "build steps: #{$checks} checks passed"
