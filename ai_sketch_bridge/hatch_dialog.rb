require 'json'
require 'base64'
require 'fileutils'

module AISketchBridge
  # Extensions > AI Sketch Bridge > Section Hatch…: one row per key the sections cut (an m_* tag,
  # or a building tag with its material such as A-WALL · Concrete) plus every m_* tag in use, with
  # pattern, scale, background and line colour, fill and own image. Apply saves the settings in
  # the .skp and builds or rebuilds the cut faces of the ticked sections, drawn by hand or by a tool.
  module HatchDialog
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TITLE].each { |c| remove_const(c) if const_defined?(c, false) }
    TITLE = 'Section Hatch'

    def self.open
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
        return
      end
      @dialog = UI::HtmlDialog.new(dialog_title: TITLE, preferences_key: 'AISketchBridge_SectionHatch', scrollable: true,
                                   resizable: true, width: 760, height: 620, min_width: 600, min_height: 360,
                                   style: UI::HtmlDialog::STYLE_DIALOG)
      @dialog.add_action_callback('ready') { |_c| push_state }
      @dialog.add_action_callback('preview') { |_c, json| preview(JSON.parse(json)) }
      @dialog.add_action_callback('pick_image') { |_c, key| pick_image(key) }
      @dialog.add_action_callback('apply') { |_c, json| apply(JSON.parse(json)) }
      @dialog.add_action_callback('close') { |_c| @dialog.close }
      @dialog.set_file(File.join(EXTENSION_ROOT, 'ui', 'hatch.html'))
      @dialog.show
    end

    def self.js(fn, data)
      @dialog.execute_script("#{fn}(#{JSON.generate(data)})") if @dialog
    end

    def self.swatch(spec)
      file = spec['image'] || AISketchBridge.hatch_file(spec['pattern'], AISketchBridge.hex_rgb(spec['background']), AISketchBridge.hex_rgb(spec['line']))
      mime = file =~ /\.jpe?g\z/i ? 'image/jpeg' : 'image/png'
      "data:#{mime};base64,#{Base64.strict_encode64(File.binread(file))}"
    rescue StandardError
      ''
    end

    def self.state
      model = Sketchup.active_model
      planes = model.entities.grep(Sketchup::SectionPlane)
      hatched = AISketchBridge.sections_with_faces(model)
      active = model.entities.active_section_plane
      too_large = false
      cut = begin
        AISketchBridge.section_cut_keys(model, planes)
      rescue ArgumentError
        too_large = true
        {}
      end
      unkeyed = cut.key?(nil) ? cut.delete(nil)['parts'] : 0
      AISketchBridge.key_tags_in_use(model, ['m_']).each_key do |tag|
        cut[tag] ||= { 'tag' => tag, 'material' => nil, 'from_m_tag' => true, 'parts' => 0, 'sections' => [] }
      end
      saved = AISketchBridge.hatch_settings(model)
      # m_* tags first, as they decide the cut wherever they are used; then the rest by name.
      keys = cut.keys.sort_by { |k| [cut[k]['from_m_tag'] ? 0 : 1, k.downcase] }
      rows = keys.map do |key|
        spec = AISketchBridge.hatch_spec(model, key)
        info = cut[key]
        { 'key' => key, 'spec' => spec, 'auto_pattern' => AISketchBridge.hatch_pattern_for(key, model),
          'custom' => saved['materials'].key?(key), 'swatch' => swatch(spec),
          'tag' => info['tag'], 'material' => info['material'], 'from_m_tag' => info['from_m_tag'],
          'parts' => info['parts'], 'cut_by' => info['sections'] }
      end
      # A section drawn by hand is ticked only while it is the active one: others may already carry
      # hatches from another extension.
      sections = planes.map do |sp|
        { 'id' => sp.persistent_id.to_s, 'name' => sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name,
          'hatched' => hatched.include?(sp), 'active' => sp == active, 'on' => hatched.include?(sp) || sp == active,
          'scale' => sp.get_attribute(SECTION_DICT, 'scale') }
      end
      { 'rows' => rows, 'patterns' => HATCH_PATTERNS, 'fills' => SECTION_FILLS, 'sections' => sections,
        'nested_sections' => AISketchBridge.nested_section_count(model), 'cut_line_mm' => CUT_LINE_MM,
        'unkeyed_parts' => unkeyed, 'too_large' => too_large, 'default_fill' => saved['default_fill'] || 'hatch' }
    end

    def self.push_state
      js('setState', state)
    end

    def self.preview(row)
      model = Sketchup.active_model
      spec = AISketchBridge.hatch_spec(model, row['key']).merge(AISketchBridge.clean_hatch_override(row['key'], row['spec'] || {}))
      js('setSwatch', { 'key' => row['key'], 'swatch' => swatch(spec) })
    rescue ArgumentError => e
      js('showError', e.message)
    end

    def self.pick_image(key)
      path = UI.openpanel('Hatch image for ' + key.to_s, '', 'Images|*.png;*.jpg;*.jpeg||')
      return unless path && File.file?(path)

      dir = File.join(HATCH_DIR, 'custom')
      FileUtils.mkdir_p(dir)
      dest = File.join(dir, "#{key.to_s.gsub(/[^\w-]/, '_')}_#{File.mtime(path).to_i}#{File.extname(path).downcase}")
      FileUtils.cp(path, dest)
      js('setImage', { 'key' => key, 'image' => dest })
    end

    # data: { default_fill, sections: [{id, scale}], cut_line_mm, rows: [{key, reset, spec:{pattern, scale_mm, background, line, fill, image}}] }
    def self.apply(data)
      model = Sketchup.active_model
      overrides = {}
      Array(data['rows']).each do |row|
        overrides[row['key']] = row['reset'] ? nil : AISketchBridge.clean_hatch_override(row['key'], row['spec'] || {})
      end
      default_fill = data['default_fill']
      raise ArgumentError, 'Unknown fill.' if default_fill && !SECTION_FILLS.include?(default_fill)

      pens = Array(data['sections']).to_h do |s|
        [s['id'].to_s, s['scale'] ? { 'scale' => s['scale'], 'cut_line_mm' => data['cut_line_mm'] || CUT_LINE_MM } : {}]
      end
      pens.each_value { |request| AISketchBridge.section_pen(request) }
      planes = model.entities.grep(Sketchup::SectionPlane).select { |sp| pens.key?(sp.persistent_id.to_s) }

      model.start_operation('Section Hatch', true)
      begin
        AISketchBridge.save_hatch_overrides(model, overrides)
        if default_fill
          s = AISketchBridge.hatch_settings(model)
          s['default_fill'] = default_fill
          model.set_attribute(HATCH_SETTINGS_DICT, 'settings', JSON.generate(s))
        end
        no_scene = []
        empty = []
        warnings = []
        cut_lines = {}
        planes.each do |sp|
          AISketchBridge.store_section_pen(sp, AISketchBridge.section_pen(pens[sp.persistent_id.to_s], sp))
          result = AISketchBridge.rebuild_section(model, sp, default_fill || sp.get_attribute(SECTION_DICT, 'fill') || 'hatch')
          empty << sp.name if result['empty_cut']
          cut_lines[sp] = result['cut_line_mm']
          no_scene << (sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name) if result['shown_in_scenes'] == [] && model.pages.count.positive?
        end
        model.commit_operation
        cut_lines.each { |sp, outlined| warnings << AISketchBridge.cut_look(model, sp, outlined)['style_warning'] }
        warnings.compact!
        push_state
        note = no_scene.empty? ? '' : " No scene shows #{no_scene.join(', ')} yet: turn on the tag SF-<section name> in its scene and update that scene."
        note += " Nothing visible is cut by #{empty.join(', ')}." unless empty.empty?
        note += " #{warnings.first}" unless warnings.empty?
        js('showDone', "Updated #{planes.size} section(s). Ctrl+Z undoes it, except the style given to a scene.#{note}")
      rescue StandardError => e
        model.abort_operation
        js('showError', e.message)
      end
    rescue ArgumentError => e
      js('showError', e.message)
    end
  end

  def self.open_section_hatch
    HatchDialog.open
  end
end
