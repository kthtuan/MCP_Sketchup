require 'stringio'
require 'fileutils'

module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[RUN_RUBY_PREF RUN_RUBY_DIR RUN_RUBY_MAX_CHARS ENTOURAGE_EXT].each { |c| remove_const(c) if const_defined?(c, false) }
  # run_ruby: AI-written Ruby, run only when the user has switched it on, shown in full before
  # it runs (or run straight away in the first 30 minutes of the user's auto-approve) and wrapped in one
  # Undo step. Ruby inside SketchUp cannot be sandboxed: the script can do anything this user can.
  RUN_RUBY_PREF = 'allow_run_ruby'
  RUN_RUBY_DIR = File.join(ROOT, 'run_ruby')
  RUN_RUBY_MAX_CHARS = 30_000

  def self.run_ruby_allowed?
    Sketchup.read_default('AISketchBridge', RUN_RUBY_PREF, false) == true
  end

  def self.toggle_run_ruby
    if run_ruby_allowed?
      Sketchup.write_default('AISketchBridge', RUN_RUBY_PREF, false)
      return
    end
    msg = "Let AI clients run Ruby code in SketchUp?\n\n" \
          "Each script is shown to you before it runs and you approve it, unless Auto-approve AI edits is on: then scripts run without asking for its first 30 minutes. " \
          "A script runs with your rights: it can change any model and read or write files. Approve only code you understand."
    Sketchup.write_default('AISketchBridge', RUN_RUBY_PREF, true) if UI.messagebox(msg, MB_YESNO) == IDYES
  end

  # Names a script can use: model, entities, mm (Numeric#mm also works).
  class RubyScope
    attr_reader :model

    def initialize(model)
      @model = model
    end

    def entities
      @model.active_entities
    end

    def run(code)
      instance_eval(code, 'ai_run_ruby.rb', 1)
    end
  end

  def self.run_ruby(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    unless run_ruby_allowed?
      raise 'run_ruby is switched off. Ask the user to turn on Extensions > AI Sketch Bridge > Allow AI to run Ruby code, ' \
            'or build the geometry with the other tools.'
    end

    code = request.fetch('code')
    raise ArgumentError, "code must be 1–#{RUN_RUBY_MAX_CHARS} characters." unless code.is_a?(String) && (1..RUN_RUBY_MAX_CHARS).cover?(code.size)

    purpose = request['purpose'].to_s.strip[0, 200]
    FileUtils.mkdir_p(RUN_RUBY_DIR)
    saved = File.join(RUN_RUBY_DIR, "#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{SecureRandom.hex(3)}.rb")
    File.write(saved, code)
    # Approval is the only guard, so the user must be able to read every line: a long script opens
    # in full as a .txt (never .rb, which Windows may hand to a Ruby interpreter) before the question.
    if code.size > 1800
      readable = saved.sub(/\.rb\z/, '.txt')
      File.write(readable, code)
      UI.openURL("file:///#{readable.tr('\\', '/')}")
      shown = "#{code[0, 1800]}\n… #{code.size - 1800} more characters. The whole script is open in a text window: #{readable}\n" \
              'Read all of it before you answer.'
    else
      shown = code
    end
    model_name = model.title.empty? ? 'Untitled' : model.title
    ask = "AI wants to run Ruby in #{model_name}#{purpose.empty? ? '' : ": #{purpose}"}\n\n#{shown}\n\nRun it? (One Undo step.)"
    raise 'User declined in SketchUp.' unless confirm_edit(ask, always_ask: !auto_approve_ruby?)

    check_deadline(request)
    before = model.active_entities.length
    out = StringIO.new
    old_stdout = $stdout
    model.start_operation('AI Ruby script', true)
    begin
      $stdout = out
      value = RubyScope.new(model).run(code)
      $stdout = old_stdout
      model.commit_operation
    rescue Exception => e # rubocop:disable Lint/RescueException -- report any script failure, then undo it
      $stdout = old_stdout
      model.abort_operation
      line = e.backtrace.to_a.find { |l| l.start_with?('ai_run_ruby.rb:') }
      raise "Ruby script failed and was undone: #{e.class}: #{e.message}#{line ? " (#{line})" : ''}"
    end
    {
      'ok' => true,
      'result' => value.inspect[0, 2000],
      'output' => out.string[0, 4000],
      'entities_added_here' => model.active_entities.length - before,
      'saved_script' => saved
    }
  end

  # place_entourage: trees, people and cars from ~/.ai_sketch_bridge/components/. A .png/.jpg
  # becomes a face-me cut-out standing on origin_mm; a .skp is scaled to height_mm.
  ENTOURAGE_EXT = %w[.png .jpg .jpeg .skp].freeze

  def self.entourage_path(filename)
    unless filename.is_a?(String) && (1..128).cover?(filename.size) && !filename.match?(/[[:cntrl:]]/) &&
           !filename.include?('/') && !filename.include?('\\') && !filename.include?('..') && File.basename(filename) == filename
      raise ArgumentError, "file must be a plain file name inside #{COMPONENTS_DIR}."
    end
    raise ArgumentError, 'file must end with .png, .jpg or .skp.' unless ENTOURAGE_EXT.include?(File.extname(filename).downcase)

    path = File.join(COMPONENTS_DIR, filename)
    raise ArgumentError, "File not found in #{COMPONENTS_DIR}: #{filename}" unless File.file?(path)
    raise ArgumentError, 'Symlinks are not allowed.' if File.symlink?(path)

    path
  end

  def self.face_me_definition(model, path)
    key = "Entourage – #{File.basename(path, '.*')}"
    existing = model.definitions[key]
    return existing if existing && existing.get_attribute(SECTION_DICT, 'entourage_source') == path

    mat_name = "ent_#{File.basename(path, '.*')}"[0, 64]
    mat = model.materials[mat_name] || model.materials.add(mat_name)
    mat.texture = path
    raise "Could not read the image: #{File.basename(path)}" unless mat.texture

    ratio = mat.texture.image_width.to_f / [mat.texture.image_height, 1].max
    defn = model.definitions.add(key)
    h = 1000.mm
    w = h * ratio
    face = defn.entities.add_face([-w / 2, 0, 0], [w / 2, 0, 0], [w / 2, 0, h], [-w / 2, 0, h])
    face.reverse! if face.normal.y > 0
    mat.texture.size = [w, h]
    pins = [Geom::Point3d.new(-w / 2, 0, 0), Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(w / 2, 0, 0), Geom::Point3d.new(1, 0, 0)]
    face.position_material(mat, pins, true)
    face.position_material(mat, pins, false)
    face.edges.each { |e| e.hidden = true }
    defn.behavior.always_face_camera = true
    defn.set_attribute(SECTION_DICT, 'entourage_source', path)
    defn
  end

  def self.place_entourage(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    items = request.fetch('placements')
    raise ArgumentError, 'Provide 1–24 placements.' unless items.is_a?(Array) && (1..24).cover?(items.size)

    specs = items.map do |p|
      raise ArgumentError, 'Each placement must be an object.' unless p.is_a?(Hash)

      height = p.fetch('height_mm')
      raise ArgumentError, 'height_mm must be 100–40000.' unless height.is_a?(Numeric) && height.between?(100, 40_000)

      {
        file: p.fetch('file'), path: entourage_path(p.fetch('file')),
        origin: triple(p.fetch('origin_mm'), positive: false), height: height.to_f,
        rot: (p['rotate_z_deg'] || 0).to_f,
        name: p['name'] ? validate_visible_name(p['name'], label: 'name') : nil,
        tag: p['tag'] ? validate_visible_name(p['tag'], label: 'tag') : nil
      }
    end

    preview = specs.map { |s| "#{s[:name] || s[:file]} h=#{s[:height].round} mm @ (#{s[:origin].join(', ')})" }.join("\n")
    raise 'User declined in SketchUp.' unless confirm_edit("Place #{specs.size} trees/people/cars in #{model.title.empty? ? 'Untitled' : model.title}?\n\n#{preview}")

    check_deadline(request)
    ids = []
    model.start_operation('Place Entourage', true)
    begin
      specs.each do |s|
        image = s[:path] !~ /\.skp\z/i
        defn = image ? face_me_definition(model, s[:path]) : model.definitions.load(s[:path])
        raise "Failed to load #{s[:file]}" unless defn

        native_h = image ? 1000.0 : defn.bounds.depth.to_mm
        native_h = 1000.0 if native_h < 1
        k = s[:height] / native_h
        tr = Geom::Transformation.translation(Geom::Point3d.new(*s[:origin].map(&:mm))) *
             Geom::Transformation.rotation(ORIGIN, Z_AXIS, s[:rot].degrees) *
             Geom::Transformation.scaling(ORIGIN, k)
        inst = model.active_entities.add_instance(defn, tr)
        inst.name = s[:name] if s[:name]
        inst.layer = (model.layers[s[:tag]] || model.layers.add(s[:tag])) if s[:tag]
        ids << inst.persistent_id.to_s
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'ok' => true, 'created_ids' => ids, 'note' => 'Images become face-me cut-outs; .skp models are scaled to height_mm.' }
  end
end
