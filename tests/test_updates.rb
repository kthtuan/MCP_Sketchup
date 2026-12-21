# Update check helpers, no SketchUp needed: ruby tests/test_updates.rb
module AISketchBridge; end
load File.expand_path('../ai_sketch_bridge/updates.rb', __dir__)

B = AISketchBridge unless defined?(B)
def check(label, ok)
  raise "FAILED: #{label}" unless ok
end

check('parse tag', B.parse_version('v1.5.1') == [1, 5, 1])
check('parse plain', B.parse_version('1.10.0') == [1, 10, 0])
check('reject junk', B.parse_version('latest').nil? && B.parse_version('v1.5').nil? && B.parse_version(nil).nil?)
check('newer patch', B.newer_version?('v1.5.1', '1.5.0'))
check('numeric, not text, order', B.newer_version?('v1.10.0', '1.9.9'))
check('same is not newer', !B.newer_version?('v1.5.1', '1.5.1'))
check('older is not newer', !B.newer_version?('v1.4.0', '1.5.1'))
check('junk is not newer', !B.newer_version?('nightly', '1.5.1'))

now = Time.at(1_800_000_000)
check('never checked', B.update_check_due?(0, now))
check('checked an hour ago', !B.update_check_due?(now.to_i - 3600, now))
check('checked a day ago', B.update_check_due?(now.to_i - 86_400, now))
check('clock moved back', B.update_check_due?(now.to_i + 3600, now))

loader = File.read(File.expand_path('../ai_sketch_bridge.rb', __dir__))
check('loader version readable', loader[/extension\.version = '([0-9.]+)'/, 1] =~ /\A\d+\.\d+\.\d+\z/)
puts 'updates: OK'
