require 'fileutils'

module AISketchBridge
  # Hidden Line drops the materials of all faces, and with them the section hatches and the letters of the plan notes.
  # With Color by Tag on, it still draws the picture of a face's tag. So each face of a cut or a note also gets a tag
  # that carries a black and white picture of its hatch; its own material stays for the coloured look.
  # Ruby can give a tag a colour but no picture. SketchUp's own C library can: it writes a small file whose tags have
  # one, and loading that file brings the tags into the model.
  module HatchTags
    %i[PREFIX KEY SIGN WHITE INK FILL DOT_MM FOLDER STYLE BEFORE TURN RENDER_OPTIONS].each { |c| remove_const(c) if const_defined?(c, false) }
    PREFIX = 'HATCH_'.freeze
    KEY = 'hatch_material'.freeze # on a tag: the material it stands for
    SIGN = 'hatch_signature'.freeze
    WHITE = [255, 255, 255].freeze
    INK = [25, 25, 25].freeze
    FILL = [215, 215, 215].freeze # the pattern without lines
    DOT_MM = 100.0
    FOLDER = 'Section faces'.freeze
    STYLE = 'Technical'.freeze
    BEFORE = 'style_in_colour'.freeze
    TURN = 'technical_look_turn'.freeze # on the model: which press of the button it stands after
    RENDER_OPTIONS = 2 # PAGE_USE_RENDERING_OPTIONS

    class << self
      def tag_name(material)
        material.start_with?(PREFIX) ? material : PREFIX + material
      end

      # The picture that stands for a material: [pattern or nil for a plain colour or :image, paper, ink].
      def picture(pattern, rgb)
        case pattern
        when nil then [nil, rgb, rgb]
        when 'solid' then ['solid', FILL, FILL]
        when 'image' then [:image, nil, nil]
        else [pattern, WHITE, INK]
        end
      end

      # Another computer keeps the same pictures in another folder.
      def signature(file, size)
        format('%s|%.3f', File.basename(file), size)
      end

      def available?
        RUBY_PLATFORM.match?(/mswin|mingw|cygwin/i)
      end

      # Writes a SketchUp file with one tag for each [name, picture file, size in mm] and a face on each.
      def write(path, tiles)
        require 'fiddle'
        dll = Fiddle.dlopen('SketchUpAPI.dll') # already in the running program
        ptr, int, size, real = Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT, Fiddle::TYPE_SIZE_T, Fiddle::TYPE_DOUBLE
        call = lambda do |name, types, *args|
          code = Fiddle::Function.new(dll[name], types, int).call(*args)
          raise "#{name} gave error #{code}." unless code.zero?
        end
        ref = -> { Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE).tap { |p| p[0, 8] = "\0" * 8 } }
        made = ->(name, types = [], *args) { ref.call.tap { |p| call.(name, [ptr] + types, p, *args) } }
        model = made.('SUModelCreate')
        begin
          entities = ref.call
          call.('SUModelGetEntities', [ptr, ptr], model.ptr, entities)
          tiles.each_with_index do |(name, file, mm), i|
            layer = made.('SULayerCreate')
            call.('SULayerSetName', [ptr, ptr], layer.ptr, "#{name}\0")
            call.('SUModelAddLayers', [ptr, size, ptr], model.ptr, 1, layer)
            material = ref.call
            call.('SULayerGetMaterial', [ptr, ptr], layer.ptr, material)
            texture = made.('SUTextureCreateFromFile', [ptr, real, real], "#{file}\0", mm / 25.4, mm / 25.4)
            call.('SUMaterialSetTexture', [ptr, ptr], material.ptr, texture.ptr)
            call.('SUMaterialSetType', [ptr, int], material.ptr, 1)
            x = i * 2.0
            corners = [x, 0, 0, x + 1, 0, 0, x + 1, 1, 0, x, 1, 0].pack('d*')
            face = made.('SUFaceCreateSimple', [ptr, size], corners, 4)
            call.('SUEntitiesAddFaces', [ptr, size, ptr], entities.ptr, 1, face)
            drawn = Fiddle::Function.new(dll['SUFaceToDrawingElement'], [ptr], ptr).call(face.ptr)
            call.('SUDrawingElementSetLayer', [ptr, ptr], drawn, layer.ptr)
          end
          call.('SUModelSaveToFile', [ptr, ptr], model.ptr, "#{path}\0")
        ensure
          call.('SUModelRelease', [ptr], model)
        end
      end
    end
  end

  # Picture file and size in mm for the tag of a material.
  def self.hatch_tag_tile(material)
    color = material.color
    pattern = material.texture ? material.get_attribute(SECTION_DICT, 'hatch_pattern') : nil
    kind, paper, ink = HatchTags.picture(pattern, [color.red, color.green, color.blue])
    size = kind ? material.texture.width.to_mm : HatchTags::DOT_MM
    if kind == :image
      file = material.get_attribute(SECTION_DICT, 'hatch_signature').to_s.split('|').first.to_s
      return [file, size] if File.file?(file)

      kind, paper, ink = HatchTags.picture('ansi31', nil)
    end
    [hatch_file(kind || 'solid', paper, ink), size]
  end

  # Loads tags with a picture: {name => [file, mm]} gives {name => tag}. Call it inside an operation, with names the model has not.
  def self.load_picture_tags(model, tiles)
    FileUtils.mkdir_p(HATCH_DIR)
    path = File.join(HATCH_DIR, "tags_#{Process.pid}_#{(Time.now.to_f * 1000).to_i}.skp")
    HatchTags.write(path, tiles.map { |name, (file, mm)| [name, file, mm] })
    definition = model.definitions.load(path)
    raise 'SketchUp did not load the file with the hatch tags.' unless definition

    model.definitions.remove(definition)
    tiles.keys.to_h { |name| [name, model.layers[name] || raise("The tag #{name} did not arrive.")] }
  ensure
    File.delete(path) if path && File.file?(path)
  end

  # Cut faces and plan notes, at the root or in the group of a house.
  def self.hatch_holders(model)
    model.definitions.flat_map(&:instances).select { |e| e.is_a?(Sketchup::Group) && (e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'plan_notes')) }
  end

  def self.each_face_in(entities, &block)
    entities.each do |e|
      if e.is_a?(Sketchup::Face) then block.call(e)
      elsif e.is_a?(Sketchup::Group) then each_face_in(e.entities, &block)
      end
    end
  end

  # Puts every painted face of these groups on the tag of its material. Call it inside an operation.
  # Nothing else depends on it: where it cannot be done, the hatches show in the coloured look only, and the answer says so.
  def self.paint_hatch_tags(model, holders)
    return { 'hatch_tags' => 0, 'hatch_tags_warning' => 'Hatches and texts show in shaded styles only: tags with a picture can be made on Windows only.' } unless HatchTags.available?

    faces = Hash.new { |h, k| h[k] = [] }
    holders.each { |g| each_face_in(g.entities) { |f| faces[f.material] << f if f.material } }
    return { 'hatch_tags' => 0 } if faces.empty?

    have = model.layers.to_a.filter_map { |l| (m = l.get_attribute(SECTION_DICT, HatchTags::KEY)) && [m, l] }.to_h
    wanted = faces.keys.to_h { |m| [m, hatch_tag_tile(m)] }
    stale = wanted.reject { |m, tile| have[m.name]&.get_attribute(SECTION_DICT, HatchTags::SIGN) == HatchTags.signature(*tile) }
    if stale.any?
      # Under passing names first: a tag of the same name in the model would keep its old picture.
      passing = stale.keys.each_with_index.to_h { |m, i| ["#{HatchTags::PREFIX}new #{Process.pid} #{i}", m] }
      fresh = load_picture_tags(model, passing.transform_values { |m| wanted[m] })
      folder, = find_or_create_tag_folder(model.layers, HatchTags::FOLDER)
      passing.each do |name, material|
        tag = fresh[name]
        old = have[material.name]
        if old
          [model.entities, *model.definitions.map(&:entities)].each { |list| list.grep(Sketchup::Face).each { |f| f.layer = tag if f.layer == old } }
          model.layers.remove(old)
        end
        plain = HatchTags.tag_name(material.name)
        tag.name = ([plain] + (2..99).map { |n| "#{plain} #{n}" }).find { |n| model.layers[n].nil? }
        tag.set_attribute(SECTION_DICT, HatchTags::KEY, material.name)
        tag.set_attribute(SECTION_DICT, HatchTags::SIGN, HatchTags.signature(*wanted[material]))
        folder&.add_layer(tag)
        have[material.name] = tag
      end
    end
    faces.each { |m, list| list.each { |f| f.layer = have[m.name] unless f.layer == have[m.name] } }
    { 'hatch_tags' => faces.size }
  rescue StandardError, LoadError => e
    { 'hatch_tags' => 0, 'hatch_tags_warning' => "Hatches and texts show in shaded styles only: #{e.message}" }
  end

  def self.technical_style?(style)
    !style.nil? && style.name.start_with?("#{CUT_STYLE} #{HatchTags::STYLE}")
  end

  # Black and white with the hatches of the tags: Hidden Line with Color by Tag. Call it outside of any operation.
  def self.use_technical_style(model, outlined)
    use_cut_style(model, outlined, HatchTags::STYLE, SceneSet::PAPER.merge('BackgroundColor' => Sketchup::Color.new(255, 255, 255)), technical: true)
  end

  # Turns the scene on screen, or all scenes without perspective, from colour to the technical look and back.
  # Each scene remembers its style in colour. Returns what was done, for the status bar.
  def self.switch_technical_look(model, all: false)
    styles = model.styles
    shown = styles.selected_style
    page = model.pages.selected_page
    flat = model.pages.reject { |p| p.camera.perspective? }
    return { 'scenes' => 0, 'note' => 'This model has no scene without perspective.' } if all && flat.empty?

    pages = all ? flat : [page].compact
    on = all ? !flat.all? { |p| technical_style?(p.style) } : !technical_style?(shown)
    painted = {}
    if on
      turn = { id: "#{Process.pid}-#{Time.now.to_f}", shown: shown&.name, pages: pages.to_h { |p| [p.name, p.style&.name] } }
      holders = hatch_holders(model)
      model.start_operation('2D Technical Look', true)
      begin
        painted = paint_hatch_tags(model, holders)
        pages.each { |p| p.set_attribute(SECTION_DICT, HatchTags::BEFORE, p.style.name) if p.style && !technical_style?(p.style) }
        model.set_attribute(SECTION_DICT, HatchTags::TURN, turn[:id])
        model.set_attribute(SECTION_DICT, HatchTags::BEFORE, shown.name) if shown && !technical_style?(shown)
        model.commit_operation
      rescue StandardError
        model.abort_operation
        raise
      end
      look = use_technical_style(model, holders.any? { |g| g.entities.grep(Sketchup::Group).any? { |k| k.entities.grep(Sketchup::Group).any? { |x| x.name == 'cut lines' } } })
      return { 'scenes' => 0, 'note' => look['style_warning'] } unless look['style']

      pages.each { |p| p.update(HatchTags::RENDER_OPTIONS) }
      watch_look(model, turn)
    else
      coloured = lambda do |holder|
        styles[holder.get_attribute(SECTION_DICT, HatchTags::BEFORE).to_s] || styles.find { |s| s.name.start_with?("#{CUT_STYLE} 2D") } || styles.find { |s| !technical_style?(s) }
      end
      back = pages.select { |p| technical_style?(p.style) }.group_by(&coloured)
      back.each do |style, list|
        styles.selected_style = style if style
        list.each { |p| p.update(HatchTags::RENDER_OPTIONS) } if style
      end
      styles.selected_style = coloured.call(page || model) if back.empty? && coloured.call(page || model)
    end
    # The view goes back to the style of the scene on screen, or to the one it had outside of all scenes.
    if all
      now = page ? page.style : shown
      styles.selected_style = now if now && styles.selected_style != now
    end
    { 'technical' => on, 'scenes' => pages.size, 'note' => painted['hatch_tags_warning'] }
  end

  # Undo takes the hatch tags away but not the styles of scenes, so the scenes would stay black and white without hatches.
  class LookWatcher < (defined?(Sketchup::ModelObserver) ? Sketchup::ModelObserver : Object)
    def onTransactionUndo(model)
      UI.start_timer(0, false) { AISketchBridge.look_undone(model) }
    end
  end

  def self.watch_look(model, turn)
    unless @look_watch && @look_watch[0] == model
      @look_watch[0].remove_observer(@look_watch[1]) if @look_watch && @look_watch[0].valid?
      @look_watch = [model, LookWatcher.new]
      @look_turns = []
      model.add_observer(@look_watch[1])
    end
    @look_turns << turn
  end

  # Gives the scenes of every press that was undone their styles from before it.
  def self.look_undone(model)
    return unless model.valid? && @look_watch && @look_watch[0] == model && @look_turns.any?

    at = @look_turns.index { |t| t[:id] == model.get_attribute(SECTION_DICT, HatchTags::TURN) } || -1
    undone = @look_turns.slice!((at + 1)..-1)
    return if undone.empty?

    styles = model.styles
    page = model.pages.selected_page
    undone.reverse_each do |turn|
      turn[:pages].group_by(&:last).each do |name, list|
        scenes = list.filter_map { |n, _| model.pages[n] }.select { |p| technical_style?(p.style) }
        next if scenes.empty? || styles[name.to_s].nil?

        styles.selected_style = styles[name]
        scenes.each { |p| p.update(HatchTags::RENDER_OPTIONS) }
      end
    end
    now = page&.style || styles[undone.first[:shown].to_s]
    styles.selected_style = now if now && styles.selected_style != now
  end

  def self.switch_technical_look_from_menu(all: false)
    model = Sketchup.active_model
    return unless model
    return if model.styles.active_style_changed && UI.messagebox("The style on screen has changes that are not saved in it. Switching the look drops them.\n\nSwitch anyway?", MB_YESNO) != IDYES

    done = switch_technical_look(model, all: all)
    text = done['technical'].nil? ? done['note'] : "#{done['technical'] ? '2D technical look' : 'Look in colour'}: #{done['scenes']} scene(s)."
    Sketchup.status_text = text
    UI.messagebox(done['note']) if done['note']
  rescue StandardError => e
    UI.messagebox("The look could not be switched: #{e.message}")
  end
end
