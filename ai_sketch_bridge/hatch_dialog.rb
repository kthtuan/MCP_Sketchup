require 'json'
require 'base64'
require 'fileutils'

module AISketchBridge
  # Extensions > AI Sketch Bridge > Section Hatch…: one row per key the sections cut (an m_* tag,
  # or a building tag with its material such as A-WALL · Concrete) plus every m_* tag in use, with
  # pattern, scale, background and line colour, fill and own image. Apply saves the settings in
  # the .skp and rebuilds the cut faces of every section made by this extension.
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
      planes = AISketchBridge.sections_with_faces(model)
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
      sections = planes.map { |sp| sp.name.empty? ? "Section #{sp.persistent_id}" : sp.name }
      { 'rows' => rows, 'patterns' => HATCH_PATTERNS, 'fills' => SECTION_FILLS, 'sections' => sections,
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

    # data: { default_fill, rows: [{key, reset, spec:{pattern, scale_mm, background, line, fill, image}}] }
    def self.apply(data)
      model = Sketchup.active_model
      overrides = {}
      Array(data['rows']).each do |row|
        overrides[row['key']] = row['reset'] ? nil : AISketchBridge.clean_hatch_override(row['key'], row['spec'] || {})
      end
      default_fill = data['default_fill']
      raise ArgumentError, 'Unknown fill.' if default_fill && !SECTION_FILLS.include?(default_fill)

      model.start_operation('Section Hatch', true)
      begin
        AISketchBridge.save_hatch_overrides(model, overrides)
        if default_fill
          s = AISketchBridge.hatch_settings(model)
          s['default_fill'] = default_fill
          model.set_attribute(HATCH_SETTINGS_DICT, 'settings', JSON.generate(s))
        end
        done = AISketchBridge.sections_with_faces(model).map do |sp|
          AISketchBridge.rebuild_section(model, sp, default_fill || sp.get_attribute(SECTION_DICT, 'fill') || 'hatch')
          sp.name
        end
        model.commit_operation
        push_state
        js('showDone', "Updated #{done.size} section(s). Ctrl+Z undoes it.")
      rescue StandardError => e
        model.abort_operation
        js('showError', e.message)
      end
    end
  end

  def self.open_section_hatch
    HatchDialog.open
  end
end
