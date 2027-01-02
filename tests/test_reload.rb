# Reloading the plugin files over a running copy (Reload bridge, or a new version installed
# while SketchUp is open) must take the new values of every table and limit, without
# "already initialized constant" warnings: ruby tests/test_reload.rb
$stderr.sync = true
module AISketchBridge; end
ROOT_DIR = File.expand_path('../ai_sketch_bridge', __dir__)

def check(label, ok)
  raise "FAILED: #{label}" unless ok

  puts "ok   #{label}"
end

# Only the two folder names that every file shares may keep "unless defined?".
allowed = /\A\s*(ROOT|EXTENSION_ROOT) = .* unless defined\?\((ROOT|EXTENSION_ROOT)\)\s*\z/
offenders = Dir.glob(File.join(ROOT_DIR, '*.rb')).flat_map do |path|
  File.readlines(path, encoding: 'UTF-8').each_with_index.filter_map do |line, i|
    next unless line =~ /unless defined\?\(([A-Z][A-Z0-9_]*)\)/
    next if line =~ allowed

    "#{File.basename(path)}:#{i + 1}"
  end
end
check("no table or limit is skipped on reload (#{offenders.join(', ')})", offenders.empty?)

# Files that load without SketchUp: load each twice, with a changed value in between.
require 'stringio'
%w[tag_names hatch_tags joint_checks receipts approvals wall_openings bent_walls door_library company_doors door_samples door_reader door_units fit_parts structure_fit create_walls plan_check finishes seams scene_set build_steps surface_patterns object_library plan_notes plan_edit plan2d plan_sync plan_links plan_lines plan_look views drawing plan_reader sheet_plans underlay].each do |name|
  path = File.join(ROOT_DIR, "#{name}.rb")
  load path
  old_stderr = $stderr
  $stderr = StringIO.new
  begin
    $VERBOSE = true
    load path
  ensure
    $VERBOSE = false
    warnings = $stderr.string
    $stderr = old_stderr
  end
  check("#{name}.rb reloads without constant warnings", !warnings.include?('already initialized'))
end

# A value changed in a newer copy of the file is the one used after the reload.
src = File.read(File.join(ROOT_DIR, 'joint_checks.rb'), encoding: 'UTF-8')
newer = src.sub('GAP_MAX_MM = 50.0', 'GAP_MAX_MM = 55.0')
check('test copy changes a limit', newer != src)
require 'tmpdir'
tmp = File.join(Dir.tmpdir, "joint_checks_reload_#{Process.pid}.rb")
File.write(tmp, newer)
begin
  load tmp
  check('the newer value wins after reload', AISketchBridge::Joints::GAP_MAX_MM == 55.0)
ensure
  File.delete(tmp) if File.exist?(tmp)
  load File.join(ROOT_DIR, 'joint_checks.rb')
end
check('and the original comes back on the next reload', AISketchBridge::Joints::GAP_MAX_MM == 50.0)
puts 'reload: OK'
