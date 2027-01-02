require 'sketchup.rb'
require 'json'
require 'securerandom'
require 'fileutils'
require 'zlib'
Sketchup.require('ai_sketch_bridge/materials')
Sketchup.require('ai_sketch_bridge/scene')
Sketchup.require('ai_sketch_bridge/curves')
Sketchup.require('ai_sketch_bridge/geometry')
Sketchup.require('ai_sketch_bridge/extrusions')
Sketchup.require('ai_sketch_bridge/wall_openings')
Sketchup.require('ai_sketch_bridge/bent_walls')
Sketchup.require('ai_sketch_bridge/fit_parts')
Sketchup.require('ai_sketch_bridge/gateway_call')
Sketchup.require('ai_sketch_bridge/door_library')
Sketchup.require('ai_sketch_bridge/company_doors')
Sketchup.require('ai_sketch_bridge/door_reader')
Sketchup.require('ai_sketch_bridge/door_samples')
Sketchup.require('ai_sketch_bridge/door_units')
Sketchup.require('ai_sketch_bridge/structure_fit')
Sketchup.require('ai_sketch_bridge/create_walls')
Sketchup.require('ai_sketch_bridge/plan_check')
Sketchup.require('ai_sketch_bridge/finishes')
Sketchup.require('ai_sketch_bridge/seams')
Sketchup.require('ai_sketch_bridge/plan_edit')
Sketchup.require('ai_sketch_bridge/plan2d')
Sketchup.require('ai_sketch_bridge/plan_sync')
Sketchup.require('ai_sketch_bridge/plan_links')
Sketchup.require('ai_sketch_bridge/plan_lines')
Sketchup.require('ai_sketch_bridge/plan_look')
Sketchup.require('ai_sketch_bridge/views')
Sketchup.require('ai_sketch_bridge/tag_names') # before tags: the folders are worked out from the names
Sketchup.require('ai_sketch_bridge/tags')
Sketchup.require('ai_sketch_bridge/drawing')
Sketchup.require('ai_sketch_bridge/plan_reader')
Sketchup.require('ai_sketch_bridge/sheet_plans')
Sketchup.require('ai_sketch_bridge/underlay')
Sketchup.require('ai_sketch_bridge/clashes')
Sketchup.require('ai_sketch_bridge/hatch')
Sketchup.require('ai_sketch_bridge/hatch_tags')
Sketchup.require('ai_sketch_bridge/sections')
Sketchup.require('ai_sketch_bridge/scene_set')
Sketchup.require('ai_sketch_bridge/build_steps')
Sketchup.require('ai_sketch_bridge/surface_patterns')
Sketchup.require('ai_sketch_bridge/object_library')
Sketchup.require('ai_sketch_bridge/plan_notes')
Sketchup.require('ai_sketch_bridge/hatch_dialog')
Sketchup.require('ai_sketch_bridge/assembly_checks')
Sketchup.require('ai_sketch_bridge/joint_checks')
Sketchup.require('ai_sketch_bridge/receipts')
Sketchup.require('ai_sketch_bridge/approvals')
Sketchup.require('ai_sketch_bridge/power_tools')
Sketchup.require('ai_sketch_bridge/svg_extrude')
Sketchup.require('ai_sketch_bridge/updates')
Sketchup.require('ai_sketch_bridge/connection_dialog')
Sketchup.require('ai_sketch_bridge/door_picker')
Sketchup.require('ai_sketch_bridge/door_dialog')
Sketchup.require('ai_sketch_bridge/project')
Sketchup.require('ai_sketch_bridge/image_crop')

