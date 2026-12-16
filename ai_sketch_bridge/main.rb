require 'sketchup.rb'
require 'json'
require 'securerandom'
require 'fileutils'
require_relative 'materials'
require_relative 'scene'
require_relative 'geometry'
require_relative 'extrusions'

module AISketchBridge
  ROOT = File.join(Dir.home, '.ai_sketch_bridge') unless defined?(ROOT)
  unless defined?(BROWSER_PAGES)
    BROWSER_PAGES = {
      'Claude Code' => 'https://code.claude.com/docs/en/authentication',
      'Codex / ChatGPT' => 'https://developers.openai.com/codex/auth',
      'Google Antigravity' => 'https://antigravity.google/docs/getting-started/'
    }.freeze
  end
  unless defined?(PLUGIN_FILES)
    PLUGIN_FILES = [
      File.expand_path('materials.rb', __dir__),
      File.expand_path('scene.rb', __dir__),
      File.expand_path('geometry.rb', __dir__),
      File.expand_path('extrusions.rb', __dir__),
      File.expand_path('main.rb', __dir__)
    ].freeze
  end

  def self.extension_version
    '0.5.0'
  end

  def self.protocol_version
    5
  end

  def self.supported_tools
    %w[
      model_info list_materials list_entities inspect_entities capture_view
      create_boxes create_extrusions create_mesh follow_me boolean_solid
      apply_materials group_entities transform_entities clone_entities
      delete_entities place_component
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
    PLUGIN_FILES.each { |path| load(path) if File.exist?(path) }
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

  def self.start
    return UI.messagebox('AI Sketch Bridge is already running.') if @timer

    FileUtils.mkdir_p(ROOT, :mode => 0700)
    @session = File.join(ROOT, SecureRandom.hex(16))
    Dir.mkdir(@session, 0700)
    @heartbeat = File.join(@session, 'alive')
    File.write(@heartbeat, '')
    @loaded_mtimes = snapshot_mtimes
    @last_reload_check = Time.now
    write_session_meta
    @timer = UI.start_timer(0.25, true) { poll }
    UI.messagebox("AI Sketch Bridge v#{extension_version} is running. Keep this model open and connect your MCP client.")
  end

  def self.stop
    return unless @timer

    UI.stop_timer(@timer)
    @timer = nil
    FileUtils.rm_rf(@session)
    @session = nil
  end

  def self.poll
    return if @busy

    @busy = true
    begin
      reload_if_updated!
      now = Time.now
      File.utime(now, now, @heartbeat)
      Dir.children(@session).grep(/\A[0-9a-f]{32}\.request\z/).sort.take(8).each do |name|
        request_path = File.join(@session, name)
        process(request_path, request_path.sub(/\.request\z/, '.response'))
      end
    rescue StandardError => e
      warn "[AI Sketch Bridge] #{e.class}: #{e.message}"
    ensure
      @busy = false
    end
  end

  def self.process(request_path, response_path)
    raw = File.binread(request_path, 65_537)
    File.delete(request_path)
    raise ArgumentError, 'Request is too large.' if raw.bytesize > 65_536

    request = JSON.parse(raw)
    answer = { 'ok' => true, 'result' => dispatch(request) }
  rescue StandardError => e
    answer = { 'ok' => false, 'error' => e.message }
  ensure
    if answer
      temp_path = response_path + '.tmp'
      File.write(temp_path, JSON.generate(answer), :encoding => 'UTF-8')
      File.rename(temp_path, response_path)
    end
  end

  def self.check_deadline(request)
    raise ArgumentError, 'Request expired. Inspect the model before retrying.' if Time.now.to_f >= request.fetch('deadline')
  end

  def self.model_token(model)
    File.basename(@session) + ':' + model.object_id.to_s
  end

  def self.dispatch(request)
    check_deadline(request)
    model = Sketchup.active_model
    raise 'Open a SketchUp model first.' unless model

    case request.fetch('tool')
    when 'model_info'
      {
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
        'editing_nested_group' => !model.active_path.nil?
      }
    when 'list_materials'
      list_materials(model)
    when 'list_entities'
      list_entities(model, request)
    when 'inspect_entities'
      inspect_entities(model, request)
    when 'capture_view'
      capture_view(model, request)
    when 'create_boxes'
      create_boxes(model, request)
    when 'create_extrusions'
      create_extrusions(model, request)
    when 'create_mesh'
      create_mesh(model, request)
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
    raise 'Exit group/component editing first.' if model.active_path

    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])
    boxes = request.fetch('boxes')
    raise ArgumentError, 'Send 1–12 boxes per operation.' unless boxes.is_a?(Array) && (1..12).cover?(boxes.size)

    specs = boxes.map do |box|
      name = validate_visible_name(box.fetch('name'), label: 'Box name')
      mat_spec = validate_material_spec(box['material'], fallback_rgb: box['rgb'])
      tag_name = box['tag'] ? validate_visible_name(box['tag'], label: 'tag') : nil
      rot3 = validate_rotate_3d(box['rotate_deg'], fallback_z: box['rotation_z_deg'])
      [name, triple(box.fetch('origin_mm'), positive: false), triple(box.fetch('size_mm'), positive: true), mat_spec, tag_name, rot3]
    end

    list = specs.map { |name, origin, size, _, _, _| "#{name}: #{size.join(' × ')} mm @ (#{origin.join(', ')})" }.join("\n")
    parent_note = path_segments ? " inside '#{path_segments.join('/')}'" : ''
    choice = UI.messagebox("Create these boxes#{parent_note} in #{model.title.empty? ? 'Untitled' : model.title}?\n\n#{list}", MB_YESNO)
    raise 'User declined in SketchUp.' unless choice == IDYES

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    model.start_operation('AI Sketch Bridge: Create boxes', true)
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

  unless file_loaded?(__FILE__)
    menu = UI.menu('Extensions').add_submenu('AI Sketch Bridge')
    menu.add_item('Start bridge') { start }
    menu.add_item('Stop bridge') { stop }
    menu.add_item('Reload bridge') { reload_code!(interactive: true) }
    menu.add_item('Check for updates...') { check_for_updates }
    browser = menu.add_submenu('Open official sign-in guides')
    BROWSER_PAGES.each { |name, url| browser.add_item(name) { UI.openURL(url) } }
    file_loaded(__FILE__)
  end
end
