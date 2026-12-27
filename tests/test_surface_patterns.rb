# Tile, brick, stone, wood and roof pictures, without SketchUp: ruby tests/test_surface_patterns.rb
require 'zlib'
require_relative '../ai_sketch_bridge/surface_patterns'
P = AISketchBridge::SurfacePattern
$checks = 0
def check(label, got = nil)
  raise "FAILED: #{label} #{got}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def refused(label, match, given)
  P.spec(given)
  raise "FAILED: #{label} was accepted"
rescue ArgumentError => e
  check(label, e.message) { e.message.match?(match) }
end

flat = P.spec({ 'kind' => 'tile', 'size_mm' => [300, 600], 'joint_mm' => 20 }, [200, 200, 200])
check('one repeat covers whole tiles with their joints', P.repeat_mm(flat)) { P.count(flat) == [6, 4] && P.repeat_mm(flat) == [1920, 2480] }
rows = P.pixels(flat)
wide, high = rows[0].size / 3, rows.size
check('the picture has the shape of the repeat', [wide, high]) { (wide / high.to_f - 1920 / 2480.0).abs < 0.01 && high <= 1010 && rows.all? { |r| r.size == wide * 3 } }
# Joints along the bottom row of tiles: a run of dark pixels at the start of every tile.
mid = rows[high - high / 8]
starts = (0...wide).select { |x| mid[x * 3] < 130 && mid[(x - 1) % wide * 3] >= 130 }
check('a joint every 320 mm', starts) { starts.size == 6 && starts.each_cons(2).all? { |a, b| ((b - a) * 1920.0 / wide - 320).abs < 8 } }
check('the pattern starts with a joint at the lower left corner') { starts[0].zero? && rows[-1].each_slice(3).all? { |r, _, _| r < 130 } }
brick = P.pixels(P.spec({ 'kind' => 'brick' }))
lines = [brick.size - 1 - brick.size / 24, brick.size - 1 - brick.size / 24 - brick.size / 12]
at = lines.map { |y| (0...brick[0].size / 3).select { |x| brick[y][x * 3 + 2] > 140 } }
check('bricks lie half over each other') { (at[0] & at[1]).empty? && at.all?(&:any?) }
board = P.spec({ 'kind' => 'wood', 'turn' => true })
check('boards can run the other way') { P.repeat_mm(board) == P.repeat_mm(P.spec({ 'kind' => 'wood' })).reverse && P.send(:turned, [[1, 1, 1, 2, 2, 2], [3, 3, 3, 4, 4, 4]]) == [[3, 3, 3, 1, 1, 1], [4, 4, 4, 2, 2, 2]] }
check('drawn the same every time') { P.pixels(flat) == rows }
t = Time.now
P.pixels(P.spec({ 'kind' => 'stone' }))
check('drawn in good time', Time.now - t) { Time.now - t < 8 }
refused('an unknown kind', /one of tile, brick/, { 'kind' => 'gold' })
refused('a joint wider than the piece', /joint_mm/, { 'kind' => 'tile', 'size_mm' => [20, 20], 'joint_mm' => 25 })
refused('an unknown key', /unknown key gap/, { 'kind' => 'tile', 'gap' => 2 })
puts "surface patterns: #{$checks} checks passed"
