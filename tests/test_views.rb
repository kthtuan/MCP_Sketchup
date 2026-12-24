# Checking the views of capture_view, without SketchUp: ruby tests/test_views.rb
module AISketchBridge
  def self.triple(value, positive:)
    raise ArgumentError, 'three numbers' unless value.is_a?(Array) && value.size == 3 && value.all?(Numeric)

    value
  end
end
require_relative '../ai_sketch_bridge/views'
B = AISketchBridge
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, item, match)
  B.view_spec(item, 0)
  raise "FAILED (no error): #{label}"
rescue ArgumentError => e
  raise "FAILED (#{e.message}): #{label}" unless e.message =~ match

  $checks += 1
  puts "ok - #{label}"
end

B::VIEW_PRESETS.each_key { |k| check("preset #{k}") { s = B.view_spec({ 'preset' => k }, 0); s[:name] == k && s[:eye].nil? } }
check('straight views have no perspective') { %w[front back left right top].none? { |k| B.view_spec({ 'preset' => k }, 0)[:perspective] } }
check('corner views have perspective') { B.view_spec({ 'preset' => 'front_left' }, 0)[:perspective] }
check('front stands at -Y') { B.view_spec({ 'preset' => 'front' }, 0)[:direction] == [0, -1, 0] }
check('looking straight down keeps +Y up') { B.view_spec({ 'preset' => 'top' }, 0)[:up] == [0, 1, 0] }
own = B.view_spec({ 'eye_mm' => [0, 0, 9000], 'target_mm' => [0, 0, 0], 'hide_tags' => ['A-WALL'] }, 2)
check('own camera') { own[:name] == 'view3' && own[:up] == [0, 1, 0] && own[:perspective] && own[:hide] == ['A-WALL'] }
refused('unknown preset', { 'preset' => 'north' }, /preset must be/)
refused('nothing given', {}, /needs a preset, or eye_mm/)
refused('eye without target', { 'eye_mm' => [0, 0, 0] }, /needs a preset, or eye_mm/)
refused('preset and eye', { 'preset' => 'top', 'eye_mm' => [0, 0, 0], 'target_mm' => [1, 1, 1] }, /needs a preset, or eye_mm/)
refused('eye on the target', { 'eye_mm' => [0, 0, 0], 'target_mm' => [0, 0, 0] }, /at least 1 mm/)
refused('name used as a path', { 'preset' => 'top', 'name' => '../x' }, /View name/)
refused('unknown key', { 'preset' => 'top', 'zoom' => 1 }, /Unknown key/)
puts "#{$checks} checks passed"
