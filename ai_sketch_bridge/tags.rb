require 'csv'
require 'json'
require 'rexml/document'
require 'zlib'

module AISketchBridge
  TAG_PRESETS = {
    'kts_bim_ifc' => [
      {
        'name' => '00 Info & Grids',
        'tags' => [
          { 'name' => '!grid', 'rgb' => [186, 0, 204], 'dash' => 'Long-dash dash' },
          { 'name' => '!dimension', 'rgb' => [68, 84, 204] },
          { 'name' => '!annotation', 'rgb' => [177, 154, 120] },
          { 'name' => '!label', 'rgb' => [186, 0, 255] },
          { 'name' => '!space', 'rgb' => [255, 84, 84] },
          { 'name' => '!zone', 'rgb' => [0, 102, 153] },
          { 'name' => '!opening', 'rgb' => [102, 68, 0] },
          { 'name' => '#2d_graphic', 'rgb' => [0, 153, 135] },
          { 'name' => '#proxy', 'rgb' => [204, 68, 0] },
          { 'name' => 'edge_bold', 'rgb' => [0, 0, 204] },
          { 'name' => 'edge_medium', 'rgb' => [255, 102, 0] },
          { 'name' => 'edge_thin', 'rgb' => [255, 68, 0] },
          { 'name' => 'edge_center', 'rgb' => [255, 186, 0], 'dash' => 'Long-dash dash' },
          { 'name' => 'edge_dash', 'rgb' => [255, 0, 204], 'dash' => 'Short dash' }
        ]
      },
      {
        'name' => '01 Status',
        'tags' => [
          { 'name' => '@existing', 'rgb' => [128, 128, 128] },
          { 'name' => '@demolition', 'rgb' => [220, 50, 47], 'dash' => 'Short dash' },
          { 'name' => '@new', 'rgb' => [46, 158, 92] },
          { 'name' => '@reuse', 'rgb' => [38, 139, 210] },
          { 'name' => '@temporary', 'rgb' => [181, 137, 0], 'dash' => 'Short dash' }
        ]
      },
      {
        'name' => '02 Site',
        'tags' => [
          { 'name' => '2. SITE', 'rgb' => [120, 150, 90] },
          { 'name' => '2. BUILDING', 'rgb' => [90, 110, 140] },
          { 'name' => '2. PROPERTY', 'rgb' => [200, 60, 60], 'dash' => 'Long-dash dash' }
        ]
      },
      {
        'name' => '03 Storeys',
        'tags' => [
          { 'name' => '3. LEVEL BF', 'rgb' => [100, 100, 115] },
          { 'name' => '3. LEVEL 1', 'rgb' => [65, 130, 195] },
          { 'name' => '3. LEVEL 2', 'rgb' => [85, 155, 210] },
          { 'name' => '3. LEVEL 3', 'rgb' => [110, 175, 225] },
          { 'name' => '3. LEVEL ROOF', 'rgb' => [160, 110, 85] }
        ]
      },
      {
        'name' => '04 Architecture',
        'tags' => [
          { 'name' => 'A. WALL', 'rgb' => [204, 102, 38] },
          { 'name' => 'A. CURTAIN WALL', 'rgb' => [90, 180, 220] },
          { 'name' => 'A. DOOR', 'rgb' => [180, 120, 60] },
          { 'name' => 'A. WINDOW', 'rgb' => [110, 190, 230] },
          { 'name' => 'A. STAIR', 'rgb' => [160, 130, 95] },
          { 'name' => 'A. RAILING', 'rgb' => [120, 120, 130] },
          { 'name' => 'A. ROOF', 'rgb' => [150, 75, 60] },
          { 'name' => 'A. SHADING', 'rgb' => [190, 150, 90] },
          { 'name' => 'A. FINISHING WALL', 'rgb' => [225, 195, 150] },
          { 'name' => 'A. FINISHING FLOOR', 'rgb' => [185, 175, 160] },
          { 'name' => 'A. FINISHING CEILING', 'rgb' => [235, 235, 235] }
        ]
      },
      {
        'name' => '05 Interior',
        'tags' => [
          { 'name' => 'I. FURNITURE', 'rgb' => [165, 115, 70] },
          { 'name' => 'I. PARTITION', 'rgb' => [210, 165, 120] },
          { 'name' => 'I. COVERING', 'rgb' => [195, 175, 145] },
          { 'name' => 'I. DECORATION', 'rgb' => [195, 130, 155] },
          { 'name' => 'I. EQUIPMENT', 'rgb' => [110, 145, 165] },
          { 'name' => 'Q. SANITARY', 'rgb' => [100, 175, 215] }
        ]
      },
      {
        'name' => '06 Structure',
        'tags' => [
          { 'name' => 'S. FOOTING', 'rgb' => [110, 110, 110] },
          { 'name' => 'S. COLUMN', 'rgb' => [140, 140, 140] },
          { 'name' => 'S. BEAM', 'rgb' => [155, 155, 155] },
          { 'name' => 'S. SLAB', 'rgb' => [175, 175, 175] }
        ]
      },
      {
        'name' => '07 MEPF',
        'tags' => [
          { 'name' => 'E. LIGHT FIXTURE', 'rgb' => [245, 200, 60] },
          { 'name' => 'M. AIR TERMINAL', 'rgb' => [70, 170, 190] },
          { 'name' => 'P. PIPE SEGMENT', 'rgb' => [50, 125, 210] },
          { 'name' => 'F. FIRE SUPPRESSION', 'rgb' => [225, 45, 45] }
        ]
      },
      {
        'name' => '08 Materials',
        'tags' => [
          { 'name' => 'm_brick#1', 'rgb' => [250, 110, 110] },
          { 'name' => 'm_brick#2', 'rgb' => [195, 124, 93] },
          { 'name' => 'm_ceiling', 'rgb' => [240, 240, 240] },
          { 'name' => 'm_ceramic', 'rgb' => [215, 190, 175] },
          { 'name' => 'm_cladding', 'rgb' => [180, 165, 150] },
          { 'name' => 'm_concrete#1', 'rgb' => [128, 128, 128] },
          { 'name' => 'm_concrete#2', 'rgb' => [192, 192, 192] },
          { 'name' => 'm_earth', 'rgb' => [130, 100, 75] },
          { 'name' => 'm_fabric', 'rgb' => [235, 225, 215] },
          { 'name' => 'm_fill', 'rgb' => [180, 165, 145] },
          { 'name' => 'm_flooring', 'rgb' => [205, 195, 180] },
          { 'name' => 'm_frame', 'rgb' => [145, 145, 145] },
          { 'name' => 'm_glass', 'rgb' => [130, 210, 255] },
          { 'name' => 'm_gypsum', 'rgb' => [245, 245, 245] },
          { 'name' => 'm_insulation', 'rgb' => [225, 200, 130] },
          { 'name' => 'm_metal', 'rgb' => [192, 192, 192] },
          { 'name' => 'm_others', 'rgb' => [170, 170, 170] },
          { 'name' => 'm_plastic', 'rgb' => [230, 230, 230] },
          { 'name' => 'm_rhs', 'rgb' => [115, 125, 135] },
          { 'name' => 'm_roofing', 'rgb' => [150, 90, 80] },
          { 'name' => 'm_sand', 'rgb' => [215, 195, 155] },
          { 'name' => 'm_screed', 'rgb' => [184, 184, 181] },
          { 'name' => 'm_stone', 'rgb' => [213, 214, 212] },
          { 'name' => 'm_water', 'rgb' => [75, 165, 225] },
          { 'name' => 'm_wood', 'rgb' => [145, 105, 65] }
        ]
      }
    ].freeze,

    'vbo_storey' => [
      {
        'name' => 'VBO-Storeys',
        'tags' => [
          { 'name' => '3_00-BF', 'rgb' => [100, 100, 115] },
          { 'name' => '3_01-GF', 'rgb' => [65, 130, 195] },
          { 'name' => '3_03-1F', 'rgb' => [85, 155, 210] },
          { 'name' => '3_04-2F', 'rgb' => [110, 175, 225] },
          { 'name' => '3_13-TF', 'rgb' => [135, 190, 235] },
          { 'name' => '3_99-RF', 'rgb' => [160, 110, 85] }
        ]
      },
      {
        'name' => 'VBO-Structure',
        'tags' => [
          { 'name' => '4_struc_column', 'rgb' => [140, 140, 140] },
          { 'name' => '4_struc_beam', 'rgb' => [155, 155, 155] },
          { 'name' => '4_struc_slab', 'rgb' => [175, 175, 175] },
          { 'name' => '4_brick_wall', 'rgb' => [215, 105, 85] },
          { 'name' => '4_struc_stair', 'rgb' => [165, 135, 100] }
        ]
      },
      {
        'name' => 'VBO-Finishing',
        'tags' => [
          { 'name' => '7_finishing_wall', 'rgb' => [225, 195, 150] },
          { 'name' => '7_finishing_floor', 'rgb' => [185, 175, 160] },
          { 'name' => '7_finishing_ceiling', 'rgb' => [235, 235, 235] },
          { 'name' => '7_finishing_door', 'rgb' => [180, 120, 60] },
          { 'name' => '7_finishing_furniture', 'rgb' => [165, 115, 70] },
          { 'name' => '7_finishing_sanitary', 'rgb' => [100, 175, 215] }
        ]
      },
      {
        'name' => 'VBO-Millwork',
        'tags' => [
          { 'name' => 'KEO DONG', 'rgb' => [155, 115, 75] },
          { 'name' => 'KEO', 'rgb' => [220, 140, 55] },
          { 'name' => 'm_wood', 'rgb' => [145, 105, 65] }
        ]
      },
      {
        'name' => 'VBO-2D',
        'tags' => [
          { 'name' => 'A-Grid', 'rgb' => [186, 0, 204], 'dash' => 'Long-dash dash' },
          { 'name' => 'A-Door Swing', 'rgb' => [0, 153, 135], 'dash' => 'Short dash' },
          { 'name' => 'A-Level', 'rgb' => [68, 84, 204] },
          { 'name' => 'X-CAD', 'rgb' => [160, 160, 160] }
        ]
      }
    ].freeze,

    'aia_arch' => [
      {
        'name' => 'A-Architectural',
        'tags' => [
          { 'name' => 'A-WALL', 'rgb' => [204, 102, 38] },
          { 'name' => 'A-DOOR', 'rgb' => [180, 120, 60] },
          { 'name' => 'A-GLAZ', 'rgb' => [110, 190, 230] },
          { 'name' => 'A-CLNG', 'rgb' => [225, 225, 225] },
          { 'name' => 'A-FLOR', 'rgb' => [185, 175, 160] },
          { 'name' => 'A-STAIR', 'rgb' => [160, 130, 95] },
          { 'name' => 'A-ROOF', 'rgb' => [150, 75, 60] }
        ]
      },
      {
        'name' => 'I-Interior',
        'tags' => [
          { 'name' => 'I-FURN', 'rgb' => [165, 115, 70] },
          { 'name' => 'I-WALL', 'rgb' => [215, 170, 125] },
          { 'name' => 'I-CLNG', 'rgb' => [235, 235, 235] },
          { 'name' => 'I-FLOR', 'rgb' => [195, 185, 165] }
        ]
      },
      {
        'name' => 'S-Structural',
        'tags' => [
          { 'name' => 'S-COLS', 'rgb' => [140, 140, 140] },
          { 'name' => 'S-BEAM', 'rgb' => [155, 155, 155] },
          { 'name' => 'S-SLAB', 'rgb' => [175, 175, 175] },
          { 'name' => 'S-FNDN', 'rgb' => [110, 110, 110] }
        ]
      },
      {
        'name' => 'A-Annotation',
        'tags' => [
          { 'name' => 'A-GRID', 'rgb' => [186, 0, 204], 'dash' => 'Long-dash dash' },
          { 'name' => 'A-ANNO-DIMS', 'rgb' => [68, 84, 204] },
          { 'name' => 'A-ANNO-NOTE', 'rgb' => [177, 154, 120] },
          { 'name' => 'A-ANNO-SYMB', 'rgb' => [0, 153, 135] }
        ]
      }
    ].freeze
  }.freeze

  def self.parse_tag_color(raw)
    return nil if raw.nil?

    if raw.is_a?(Array) && raw.length >= 3
      rgb = raw[0, 3].map { |v| [[v.to_i, 0].max, 255].min }
      return Sketchup::Color.new(rgb[0], rgb[1], rgb[2])
    end

    text = raw.to_s.strip
    return nil if text.empty? || text == '<>'

    if text =~ /Color\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/i
      return Sketchup::Color.new(
        [[Regexp.last_match(1).to_i, 0].max, 255].min,
        [[Regexp.last_match(2).to_i, 0].max, 255].min,
        [[Regexp.last_match(3).to_i, 0].max, 255].min
      )
    end

    if text =~ /\A#?([0-9a-f]{6})\z/i
      hex = Regexp.last_match(1)
      return Sketchup::Color.new(hex[0, 2].to_i(16), hex[2, 2].to_i(16), hex[4, 2].to_i(16))
    end

    if text =~ /\A(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\z/
      return Sketchup::Color.new(
        [[Regexp.last_match(1).to_i, 0].max, 255].min,
        [[Regexp.last_match(2).to_i, 0].max, 255].min,
        [[Regexp.last_match(3).to_i, 0].max, 255].min
      )
    end

    nil
  end

  def self.find_line_style(model, dash_name)
    return nil unless model.respond_to?(:line_styles)

    name = dash_name.to_s.strip
    return nil if name.empty? || name.casecmp('default').zero? || name == '<>'

    styles = model.line_styles
    direct = styles[name]
    return direct if direct

    lower = name.downcase
    styles.each do |st|
      return st if st.name.to_s.downcase == lower
    end
    styles.each do |st|
      return st if st.name.to_s.downcase.include?(lower) || lower.include?(st.name.to_s.downcase)
    end
    nil
  end

  def self.find_or_create_tag_folder(layers, folder_name)
    return [nil, false] unless layers.respond_to?(:add_folder) && layers.respond_to?(:folders)

    clean = folder_name.to_s.strip
    return [nil, false] if clean.empty?

    existing = layers.folders.find { |f| f.name == clean }
    return [existing, false] if existing

    [layers.add_folder(clean), true]
  end

  def self.parse_tag_rows_to_folders(rows)
    folders = []
    current = nil
    header_seen = false
    color_col = 1
    dash_col = 2

    rows.each do |row|
      cells = row.map { |c| c.to_s.strip }
      next if cells.empty? || cells[0].empty?

      first = cells[0]
      if !header_seen && %w[name tag aia\ layer].include?(first.downcase)
        header_seen = true
        cells.each_with_index do |h, idx|
          hl = h.downcase
          color_col = idx if hl == 'color' || hl == 'rgb'
          dash_col = idx if hl == 'dashes' || hl == 'dash' || hl == 'line_style'
        end
        next
      end

      if first.start_with?('<') || (cells[1] && cells[1] == '<>')
        fname = first.sub(/\A<>\s*/, '').strip
        fname = first if fname.empty?
        current = { 'name' => fname, 'tags' => [] }
        folders << current
        next
      end

      unless current
        current = { 'name' => '', 'tags' => [] }
        folders << current
      end

      tag_entry = { 'name' => first }
      tag_entry['color'] = cells[color_col] if color_col && cells[color_col] && !cells[color_col].empty?
      tag_entry['dash'] = cells[dash_col] if dash_col && cells[dash_col] && !cells[dash_col].empty?
      current['tags'] << tag_entry
    end

    folders.reject { |f| f['tags'].empty? }
  end

  # Minimal pure-Ruby ZIP reader (Central Directory) to read .xlsx XML entries with zero external gems.
  def self.read_zip_entries(zip_path)
    data = File.binread(zip_path)
    eocd = data.rindex("PK\x05\x06".b)
    raise ArgumentError, 'Invalid .xlsx archive (missing ZIP directory).' unless eocd

    cd_size, cd_offset = data[eocd + 12, 8].unpack('VV')
    entries = {}
    pos = cd_offset
    limit = cd_offset + cd_size

    while pos < limit && data[pos, 4] == "PK\x01\x02".b
      method, comp_size, _uncomp_size, name_len, extra_len, comment_len =
        data[pos + 10, 24].unpack('v x6 V V v v v')
      local_offset = data[pos + 42, 4].unpack1('V')
      name = data[pos + 46, name_len].force_encoding('UTF-8')
      pos += 46 + name_len + extra_len + comment_len

      next unless name == 'xl/sharedStrings.xml' || name == 'xl/worksheets/sheet1.xml'

      lh_name_len, lh_extra_len = data[local_offset + 26, 4].unpack('vv')
      payload_start = local_offset + 30 + lh_name_len + lh_extra_len
      raw = data[payload_start, comp_size]
      entries[name] = if method == 0
                        raw
                      elsif method == 8
                        Zlib::Inflate.new(-Zlib::MAX_WBITS).inflate(raw)
                      else
                        next
                      end
    end
    entries
  end

  def self.parse_xlsx_tag_file(path)
    entries = read_zip_entries(path)
    sheet_xml = entries['xl/worksheets/sheet1.xml']
    raise ArgumentError, 'No worksheet found in .xlsx file.' unless sheet_xml

    shared = []
    if entries['xl/sharedStrings.xml']
      ss_doc = REXML::Document.new(entries['xl/sharedStrings.xml'])
      ss_doc.elements.each('sst/si') do |si|
        buf = +''
        si.elements.each('.//t') { |t| buf << t.text.to_s }
        shared << buf
      end
    end

    rows = []
    sh_doc = REXML::Document.new(sheet_xml)
    sh_doc.elements.each('worksheet/sheetData/row') do |row_el|
      vals = []
      row_el.elements.each('c') do |c_el|
        v_el = c_el.elements['v']
        if v_el.nil? || v_el.text.nil?
          vals << ''
        elsif c_el.attributes['t'] == 's'
          vals << shared[v_el.text.to_i].to_s
        else
          vals << v_el.text.to_s
        end
      end
      rows << vals if vals.any? { |x| !x.strip.empty? }
    end

    parse_tag_rows_to_folders(rows)
  end

  def self.parse_tag_template_file(path)
    ext = File.extname(path).downcase
    case ext
    when '.json'
      parsed = JSON.parse(File.read(path, encoding: 'UTF-8'))
      folders = parsed.is_a?(Hash) ? parsed['folders'] : parsed
      raise ArgumentError, 'JSON file must contain a "folders" array.' unless folders.is_a?(Array)

      folders
    when '.csv'
      rows = CSV.read(path, encoding: 'bom|utf-8')
      parse_tag_rows_to_folders(rows)
    when '.xlsx'
      parse_xlsx_tag_file(path)
    else
      raise ArgumentError, "Unsupported tag template format: #{ext}. Use .xlsx, .csv, or .json."
    end
  end

  def self.setup_tags(params)
    model = Sketchup.active_model
    raise 'No active SketchUp model.' unless model

    preset = params['preset'].to_s.strip.downcase
    custom_folders = params['folders']
    folder_specs = []

    unless preset.empty?
      unless TAG_PRESETS.key?(preset)
        raise ArgumentError, "Unknown preset '#{preset}'. Available: #{TAG_PRESETS.keys.join(', ')}."
      end

      folder_specs.concat(TAG_PRESETS[preset])
    end

    if custom_folders.is_a?(Array)
      raise ArgumentError, 'folders supports at most 50 folders per call.' if custom_folders.length > 50

      folder_specs.concat(custom_folders)
    end

    raise ArgumentError, 'Provide preset ("kts_bim_ifc", "vbo_storey", "aia_arch") or a non-empty folders array.' if folder_specs.empty?

    layers = model.layers
    created_folders = 0
    created_tags = 0
    updated_tags = 0

    model.start_operation('Setup Tags', true)
    begin
      folder_specs.each do |fspec|
        next unless fspec.is_a?(Hash)

        fname = fspec['name'].to_s.strip
        tags_list = fspec['tags']
        next unless tags_list.is_a?(Array) && !tags_list.empty?

        folder_obj = nil
        unless fname.empty?
          folder_obj, was_created = find_or_create_tag_folder(layers, fname)
          created_folders += 1 if was_created
        end

        tags_list.each do |tspec|
          tname = tspec.is_a?(Hash) ? tspec['name'].to_s.strip : tspec.to_s.strip
          next if tname.empty? || tname.casecmp('untagged').zero? || tname.casecmp('layer0').zero?

          existing = layers[tname]
          if existing
            tag = existing
            updated_tags += 1
          else
            tag = layers.add(tname)
            created_tags += 1
          end

          if tspec.is_a?(Hash)
            col = parse_tag_color(tspec['rgb'] || tspec['color'])
            tag.color = col if col && tag.respond_to?(:color=)

            dash_style = find_line_style(model, tspec['dash'] || tspec['dashes'])
            tag.line_style = dash_style if dash_style && tag.respond_to?(:line_style=)
          end

          folder_obj.add_layer(tag) if folder_obj && folder_obj.respond_to?(:add_layer)
        end
      end

      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end

    {
      'preset' => preset.empty? ? nil : preset,
      'created_folders' => created_folders,
      'created_tags' => created_tags,
      'updated_tags' => updated_tags,
      'total_model_tags' => layers.size
    }
  end

  def self.load_tag_template_dialog
    choices = [
      'KTS BIM / IFC4 + Curic Materials (Full)',
      'VBO Storey & Millwork (TAHOME)',
      'AIA Architecture v3.0',
      'Import Custom File (.xlsx / .csv / .json)...'
    ]
    res = UI.inputbox(['Tag Template:'], [choices[0]], [choices.join('|')], 'AI Sketch Bridge — Load Tag Template')
    return unless res

    selected = res[0].to_s
    summary = case selected
              when choices[0]
                setup_tags({ 'preset' => 'kts_bim_ifc' })
              when choices[1]
                setup_tags({ 'preset' => 'vbo_storey' })
              when choices[2]
                setup_tags({ 'preset' => 'aia_arch' })
              else
                path = UI.openpanel('Select Tag Template (.xlsx / .csv / .json)', '', 'Tag Templates|*.xlsx;*.csv;*.json||')
                return if path.nil? || path.empty? || !File.file?(path)

                folders = parse_tag_template_file(path)
                setup_tags({ 'folders' => folders })
              end

    UI.messagebox(
      "Loaded Tag Template!\n\n" \
      "Folders created: #{summary['created_folders']}\n" \
      "Tags created: #{summary['created_tags']}\n" \
      "Tags updated: #{summary['updated_tags']}\n" \
      "Total tags in model: #{summary['total_model_tags']}"
    )
  rescue StandardError => e
    UI.messagebox("Load Tag Template failed: #{e.message}")
  end
end
