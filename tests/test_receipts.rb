# Write receipts, without SketchUp: ruby tests/test_receipts.rb
require 'tmpdir'
require_relative '../ai_sketch_bridge/receipts'

R = AISketchBridge::Receipts
$checks = 0

def check(label)
  raise "FAILED: #{label}" unless yield

  $checks += 1
  puts "ok - #{label}"
end

def raises(label, kind = StandardError, match = nil)
  yield
  raise "FAILED (no error): #{label}"
rescue kind => e
  raise "FAILED (wrong message '#{e.message}'): #{label}" if match && e.message !~ match

  $checks += 1
  puts "ok - #{label}"
end

ID1 = 'a' * 32
ID2 = 'b' * 32
ID3 = '0123456789abcdef0123456789abcdef'

Dir.mktmpdir do |dir|
  path = File.join(dir, R::FILE_NAME)
  t = Time.utc(2026, 12, 23, 10, 0, 0)
  clock = -> { t }
  j = R::Journal.new(path, clock: clock)
  req = { 'tool' => 'create_boxes', 'model_token' => 'x:1', 'deadline' => 1.0, 'request_id' => ID1,
          'boxes' => [{ 'name' => 'A', 'origin_mm' => [0, 0, 0], 'size_mm' => [1, 1, 1] }] }

  check('ids: valid and invalid') { R.valid_id?(ID3) && !R.valid_id?('A' * 32) && !R.valid_id?('a' * 31) && !R.valid_id?(nil) }
  check('only edits are journalled') { R.edit_tool?('create_boxes') && R.edit_tool?('save_project') && !R.edit_tool?('model_info') && !R.edit_tool?('check_model') }
  check('request hash ignores deadline, request_id and key order') do
    other = { 'boxes' => req['boxes'], 'request_id' => ID2, 'deadline' => 99.0, 'model_token' => 'x:1', 'tool' => 'create_boxes' }
    R.request_hash(req) == R.request_hash(other)
  end
  check('request hash changes with the arguments') do
    R.request_hash(req) != R.request_hash(req.merge('boxes' => [{ 'name' => 'B' }]))
  end
  check('created ids from typical results') do
    R.created_ids({ 'created' => %w[11 12], 'parent_path' => nil }) == %w[11 12] &&
      R.created_ids({ 'created' => [{ 'id' => '21', 'name' => 'x' }, { 'id' => '22' }] }) == %w[21 22] &&
      R.created_ids({ 'results' => [{ 'id' => '31', 'is_solid' => true }] }) == %w[31] &&
      R.created_ids({ 'revision' => 3 }) == []
  end

  # Good: first run builds, records started then committed.
  built = 0
  seen_started = nil
  out = j.run(ID1, 'create_boxes', req, 'x:1') do
    seen_started = j.lookup(ID1)['state']
    built += 1
    t += 2.5
    { 'created' => %w[101 102] }
  end
  rec = j.lookup(ID1)
  check('receipt is "started" while the edit runs') { seen_started == 'started' }
  check('first run builds and returns the result') { built == 1 && out == { 'created' => %w[101 102] } }
  check('receipt committed with created ids and time') do
    rec['state'] == 'committed' && rec['created_ids'] == %w[101 102] && rec['seconds'] == 2.5 &&
      rec['tool'] == 'create_boxes' && rec['started_at'] == '2026-12-23T10:00:00.000Z' && rec['model_token'] == 'x:1'
  end

  # Same id again: old receipt, nothing built.
  again = j.run(ID1, 'create_boxes', req.merge('deadline' => 5.0), 'x:1') { built += 1; {} }
  check('same id again builds nothing') { built == 1 }
  check('same id again returns the old receipt') { again['replayed'] == true && again['receipt']['created_ids'] == %w[101 102] && again['note'] =~ /already ran/ }
  raises('same id with a different request is refused', R::Error, /already used/) do
    j.run(ID1, 'create_boxes', req.merge('boxes' => [{ 'name' => 'Other' }]), 'x:1') { built += 1 }
  end
  check('refused request built nothing') { built == 1 }

  # Bad: an edit that fails is recorded as rolled back, and its error re-raised.
  raises('failing edit raises its own error', RuntimeError, /User declined/) do
    j.run(ID2, 'delete_entities', { 'tool' => 'delete_entities', 'target_ids' => ['5'] }, 'x:1') { raise 'User declined in SketchUp.' }
  end
  rb = j.lookup(ID2)
  check('failed edit recorded as rolled_back with the error') { rb['state'] == 'rolled_back' && rb['error'] =~ /User declined/ && rb['created_ids'] == [] }
  replay = j.run(ID2, 'delete_entities', { 'tool' => 'delete_entities', 'target_ids' => ['5'] }, 'x:1') { built += 1 }
  check('rolled-back id sent again does not run') { built == 1 && replay['note'] =~ /undone/ }

  # An edit that never reported an end (SketchUp stopped mid-way).
  list = j.entries
  list << { 'id' => ID3, 'tool' => 'create_mesh', 'request_sha256' => R.request_hash({ 'tool' => 'create_mesh' }),
            'state' => 'started', 'created_ids' => [] }
  File.write(path, JSON.generate(list))
  stuck = j.run(ID3, 'create_mesh', { 'tool' => 'create_mesh' }, 'x:1') { built += 1 }
  check('started-but-unfinished id does not run again') { built == 1 && stuck['note'] =~ /inspect the model/ }

  check('lookup of an unknown id gives nil') { j.lookup('c' * 32).nil? }
  raises('lookup refuses a malformed id', ArgumentError) { j.lookup('../../etc') }
  raises('run refuses a malformed id', ArgumentError) { j.run('xyz', 'create_boxes', req, 'x:1') { built += 1 } }
  check('malformed id built nothing') { built == 1 }

  # Journal keeps the newest entries only.
  250.times do |i|
    id = format('%032x', i + 1000)
    j.run(id, 'create_boxes', { 'tool' => 'create_boxes', 'n' => i }, 'x:1') { { 'created' => [i.to_s] } }
  end
  check("journal capped at #{R::MAX_ENTRIES} entries") { j.entries.size == R::MAX_ENTRIES }
  check('oldest entries dropped, newest kept') { j.lookup(ID1).nil? && j.lookup(format('%032x', 1249))['created_ids'] == ['249'] }

  File.write(path, '{not json')
  check('damaged journal reads as empty instead of failing') { j.entries == [] && j.lookup(ID1).nil? }

  gone = R::Journal.new(File.join(dir, 'missing', R::FILE_NAME), clock: clock)
  r = gone.run(ID1, 'create_boxes', req, 'x:1') { { 'created' => ['1'] } }
  check('journal without its folder still runs the edit') { r == { 'created' => ['1'] } }
end

puts "receipts: OK (#{$checks} checks)"
