# The plugin's calls to the Node gateway, no SketchUp needed: ruby tests/test_gateway_call.rb
# SketchUp on Windows can lose everything Node prints, so the answer must also come back by file.
module AISketchBridge; end
load File.expand_path('../ai_sketch_bridge/gateway_call.rb', __dir__)

B = AISketchBridge
def check(label, ok)
  raise "FAILED: #{label}" unless ok
end

def with_node_output(change)
  real = Open3.method(:capture2e)
  Open3.define_singleton_method(:capture2e) { |*args, **opts| change.call(*real.call(*args, **opts)) }
  yield
ensure
  Open3.define_singleton_method(:capture2e, real)
end

ENV['AI_SKETCH_OFFLINE_ONLY'] = '1' # no token, no network
gateway = ['node', File.expand_path('../node/bin/ai-sketch-bridge.mjs', __dir__)]
left_over = -> { Dir.glob(File.join(Dir.tmpdir, 'asb_*_{in,out}.json')) }
before = left_over.call

hint = B.gateway_call(gateway, ['--token-hint'])
check('a normal answer', hint == { ok: true, text: "(not set)\n", error: nil })

lost = ->(_out, _status) { ['', nil] }
with_node_output(lost) do
  check('an answer lost on the way is read from the file', B.gateway_call(gateway, ['--token-hint']) == hint)
  plan = B.gateway_call(gateway, ['--plan', 'plan_doors'], input: '{"cửa":1}')
  check('so is a planning answer', plan[:ok] && plan[:text].include?('No API token yet'))
  bad = B.gateway_call(gateway, ['--plan', 'plan_doors'], input: '{broken')
  check('and one about a bad request', bad[:text].include?('"ok":false'))
  wrong = B.gateway_call(gateway, ['--nonsense'])
  check('a failed command is a failure, with its message', !wrong[:ok] && wrong[:text].include?('[LOI] Unknown option: --nonsense'))
end

# SketchUp may even hear that Node is done while it is still working.
Open3.singleton_class.send(:alias_method, :whole_capture2e, :capture2e)
early = nil
Open3.define_singleton_method(:capture2e) do |*args, **_opts|
  early = Process.spawn(*args, in: File::NULL, out: File::NULL, err: File::NULL)
  ['', nil]
end
late = B.gateway_call(gateway, ['--plan', 'plan_doors'], input: '{}')
Process.wait(early)
check('an answer that comes late is waited for', late[:ok] && late[:text].include?('No API token yet'))
Open3.define_singleton_method(:capture2e) { |*args, **opts| whole_capture2e(*args, **opts) }

seen = nil
real = Open3.method(:capture2e)
Open3.define_singleton_method(:capture2e) { |*args, **opts| (seen = [args, opts]) && ['', nil] }
B.define_singleton_method(:wait_for_gateway_answer) { |_path, _seconds| nil }
B.gateway_call(gateway, ['--set-token'], secret: "kts_secret\n")
check('a secret goes in through stdin', seen[1][:stdin_data] == "kts_secret\n")
check('and never through the command line or a file', !seen[0].join(' ').include?('kts_secret') && !seen[0].include?('--in-file'))
silent = B.gateway_call(['Bridge.exe'], ['--check'])
check('Bridge.exe gets no option it does not know', seen[0] == ['Bridge.exe', '--check'])
check('silence is not success', silent == { ok: false, text: '', error: nil })
Open3.define_singleton_method(:capture2e, real)

check('a program that is not there', B.gateway_call(['no-such-node-here', 'x.mjs'], ['--check'])[:error].to_s != '')
check('no file is left behind', left_over.call == before)
puts 'gateway call: OK'
