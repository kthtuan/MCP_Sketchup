# Pure geometry checks, no SketchUp needed: ruby tests/test_curves.rb
module AISketchBridge; end
load File.expand_path('../ai_sketch_bridge/curves.rb', __dir__)
load File.expand_path('../ai_sketch_bridge/extrusions.rb', __dir__)

B = AISketchBridge unless defined?(B)
def check(label, ok)
  raise "FAILED: #{label}" unless ok
end

def refused?
  yield
  false
rescue ArgumentError, RuntimeError
  true
end

# Arch 4200 wide, rise 430: radius and chord error.
radius = 4200.0**2 / (8 * 430) + 215
points, turn = B.expand_bulges([[4200, 0, 430 / 2100.0], [0, 0]], closed: false, tolerance: 0.5)
centre = [2100, 430 - radius]
check('points lie on the arc', points.all? { |x, y| (Math.hypot(x - centre[0], y - centre[1]) - radius).abs < 1e-6 })
check('crown is exact', points.any? { |x, y| (x - 2100).abs < 1e-6 && (y - 430).abs < 1e-6 })
errors = points.each_cons(2).map { |a, b| radius - Math.hypot((a[0] + b[0]) / 2 - centre[0], (a[1] + b[1]) / 2 - centre[1]) }
check('chord error within 0.5 mm', errors.max <= 0.5)
check('facet turn reported', turn > 0 && turn <= B::MAX_FACET_TURN + 1e-9)

# Two bulged points make a circle; straight input is unchanged.
circle, = B.curved_outline([[0, 0, 1], [100, 0, 1]], 0.5)
check('circle', circle.all? { |x, y| (Math.hypot(x - 50, y) - 50).abs < 1e-6 })
check('straight outline unchanged', B.curved_outline([[0, 0], [10, 0], [10, 10]], 0.5) == [[[0.0, 0.0], [10.0, 0.0], [10.0, 10.0]], 0.0, [false, false, false]])

# Only points made by an arc are marked for smoothing. A shallow drawn corner (5 degrees) stays hard.
pts, _, arc = B.expand_bulges([[0, 0], [1000, 0], [2000, 87.5], [2000, 1000, 0.2], [0, 1000]], closed: true, tolerance: 0.5)
check('arc flags match points', arc.size == pts.size)
check('shallow drawn corner not marked', arc[0..2] == [false, false, false])
check('arc facets marked', arc[4..-2].all? && arc.size > 6)
check('arc ends that make corners stay hard', !arc[3] && !arc[-1])
check('closing arc: corner at the first point stays hard', !B.expand_bulges([[0, 0], [100, 0], [100, 100, 0.3]], closed: true, tolerance: 0.5)[2][0])

# Tangent arc (a rounded corner) smooths into both straights; a 5 degree kink at the arc end stays hard.
r = 200.0
b90 = Math.tan(Math::PI / 8)
pts, _, arc = B.expand_bulges([[0, 0], [1000 - r, 0, b90], [1000, r], [1000, 1000], [0, 1000]], closed: true, tolerance: 0.5)
i_start = pts.index([1000 - r, 0.0])
i_end = pts.index { |x, y| (x - 1000).abs < 1e-9 && (y - r).abs < 1e-9 }
check('tangent arc start smooth', arc[i_start])
check('tangent arc end smooth', arc[i_end])
kink = 5 * Math::PI / 180
pts, _, arc = B.expand_bulges([[0, 0], [1000 - r, 0, Math.tan((Math::PI / 2 - kink) / 4)], [1000, r], [1000, 1000], [0, 1000]], closed: true, tolerance: 0.5)
check('2.5 degree kink at arc start stays hard', !arc[pts.index([1000 - r, 0.0])])
# Open path: arc at the start of the path keeps its free end marked.
check('open path free end', B.expand_bulges([[0, 0, 0.3], [100, 0], [200, 0]], closed: false, tolerance: 0.5)[2][0])
# Two arcs meeting tangentially (S curve) smooth through; meeting at a corner do not.
s_pts, _, s_arc = B.expand_bulges([[0, 0, 0.4], [100, 0, -0.4], [200, 0]], closed: false, tolerance: 0.5)
check('S curve joint smooth', s_arc[s_pts.index([100.0, 0.0])])
c_pts, _, c_arc = B.expand_bulges([[0, 0, 0.4], [100, 0, 0.4], [200, 0]], closed: false, tolerance: 0.5)
check('scalloped joint hard', !c_arc[c_pts.index([100.0, 0.0])])

square = [[0, 0], [100, 0], [100, 100], [0, 100]]
check('good hole', !refused? { B.validate_holes(square, [[[10, 10], [20, 10], [20, 20]]]) })
check('hole outside', refused? { B.validate_holes(square, [[[90, 10], [120, 10], [90, 20]]]) })
check('hole in hole', refused? { B.validate_holes(square, [[[10, 10], [90, 10], [90, 90], [10, 90]], [[20, 20], [30, 20], [30, 30]]]) })
check('bad bulge', refused? { B.expand_bulges([[0, 0, 2], [1, 0]], closed: true, tolerance: 0.5) })
check('bad tolerance', refused? { B.validate_curve_tolerance(0) })

# A 90 degree left turn: offset to the right gives a true outside mitre.
check('mitre', B.offset_path([[0, 0], [2000, 0], [2000, 2000]], false, 200)
  .zip([[0, -200], [2200, -200], [2200, 2000]]).all? { |a, b| Math.hypot(a[0] - b[0], a[1] - b[1]) < 1e-6 })
puts 'curve checks passed'
