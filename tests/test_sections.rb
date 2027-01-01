# Plain-Ruby checks for the parts of sections.rb that need no SketchUp: outline bands, detail crops
# and print-scale settings.
require 'json'
module AISketchBridge
  ROOT = __dir__ unless const_defined?(:ROOT)
end
load File.expand_path('../ai_sketch_bridge/sections.rb', __dir__)

B = AISketchBridge
$failed = 0
def check(name, ok, detail = nil)
  puts "#{ok ? 'ok  ' : 'FAIL'} #{name}#{detail && !ok ? " (#{detail})" : ''}"
  $failed += 1 unless ok
end
def raises?
  yield
  false
rescue ArgumentError
  true
end
area = ->(tris) { tris.sum { |t| B.loop_area(t).abs } }

square = [[0, 0], [100, 0], [100, 100], [0, 100]]
band = B.outline_band(square, 10)
check('square: the band covers 100² − 80²', (area.(band) - 3600).abs < 1e-6, area.(band))
check('square: the band stays inside', band.flatten(1).all? { |x, y| x.between?(0, 100) && y.between?(0, 100) })
mid_point = [[0, 0], [50, 0], [100, 0], [100, 100], [0, 100]]
check('a point in the middle of a side changes nothing', (area.(B.outline_band(mid_point, 10)) - 3600).abs < 1e-6)
check('a width that changes along a side steps', (area.(B.outline_band(mid_point, [5, 10, 10, 10, 10])) - 3400).abs < 1e-6)
hole = square.reverse
check('hole: the band lies outside the hole', (area.(B.outline_band(hole, 10)) - 4400).abs < 1e-6)
check('a side shared with the same material gets no band', B.outline_band(square, [10, 0, 10, 10]).size == 6)
check('its neighbours run straight up to it', B.outline_band(square, [10, 0, 10, 10]).flatten(1).include?([100.0, 10.0]))
ell = [[0, 0], [100, 0], [100, 50], [50, 50], [50, 100], [0, 100]]
check('L shape: inner corner is filled', (area.(B.outline_band(ell, 10)) - 3600).abs < 1e-6, area.(B.outline_band(ell, 10)))
spike = B.outline_band([[0, 0], [1000, 0], [0, 1]], 10)
check('sharp corner: the mitre is limited', spike.flatten(1).all? { |x, y| x.abs <= 1015 && y.abs <= 15 })

crop = B.section_crop([[3000, 2000], [1000, 0]], [0, 0, 0], [1, 0, 0], [0, 0, 1])
check('crop: corners in any order', crop['min'] == [1000.0, 0.0] && crop['max'] == [3000.0, 2000.0])
mm = ->(*p) { p.map { |n| n / 25.4 } }
check('crop: a part inside is kept', B.crop_touches?(crop, [mm.(1500, 0, 100), mm.(1600, 0, 200)]))
check('crop: a part across the whole area is kept', B.crop_touches?(crop, [mm.(-9000, 0, -9000), mm.(9000, 0, 9000)]))
check('crop: a part above it is left out', !B.crop_touches?(crop, [mm.(1500, 0, 2100), mm.(1600, 0, 2300)]))
check('crop: too small is refused', raises? { B.section_crop([[0, 0], [5, 500]], [0, 0, 0], [1, 0, 0], [0, 0, 1]) })

check('no scale: no outline', B.section_pen({}) == { scale: nil, pen: 0.0 })
check('scale alone uses the default pen', B.section_pen({ 'scale' => 75 }) == { scale: 75.0, pen: B::CUT_LINE_MM })
check('cut_line_mm 0 turns the outline off', B.section_pen({ 'scale' => 75, 'cut_line_mm' => 0 })[:pen].zero?)
check('cut_line_mm without scale is refused', raises? { B.section_pen({ 'cut_line_mm' => 0.3 }) })
check('scale out of range is refused', raises? { B.section_pen({ 'scale' => 0 }) })

# A crop turned about its middle: same middle, same size, axes turned.
module Geom; Vector3d = Struct.new(:x, :y, :z) unless const_defined?(:Vector3d); end
turned = B.section_crop([[1000, 2000], [5000, 4000]], [0, 0, 0], [1, 0, 0], [0, 1, 0], 30)
mid = (0..1).map { |i| (turned['min'][i] + turned['max'][i]) / 2.0 }
back = (0..1).map { |i| turned['across'][i] * mid[0] + turned['up'][i] * mid[1] }
check('a turned crop keeps its middle', back.zip([3000, 3000]).all? { |a, b| (a - b).abs < 0.01 }, back)
check('a turned crop keeps its size', (0..1).map { |i| (turned['max'][i] - turned['min'][i]).round(2) } == [4000.0, 2000.0], turned)
check('a turned crop stands on axes 30 degrees round', (turned['across'][1] - 0.5).abs < 1e-9 && (turned['up'][0] + 0.5).abs < 1e-9, turned)
check('turning needs a crop', raises? { B.section_crop(nil, [0, 0, 0], [1, 0, 0], [0, 1, 0], 30) })

# A circle of 24 pieces whose ends miss each other by 0.05 mm, with slivers between them.
spot = ->(i, off) { t = i * Math::PI / 12; [25 * Math.cos(t) + off, 25 * Math.sin(t), 1200.0] }
ring = (0...24).flat_map { |i| [[spot.(i, 0.05), spot.(i + 1, 0.0)], [spot.(i + 1, 0.0), spot.(i + 1, 0.05)]] }
whole = B.weld_segments(ring, 0.2)
check('short pieces of a round cut close to one loop', whole.size == 24 && whole.flatten(1).tally.values.uniq == [2], whole.size)
abort("#{$failed} failed") if $failed.positive?
puts 'All section checks passed.'