module AISketchBridge
  EXTENSION_ROOT = File.expand_path(File.dirname(__FILE__)) unless defined?(EXTENSION_ROOT)
  ROOT = File.join(Dir.home, '.ai_sketch_bridge') unless defined?(ROOT)
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[BROWSER_PAGES PLUGIN_FILES].each { |c| remove_const(c) if const_defined?(c, false) }
  BROWSER_PAGES = {
    'Claude Code' => 'https://code.claude.com/docs/en/authentication',
    'Codex / ChatGPT' => 'https://developers.openai.com/codex/auth',
    'Google Antigravity' => 'https://antigravity.google/docs/getting-started/'
  }.freeze
  PLUGIN_FILES = [
    File.expand_path('materials.rb', EXTENSION_ROOT),
    File.expand_path('scene.rb', EXTENSION_ROOT),
    File.expand_path('curves.rb', EXTENSION_ROOT),
    File.expand_path('geometry.rb', EXTENSION_ROOT),
    File.expand_path('extrusions.rb', EXTENSION_ROOT),
    File.expand_path('wall_openings.rb', EXTENSION_ROOT),
    File.expand_path('bent_walls.rb', EXTENSION_ROOT),
    File.expand_path('gateway_call.rb', EXTENSION_ROOT),
    File.expand_path('fit_parts.rb', EXTENSION_ROOT),
    File.expand_path('door_library.rb', EXTENSION_ROOT),
    File.expand_path('company_doors.rb', EXTENSION_ROOT),
    File.expand_path('door_reader.rb', EXTENSION_ROOT),
    File.expand_path('door_samples.rb', EXTENSION_ROOT),
    File.expand_path('door_units.rb', EXTENSION_ROOT),
    File.expand_path('structure_fit.rb', EXTENSION_ROOT),
    File.expand_path('create_walls.rb', EXTENSION_ROOT),
    File.expand_path('plan_check.rb', EXTENSION_ROOT),
    File.expand_path('finishes.rb', EXTENSION_ROOT),
    File.expand_path('seams.rb', EXTENSION_ROOT),
    File.expand_path('plan_edit.rb', EXTENSION_ROOT),
    File.expand_path('plan2d.rb', EXTENSION_ROOT),
    File.expand_path('plan_sync.rb', EXTENSION_ROOT),
    File.expand_path('plan_links.rb', EXTENSION_ROOT),
    File.expand_path('plan_lines.rb', EXTENSION_ROOT),
    File.expand_path('plan_look.rb', EXTENSION_ROOT),
    File.expand_path('views.rb', EXTENSION_ROOT),
    File.expand_path('tag_names.rb', EXTENSION_ROOT),
    File.expand_path('tags.rb', EXTENSION_ROOT),
    File.expand_path('drawing.rb', EXTENSION_ROOT),
    File.expand_path('plan_reader.rb', EXTENSION_ROOT),
    File.expand_path('sheet_plans.rb', EXTENSION_ROOT),
    File.expand_path('underlay.rb', EXTENSION_ROOT),
    File.expand_path('clashes.rb', EXTENSION_ROOT),
    File.expand_path('hatch.rb', EXTENSION_ROOT),
    File.expand_path('hatch_tags.rb', EXTENSION_ROOT),
    File.expand_path('sections.rb', EXTENSION_ROOT),
    File.expand_path('scene_set.rb', EXTENSION_ROOT),
    File.expand_path('build_steps.rb', EXTENSION_ROOT),
    File.expand_path('object_library.rb', EXTENSION_ROOT),
    File.expand_path('plan_notes.rb', EXTENSION_ROOT),
    File.expand_path('surface_patterns.rb', EXTENSION_ROOT),
    File.expand_path('hatch_dialog.rb', EXTENSION_ROOT),
    File.expand_path('assembly_checks.rb', EXTENSION_ROOT),
    File.expand_path('joint_checks.rb', EXTENSION_ROOT),
    File.expand_path('receipts.rb', EXTENSION_ROOT),
    File.expand_path('approvals.rb', EXTENSION_ROOT),
    File.expand_path('power_tools.rb', EXTENSION_ROOT),
    File.expand_path('svg_extrude.rb', EXTENSION_ROOT),
    File.expand_path('updates.rb', EXTENSION_ROOT),
    File.expand_path('connection_dialog.rb', EXTENSION_ROOT),
    File.expand_path('door_picker.rb', EXTENSION_ROOT),
    File.expand_path('door_dialog.rb', EXTENSION_ROOT),
    File.expand_path('project.rb', EXTENSION_ROOT),
    File.expand_path('image_crop.rb', EXTENSION_ROOT),
    File.expand_path('main.rb', EXTENSION_ROOT)
  ].freeze

  def self.extension_version
    '1.37.0'
  end

  def self.protocol_version
    5
  end

  def self.supported_tools
    %w[
      model_info list_materials list_entities inspect_entities capture_view
      list_extensions select_entities read_drawing check_clashes check_model
      create_boxes create_extrusions create_walls create_finishes hide_seams edit_openings fit_to_part place_doors create_mesh create_curves follow_me boolean_solid
      apply_materials group_entities transform_entities clone_entities
      delete_entities place_component setup_tags
      create_section update_section create_scene_set create_build_scenes create_key_board
      place_entourage run_ruby extrude_svg
      save_project read_project crop_image cover_doors read_plan2d edit_plan2d find_objects place_objects annotate_plans
    ]
  end

  def self.snapshot_mtimes
    PLUGIN_FILES.each_with_object({}) do |path, map|
      map[path] = File.mtime(path) if File.exist?(path)
    end
  end

  def self.write_session_meta
    return unless @session && Dir.exist?(@session)

    meta_path = File.join(@session, 'meta.json')
    temp_path = meta_path + '.tmp'
    meta = {
      'extension_version' => extension_version,
      'protocol_version' => protocol_version,
      'tools' => supported_tools
    }
    File.write(temp_path, JSON.generate(meta), :encoding => 'UTF-8')
    File.rename(temp_path, meta_path)
  rescue StandardError => e
    warn "[AI Sketch Bridge] Failed to write session metadata: #{e.class}: #{e.message}"
  end

  def self.reload_code!(interactive: false)
    rb_files = PLUGIN_FILES.select { |path| File.exist?(path) }
    if rb_files.empty?
      UI.messagebox("AI Sketch Bridge v#{extension_version} is running an encrypted (.rbe) build. Restart SketchUp to reload.") if interactive
      return true
    end

    rb_files.each { |path| load(path) }
    @loaded_mtimes = snapshot_mtimes
    write_session_meta
    UI.messagebox("AI Sketch Bridge reloaded (v#{extension_version}).") if interactive
    true
  rescue StandardError, ScriptError => e
    warn "[AI Sketch Bridge] Reload failed: #{e.class}: #{e.message}"
    UI.messagebox("AI Sketch Bridge reload failed: #{e.message}") if interactive
    false
  end

  def self.reload_if_updated!
    now = Time.now
    return if @last_reload_check && (now - @last_reload_check) < 2.0

    @last_reload_check = now
    @loaded_mtimes ||= snapshot_mtimes
    changed = PLUGIN_FILES.any? do |path|
      File.exist?(path) && @loaded_mtimes[path] != File.mtime(path)
    end
    reload_code!(interactive: false) if changed
  end

  def self.running?
    !@timer.nil?
  end

  def self.start(silent: false)
    if @timer
      UI.messagebox('AI Sketch Bridge is already running.') unless silent
      return true
    end

    FileUtils.mkdir_p(ROOT, :mode => 0700)
    @session = File.join(ROOT, SecureRandom.hex(16))
    Dir.mkdir(@session, 0700)
    @heartbeat = File.join(@session, 'alive')
    File.write(@heartbeat, '')
    @loaded_mtimes = snapshot_mtimes
    @last_reload_check = Time.now
    write_session_meta
    install_model_observer
    @timer = UI.start_timer(0.25, true) { poll }
    notes = []
    others = other_live_sessions
    unless others.empty?
      notes << "#{others.size} other SketchUp window(s) already run the bridge (#{others.map { |v| "v#{v}" }.join(', ')}). " \
               'AI tools refuse to work until only one window runs it: press Stop bridge there, or close those windows.'
    end
    updated = sync_installed_gateway
    if updated && !updated.empty?
      notes << "Updated the MCP gateway your AI app uses to match v#{extension_version} (#{updated.size} file(s)). " \
               'Restart the AI app (ChatGPT, Claude, Codex...) so it sees every tool.'
    end
    if !silent || !notes.empty?
      UI.messagebox((["AI Sketch Bridge v#{extension_version} is running. Keep this model open and connect your MCP client."] + notes).join("\n\n"))
    end
    true
  end

  # Versions of the bridges running in other SketchUp windows. Session folders whose heartbeat stopped
  # more than a day ago (SketchUp closed without Stop bridge) are removed on the way.
  def self.other_live_sessions
    return [] unless Dir.exist?(ROOT)

    Dir.children(ROOT).grep(/\A[0-9a-f]{32}\z/).filter_map do |id|
      dir = File.join(ROOT, id)
      next if dir == @session

      beat = File.join(dir, 'alive')
      next unless File.file?(beat) && !File.symlink?(dir)

      age = Time.now - File.mtime(beat)
      if age > 86_400
        FileUtils.rm_rf(dir)
        next
      end
      next unless age.between?(-2, 15)

      meta = begin
        JSON.parse(File.read(File.join(dir, 'meta.json')))
      rescue StandardError
        {}
      end
      v = meta['extension_version'].to_s
      v.match?(/\A[0-9.]{1,16}\z/) ? v : '?'
    end
  rescue StandardError => e
    warn "[AI Sketch Bridge] Could not read other sessions: #{e.class}: #{e.message}"
    []
  end

  # AI apps run the gateway copy that Cai-MCP.cmd installed, not the one inside this plugin.
  # Installing a new RBZ does not touch that copy, so it would keep offering the old tool list.
  # When the copy exists, bring its files in step with the gateway shipped here. Returns the files changed.
  def self.sync_installed_gateway
    installed = installed_node_script_path
    return nil unless installed && File.file?(installed)

    src_root = File.join(EXTENSION_ROOT, 'node')
    dest_root = File.expand_path('../..', installed)
    return nil unless File.directory?(src_root) && File.expand_path(src_root) != File.expand_path(dest_root)

    Dir.glob(File.join(src_root, '{bin,lib}', '*.mjs')).sort.filter_map do |src|
      rel = src.delete_prefix("#{src_root}/")
      dest = File.join(dest_root, rel)
      data = File.binread(src)
      next if File.file?(dest) && File.binread(dest) == data

      FileUtils.mkdir_p(File.dirname(dest))
      tmp = "#{dest}.tmp"
      File.binwrite(tmp, data)
      File.rename(tmp, dest)
      rel
    end
  rescue StandardError => e
    warn "[AI Sketch Bridge] Could not update the installed MCP gateway: #{e.class}: #{e.message}"
    nil
  end

  def self.stop
    end_auto_approve
    return unless @timer

    UI.stop_timer(@timer)
    @timer = nil
    FileUtils.rm_rf(@session)
    @session = nil
  end

  # Reloads loose .rb files if there are any (signed builds have none), then opens a fresh
  # bridge session. Also the way out when an AI client no longer gets an answer.
  def self.reload_bridge
    return false unless reload_code!(interactive: false)

    stop
    start(silent: true)
    Sketchup.status_text = "AI Sketch Bridge v#{extension_version}: bridge restarted."
    true
  end

  def self.start_from_toolbar
    return if running?

    start(silent: true)
    Sketchup.status_text = "AI Sketch Bridge v#{extension_version}: bridge is running."
  rescue StandardError => e
    UI.messagebox("AI Sketch Bridge could not start: #{e.message}")
  end

  def self.stop_from_toolbar
    stop
    Sketchup.status_text = 'AI Sketch Bridge: bridge stopped.'
  end

  # SVG stays sharp on high-DPI Windows screens; other systems get PNG.
  def self.toolbar_command(name, icon, tip, &action)
    icons = File.join(EXTENSION_ROOT, 'ui', 'icons')
    svg = RUBY_PLATFORM =~ /mswin|mingw|cygwin/i
    cmd = UI::Command.new(name, &action)
    cmd.small_icon = File.join(icons, svg ? "#{icon}.svg" : "#{icon}_24.png")
    cmd.large_icon = File.join(icons, svg ? "#{icon}.svg" : "#{icon}_32.png")
    cmd.tooltip = "AI Sketch Bridge: #{name}"
    cmd.status_bar_text = tip
    cmd
  end

  # Windows keeps running timers while a Yes/No box is open. Without this, every AI client would see
  # a dead bridge until the user answers.
  def self.answer_while_waiting
    return if @answering || !@session

    @answering = true
    begin
      now = Time.now
      File.utime(now, now, @heartbeat)
      each_request { |request_path, response_path| process(request_path, response_path) }
    rescue StandardError => e
      warn "[AI Sketch Bridge] #{e.class}: #{e.message}"
    ensure
      @answering = false
    end
  end

  def self.each_request
    Dir.children(@session).grep(/\A[0-9a-f]{32}\.request\z/).sort.take(8).each do |name|
      request_path = File.join(@session, name)
      yield request_path, request_path.sub(/\.request\z/, '.response')
    end
  end

  def self.poll
    return answer_while_waiting if @prompt
    return if @busy

    @busy = true
    begin
      reload_if_updated!
      now = Time.now
      File.utime(now, now, @heartbeat)
      each_request { |request_path, response_path| process(request_path, response_path) }
    rescue StandardError => e
      warn "[AI Sketch Bridge] #{e.class}: #{e.message}"
    ensure
      @busy = false
    end
  end

  def self.process(request_path, response_path)
    raw = File.binread(request_path, 131_073)
    File.delete(request_path)
    raise ArgumentError, 'Request is too large.' if raw.bytesize > 131_072

    request = JSON.parse(raw)
    raise ArgumentError, 'Invalid request.' unless request.is_a?(Hash)

    # The request file name is the gateway's random id; a request_id sent by the AI (to resend a
    # request safely) takes its place.
    file_id = File.basename(request_path, '.request')
    request['request_id'] = file_id unless Receipts.valid_id?(request['request_id'])
    answer = { 'ok' => true, 'result' => @prompt ? dispatch_while_waiting(request) : dispatch_current(request) }
  rescue StandardError => e
    answer = { 'ok' => false, 'error' => e.message }
  ensure
    if answer
      # After a command of 15 s or more the gateway would take this window for closed until the next beat.
      File.utime(Time.now, Time.now, @heartbeat) if @heartbeat && File.file?(@heartbeat)
      temp_path = response_path + '.tmp'
      File.write(temp_path, JSON.generate(answer), :encoding => 'UTF-8')
      File.rename(temp_path, response_path)
    end
  end

  def self.dispatch_current(request)
    @current_request = request
    dispatch(request)
  ensure
    @current_request = nil
  end

  # Only model_info is answered while a Yes/No box is open; nothing else is run or kept for later.
  def self.dispatch_while_waiting(request)
    check_deadline(request)
    model = Sketchup.active_model
    raise "#{waiting_note} This request was not run: send it again after the user has answered." unless model && request['tool'] == 'model_info'

    dispatch_tool(model, request).merge('waiting_for_user' => waiting_note)
  end

  def self.check_deadline(request)
    raise ArgumentError, 'Request expired. Inspect the model before retrying.' if Time.now.to_f >= request.fetch('deadline')
  end

  # On Windows, File > New / File > Open can reuse the same Sketchup::Model object, so object_id
  # alone does not change when the document changes. The epoch counter does.
  class ModelSwitchObserver < Sketchup::AppObserver
    def onNewModel(_model)
      AISketchBridge.bump_model_epoch
    end

    def onOpenModel(_model)
      AISketchBridge.bump_model_epoch
    end

    def onActivateModel(_model)
      AISketchBridge.bump_model_epoch
    end
  end

  def self.bump_model_epoch
    @model_epoch = model_epoch + 1
    end_auto_approve # switching files always turns auto-approve off
    Plan2d.file_changed if defined?(Plan2d)
  end

  def self.model_epoch
    @model_epoch ||= 0
  end

  def self.install_model_observer
    return if @model_observer

    @model_observer = ModelSwitchObserver.new
    Sketchup.add_observer(@model_observer)
  end

  def self.model_token(model)
    install_model_observer
    # Bridges accept only "<session>:<digits>", so fold the model identity,
    # the switch epoch and the file path into one integer. The path itself
    # never leaves SketchUp.
    stamp = Zlib.crc32([model.object_id, model_epoch, model.path.to_s].join(':'))
    # The panels work with the bridge off as well: there is no session then, and nobody outside who could use the token.
    return stamp.to_s unless @session

    "#{File.basename(@session)}:#{stamp}"
  end

  def self.ensure_root_editing_context(model)
    return false unless model.active_path

    steps = 0
    while model.active_path && steps < 32
      break unless model.close_active

      steps += 1
    end
    raise 'Exit group/component editing first.' if model.active_path

    true
  end

  def self.model_extensions_summary
    loaded = []
    Sketchup.extensions.each do |ext|
      next unless ext.respond_to?(:loaded?) && ext.loaded?

      loaded << {
        'name' => ext.name.to_s,
        'version' => ext.respond_to?(:version) ? ext.version.to_s : ''
      }
    end
    loaded.sort_by! { |e| e['name'].downcase }
    loaded.first(60)
  end

  def self.model_tags_summary(model)
    layers = model.layers
    non_default = []
    layers.each do |l|
      name = l.name.to_s
      next if name.empty? || name.casecmp('untagged').zero? || name.casecmp('layer0').zero?

      non_default << name
    end
    folders = []
    if layers.respond_to?(:folders)
      layers.folders.each { |f| folders << f.name.to_s unless f.name.to_s.empty? }
    end

    standard = TagNames.standard(non_default)

    {
      'total_tags' => layers.size,
      'standard_detected' => standard,
      # Material tags present in this model (m_* convention, or legacy MAT-*). Use these exact names
      # for the innermost material groups so the model's own section-hatch mapping applies.
      'material_tags' => non_default.select { |n| n.match?(/\Am_[a-z]/) || n.start_with?('MAT-') }.first(60),
      'folders' => folders.first(40),
      'tags' => tags_to_show(layers, non_default).first(120)
    }
  end

  # The tags of the user first, then the parts of a building; surroundings, services and edges of the preset come last, the tags of the
  # hatches after them.
  def self.tags_to_show(layers, names)
    preset = IFC_BIM_FOLDERS.flat_map { |f| f['tags'].map { |t| t['name'] } }
    names.sort_by.with_index do |name, i|
      key = tag_key(layers[name]).to_s
      [if layers[name].get_attribute(SECTION_DICT, HatchTags::KEY) then 4 elsif !preset.include?(key) then 0 elsif key.match?(/\A(?:LVL|[ASI]|ANNO)-/) then 1 elsif key.start_with?('m_') then 2 else 3 end, i]
    end
  end

  def self.receipts_journal
    return nil unless @session && File.directory?(@session)

    Receipts::Journal.new(File.join(@session, Receipts::FILE_NAME))
  end

  # Edits go through the receipt journal: recorded before they start and when they end, and run
  # only once for a request id.
  def self.dispatch(request)
    check_deadline(request)
    model = Sketchup.active_model
    raise 'Open a SketchUp model first.' unless model

    tool = request.fetch('tool')
    journal = Receipts.edit_tool?(tool) ? receipts_journal : nil
    return dispatch_tool(model, request) unless journal

    result = journal.run(request['request_id'], tool, request, model_token(model)) { dispatch_tool(model, request) }
    remember_run_parts(model, tool, result)
    result
  end

  # model_info with receipt_id: what happened to an earlier editing request.
  def self.receipt_lookup(model, id)
    journal = receipts_journal
    entry = journal && journal.lookup(id)
    unless entry
      return { 'id' => id, 'state' => 'not_found',
               'note' => 'No editing request with this id reached SketchUp in this bridge session, so it built nothing. ' \
                         '(Receipts are kept until the bridge is stopped or reloaded.)' }
    end

    out = entry.reject { |k, _| k == 'model_token' }
    out['same_model'] = entry['model_token'] == model_token(model)
    if @prompt && @current_request && @current_request['request_id'] == id
      out['state'] = 'waiting_for_user'
      out['note'] = "#{waiting_note} Do not send it again: look the receipt up after the user has answered."
      return out
    end
    out['note'] = case entry['state']
                  when 'committed' then entry['tool'] == 'edit_plan2d' ? 'The panel has it. Call read_plan2d: proposal.status says whether the user took it. Do not send it again.' : 'It was built and committed. Do not send it again; continue from created_ids.'
                  when 'rolled_back' then 'It was undone: nothing from it is in the model. Fix the request and send it again.'
                  else 'It started but has not reported an end: wait, then look it up again before doing anything.'
                  end
    out
  end

  def self.dispatch_tool(model, request)
    case request.fetch('tool')
    when 'model_info'
      info = {
        'model_token' => model_token(model), 'title' => model.title,
        'bridge_extension_version' => extension_version,
        'protocol_version' => protocol_version,
        'supported_tools' => supported_tools,
        'materials_dir' => MATERIALS_DIR,
        'captures_dir' => CAPTURES_DIR,
        'components_dir' => COMPONENTS_DIR,
        'version' => Sketchup.version,
        'root_entity_count' => model.entities.length,
        'selected_count' => model.selection.length,
        'editing_nested_group' => !model.active_path.nil?,
        'installed_extensions' => model_extensions_summary,
        'tags_summary' => model_tags_summary(model)
      }
      if request.key?('receipt_id')
        raise ArgumentError, 'receipt_id must be 32 lowercase hex characters.' unless Receipts.valid_id?(request['receipt_id'])

        info['receipt'] = receipt_lookup(model, request['receipt_id'])
      end
      info
    when 'list_materials'
      list_materials(model)
    when 'list_entities'
      list_entities(model, request)
    when 'inspect_entities'
      inspect_entities(model, request)
    when 'capture_view'
      capture_view(model, request)
    when 'list_extensions'
      list_extensions
    when 'select_entities'
      select_entities(model, request)
    when 'read_drawing'
      Drawing.read(request)
    when 'check_clashes'
      check_clashes(model, request)
    when 'check_model'
      check_model(model, request)
    when 'create_boxes'
      create_boxes(model, request)
    when 'create_extrusions'
      create_extrusions(model, request)
    when 'create_walls'
      create_walls(model, request)
    when 'create_finishes'
      create_finishes(model, request)
    when 'hide_seams'
      hide_seams(model, request)
    when 'edit_openings'
      edit_openings(model, request)
    when 'fit_to_part'
      fit_to_part(model, request)
    when 'place_doors'
      place_doors(model, request)
    when 'create_mesh'
      create_mesh(model, request)
    when 'create_curves'
      create_curves(model, request)
    when 'setup_tags'
      setup_tags_via_mcp(model, request)
    when 'follow_me'
      follow_me(model, request)
    when 'boolean_solid'
      boolean_solid(model, request)
    when 'apply_materials'
      apply_materials(model, request)
    when 'group_entities'
      group_entities(model, request)
    when 'transform_entities'
      transform_entities(model, request)
    when 'clone_entities'
      clone_entities(model, request)
    when 'delete_entities'
      delete_entities(model, request)
    when 'place_component'
      place_component(model, request)
    when 'create_section'
      create_section(model, request)
    when 'create_scene_set'
      create_scene_set(model, request)
    when 'create_build_scenes'
      create_build_scenes(model, request)
    when 'find_objects'
      find_objects(model, request)
    when 'annotate_plans'
      annotate_plans(model, request)
    when 'place_objects'
      place_objects(model, request)
    when 'update_section'
      update_section(model, request)
    when 'create_key_board'
      create_key_board(model, request)
    when 'place_entourage'
      place_entourage(model, request)
    when 'run_ruby'
      run_ruby(model, request)
    when 'extrude_svg'
      extrude_svg(model, request)
    when 'crop_image'
      ImageCrop.crop(request)
    when 'cover_doors'
      answer = request['covers'] ? DoorSamples.cover(request['covers'], DoorDialog.known_types) : DoorSamples.overview
      DoorDialog.samples_changed if request['covers']
      answer
    when 'read_plan2d'
      Plan2d.read(model, request['storey'])
    when 'edit_plan2d'
      edit_plan2d(model, request)
    when 'read_project'
      Project.read(model)
    when 'save_project'
      raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
      Project.save(model, request)
    else
      raise ArgumentError, 'Unknown tool.'
    end
  end

  def self.triple(value, positive:)
    unless value.is_a?(Array) && value.size == 3 && value.all? { |n|
      n.is_a?(Numeric) && n.finite? && n.abs <= 1_000_000 && (!positive || n >= 1)
    }
      raise ArgumentError, 'Expected three finite mm values (box sizes must be at least 1 mm).'
    end
    value
  end

  def self.create_boxes(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    boxes = request.fetch('boxes')
    raise ArgumentError, 'Send 1–64 boxes per operation.' unless boxes.is_a?(Array) && (1..64).cover?(boxes.size)

    specs = boxes.map do |box|
      name = validate_visible_name(box.fetch('name'), label: 'Box name')
      mat_spec = validate_material_spec(box['material'], fallback_rgb: box['rgb'])
      tag_name = box['tag'] ? validate_visible_name(box['tag'], label: 'tag') : nil
      rot3 = validate_rotate_3d(box['rotate_deg'], fallback_z: box['rotation_z_deg'])
      [name, triple(box.fetch('origin_mm'), positive: false), triple(box.fetch('size_mm'), positive: true), mat_spec, tag_name, rot3]
    end

    list = specs.first(15).map { |name, origin, size, _, _, _| "#{name}: #{size.join(' × ')} mm @ (#{origin.join(', ')})" }.join("\n")
    list += "\n... (+#{specs.size - 15} more)" if specs.size > 15
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    choice = confirm_edit("Create these boxes#{parent_note} in #{model.title.empty? ? 'Untitled' : model.title}?\n\n#{list}") ? IDYES : IDNO
    raise 'User declined in SketchUp.' unless choice == IDYES

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    model.start_operation('Create Boxes', true)
    begin
      target_entities = resolve_parent_path_entities(model, path_segments)
      created = specs.map { |spec| build_box(model, target_entities, *spec) }
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'created' => created, 'parent_path' => path_segments }
  end

  def self.build_box(model, entities, name, origin, size, mat_spec = nil, tag_name = nil, rot3 = nil)
    group = entities.add_group
    group.name = name
    w, d, h = size.map(&:mm)
    face = group.entities.add_face([[0, 0, 0], [w, 0, 0], [w, d, 0], [0, d, 0]])
    raise "Could not create base face for #{name}." unless face

    face.reverse! if face.normal.z < 0
    face.pushpull(h)
    origin_pt = Geom::Point3d.new(*origin.map(&:mm))
    group.transform!(Geom::Transformation.translation(Geom::Vector3d.new(*origin.map(&:mm))))
    apply_3d_rotations(group, origin_pt, rot3) if rot3
    apply_material_spec(model, group, mat_spec) if mat_spec
    apply_tag(model, group, tag_name) if tag_name
    group.persistent_id.to_s
  end

  def self.bridge_exe_path
    local_app_data = ENV['LOCALAPPDATA'].to_s
    return nil if local_app_data.empty?

    File.join(local_app_data, 'AI-Sketch-Bridge', '1.0', 'Bridge.exe')
  end

  def self.find_executable(names)
    paths = ENV['PATH'].to_s.split(File::PATH_SEPARATOR)
    paths.each do |dir|
      next if dir.empty?

      names.each do |name|
        candidate = File.join(dir, name)
        return candidate if File.file?(candidate)
      end
    end
    nil
  end

  def self.installed_node_script_path
    if RUBY_PLATFORM =~ /mswin|mingw|cygwin/i
      base = ENV['LOCALAPPDATA'].to_s
      return nil if base.empty?

      File.join(base, 'AI-Sketch-Bridge', 'node', 'bin', 'ai-sketch-bridge.mjs')
    else
      File.join(Dir.home, '.ai_sketch_bridge', 'node', 'bin', 'ai-sketch-bridge.mjs')
    end
  end

  def self.find_node_executable(is_win)
    found = find_executable(is_win ? ['node.exe', 'node'] : ['node'])
    return found if found

    if is_win
      candidates = [
        File.join(ENV['LOCALAPPDATA'].to_s, 'AI-Sketch-Bridge', 'runtime', 'node', 'node.exe'),
        File.join(ENV['ProgramFiles'].to_s, 'nodejs', 'node.exe'),
        File.join(ENV['LOCALAPPDATA'].to_s, 'Programs', 'nodejs', 'node.exe')
      ]
      candidates.each { |c| return c if File.file?(c) }
    else
      ['/usr/local/bin/node', '/opt/homebrew/bin/node'].each { |c| return c if File.file?(c) }
    end
    nil
  end

  def self.bundled_node_script_path
    File.join(EXTENSION_ROOT, 'node', 'bin', 'ai-sketch-bridge.mjs')
  end

  def self.remote_cli_command(require_node: false)
    is_win = RUBY_PLATFORM =~ /mswin|mingw|cygwin/i
    node_bin = find_node_executable(is_win)
    if node_bin
      bundled = bundled_node_script_path
      return [node_bin, bundled] if File.file?(bundled)

      installed = installed_node_script_path
      return [node_bin, installed] if installed && File.file?(installed)
    end

    unless require_node
      exe = bridge_exe_path
      return [exe] if exe && File.file?(exe)
    end

    nil
  end

  def self.remote_mcp_settings
    cmd = remote_cli_command
    unless cmd
      UI.messagebox(
        "No AI Sketch Bridge CLI was found.\n\n" \
        "Recommended (no antivirus / no Code Signing issues, Windows & macOS):\n" \
        "1. Install Node.js LTS from https://nodejs.org\n" \
        "2. Configure your AI client MCP with: npx -y ai-sketch-bridge\n\n" \
        "Or run Cai-MCP.cmd on Windows to use Bridge.exe."
      )
      return
    end

    hint = gateway_call(cmd, ['--token-hint'])
    line = hint[:text].strip.lines.last.to_s.strip
    current_hint = hint[:ok] && !line.empty? ? line : '(unknown)'

    default_action = current_hint == '(not set)' ? 'Set API Token' : 'Check Remote Status'
    prompts = ['Current API Token', 'Action', 'New API Token (only for Set API Token)']
    defaults = [current_hint, default_action, '']
    list = ['', 'Set API Token|Clear API Token|Check Remote Status', '']
    values = UI.inputbox(prompts, defaults, list, 'AI Sketch Bridge - Remote MCP Settings')
    return unless values

    action = values[1].to_s
    token_input = values[2].to_s.strip
    values = nil

    case action
    when 'Set API Token'
      if token_input.empty?
        UI.messagebox('Please enter an API Token.')
        return
      end
      output = gateway_said(gateway_call(cmd, ['--set-token'], secret: token_input + "\n"))
      token_input = nil
      UI.messagebox(
        "#{output}\n\nReminder: Restart your AI client (ChatGPT / Antigravity / Codex / Claude) to refresh the MCP tool list."
      )
    when 'Clear API Token'
      output = gateway_said(gateway_call(cmd, ['--clear-token']))
      UI.messagebox(
        "#{output}\n\nReminder: Restart your AI client (ChatGPT / Antigravity / Codex / Claude) to refresh the MCP tool list."
      )
    when 'Check Remote Status'
      UI.messagebox(gateway_said(gateway_call(cmd, ['--check'])))
    end
  rescue StandardError => e
    UI.messagebox("Remote MCP settings failed: #{e.message}")
  end

  def self.gateway_said(reply)
    text = reply[:error] || reply[:text].strip
    text.empty? ? 'The command gave no answer.' : text
  end

  unless file_loaded?(__FILE__)
    menu = UI.menu('Extensions').add_submenu('AI Sketch Bridge')
    menu.add_item('AI Connection...') { ConnectionDialog.open }
    menu.add_item('Load Tag Template...') { load_tag_template_dialog }
    menu.add_item('Section Hatch...') { open_section_hatch }
    look_item = menu.add_item('2D Technical Look - This Scene') { switch_technical_look_from_menu }
    menu.set_validation_proc(look_item) { technical_style?(Sketchup.active_model&.styles&.selected_style) ? MF_CHECKED : MF_UNCHECKED }
    menu.add_item('2D Technical Look - All 2D Scenes') { switch_technical_look_from_menu(all: true) }
    menu.add_item('Doors and Windows...') { DoorDialog.open }
    menu.add_item('Object Library...') { choose_object_library }
    menu.add_item('2D Plan...') { Plan2d.open }
    menu.add_item('Hide Seam Lines') do
      done = draw_seams(Sketchup.active_model)
      Sketchup.status_text = "AI Sketch Bridge: #{done['hidden_lines']} seam lines hidden (tag #{SEAM_TAG})."
    rescue StandardError => e
      UI.messagebox(e.message)
    end
    menu.add_item('Build Step Colors') do
      on, count = toggle_build_colors(Sketchup.active_model)
      Sketchup.status_text = "AI Sketch Bridge: colours of #{count} groups #{on ? 'on' : 'off'}."
    rescue StandardError => e
      UI.messagebox(e.message)
    end
    menu.add_separator
    menu.add_item('Start bridge') { start }
    menu.add_item('Stop bridge') { stop }
    menu.add_item('Reload bridge') { reload_bridge }
    menu.add_item('Remote MCP settings...') { remote_mcp_settings }
    auto_item = menu.add_item('Auto-approve AI edits...') { toggle_auto_approve }
    menu.set_validation_proc(auto_item) { auto_approve? ? MF_CHECKED : MF_UNCHECKED }
    ruby_item = menu.add_item('Allow AI to run Ruby code') { toggle_run_ruby }
    menu.set_validation_proc(ruby_item) { run_ruby_allowed? ? MF_CHECKED : MF_UNCHECKED }
    browser = menu.add_submenu('Open official sign-in guides')
    BROWSER_PAGES.each { |name, url| browser.add_item(name) { UI.openURL(url) } }
    menu.add_separator
    menu.add_item('Check for updates...') { check_for_updates }
    daily_item = menu.add_item('Check for updates daily') { toggle_daily_update_check }
    menu.set_validation_proc(daily_item) { daily_update_check? ? MF_CHECKED : MF_UNCHECKED }

    # Toolbar (View > Toolbars > AI Sketch Bridge). Start and Stop grey out to show the bridge state.
    connect_cmd = toolbar_command('AI Connection', 'connect', 'Server token, bridge status and MCP setup for ChatGPT, Antigravity and Claude.') { ConnectionDialog.open }
    tags_cmd = toolbar_command('Load Tag Template', 'tags', 'Load the IFC4 tag set or your office template, and create missing m_* materials.') { load_tag_template_dialog }
    hatch_cmd = toolbar_command('Section Hatch', 'hatch', 'Choose the hatch pattern, scale and colours of each m_* material in section cuts, then rebuild all sections.') { open_section_hatch }
    look_cmd = toolbar_command('2D Technical Look', 'look2d', 'Turn the scene on screen black and white (Hidden Line) with its hatches and texts, and back to colour. All 2D scenes at once: see the menu.') { switch_technical_look_from_menu }
    look_cmd.set_validation_proc { technical_style?(Sketchup.active_model&.styles&.selected_style) ? MF_CHECKED : MF_UNCHECKED }
    doors_cmd = toolbar_command('Doors and Windows', 'doors', 'Pick a door or window type and click the wall openings; change the type of doors already there.') { DoorDialog.open }
    plan_cmd = toolbar_command('2D Plan', 'plan', 'Draw walls, columns, beams, slabs and openings in plan and build them in 3D.') { Plan2d.open }
    start_cmd = toolbar_command('Start bridge', 'start', 'Let AI clients on this computer reach this SketchUp window.') { start_from_toolbar }
    start_cmd.set_validation_proc { running? ? MF_GRAYED : MF_ENABLED }
    stop_cmd = toolbar_command('Stop bridge', 'stop', 'Disconnect AI clients and turn auto-approve off.') { stop_from_toolbar }
    stop_cmd.set_validation_proc { running? ? MF_ENABLED : MF_GRAYED }
    reload_cmd = toolbar_command('Reload bridge', 'reload', 'Restart the connection, for example when AI gets no answer. Turns auto-approve off.') { reload_bridge }
    auto_cmd = toolbar_command('Auto-approve AI edits', 'auto', 'Run AI edits without a Yes/No prompt for 30 minutes, 2 hours or 8 hours. Deleting your own parts and Solid Boolean still ask.') { toggle_auto_approve }
    auto_cmd.set_validation_proc { auto_approve? ? MF_CHECKED : MF_UNCHECKED }
    toolbar = UI::Toolbar.new('AI Sketch Bridge')
    toolbar.add_item(connect_cmd)
    toolbar.add_item(tags_cmd)
    toolbar.add_item(hatch_cmd)
    toolbar.add_item(look_cmd)
    toolbar.add_item(doors_cmd)
    toolbar.add_item(plan_cmd)
    toolbar.add_separator
    [start_cmd, stop_cmd, reload_cmd].each { |cmd| toolbar.add_item(cmd) }
    toolbar.add_separator
    toolbar.add_item(auto_cmd)
    toolbar.get_last_state == TB_NEVER_SHOWN ? toolbar.show : toolbar.restore
    schedule_daily_update_check
    ConnectionDialog.drop_legacy_chat_api_key
    file_loaded(__FILE__)
  end
end

