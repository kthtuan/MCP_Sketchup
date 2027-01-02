require 'json'

module AISketchBridge
  ROOT = File.join(Dir.home, '.ai_sketch_bridge') unless defined?(ROOT)
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[MATERIALS_DIR ALLOWED_TEXTURE_EXT GITHUB_REPO].each { |c| remove_const(c) if const_defined?(c, false) }
  MATERIALS_DIR = File.join(ROOT, 'materials')
  ALLOWED_TEXTURE_EXT = %w[.png .jpg .jpeg .bmp .tif .tiff .webp].freeze
  GITHUB_REPO = 'kthtuan/MCP_Sketchup'.freeze

  def self.validate_visible_name(value, label: 'Name')
    unless value.is_a?(String) && (1..64).cover?(value.size) && !value.strip.empty? && !value.match?(/[[:cntrl:]]/)
      raise ArgumentError, "#{label} must be 1–64 visible characters."
    end
    value
  end

  def self.safe_texture_path(filename)
    unless filename.is_a?(String) && (1..128).cover?(filename.size) && !filename.match?(/[[:cntrl:]]/)
      raise ArgumentError, 'Texture filename must be 1–128 visible characters.'
    end
    if filename.include?('/') || filename.include?('\\') || filename.include?('..') || File.basename(filename) != filename
      raise ArgumentError, 'Texture must be a plain filename inside ~/.ai_sketch_bridge/materials/.'
    end
    ext = File.extname(filename).downcase
    unless ALLOWED_TEXTURE_EXT.include?(ext)
      raise ArgumentError, "Unsupported texture extension '#{ext}'. Use PNG, JPG, BMP, TIF or WEBP."
    end
    path = File.join(MATERIALS_DIR, filename)
    raise ArgumentError, "Texture file not found in #{MATERIALS_DIR}: #{filename}" unless File.file?(path)
    raise ArgumentError, 'Texture symlinks are not allowed.' if File.symlink?(path)

    path
  end

  def self.validate_rgb(rgb)
    unless rgb.is_a?(Array) && rgb.size == 3 && rgb.all? { |c| c.is_a?(Integer) && c.between?(0, 255) }
      raise ArgumentError, 'RGB requires three integer channels in the range 0–255.'
    end
    rgb
  end

  def self.validate_material_spec(spec, fallback_rgb: nil)
    if spec.nil?
      return nil unless fallback_rgb

      return { rgb: validate_rgb(fallback_rgb) }
    end
    raise ArgumentError, 'material must be an object.' unless spec.is_a?(Hash)

    name = spec['name'] ? validate_visible_name(spec['name'], label: 'Material name') : nil
    rgb = spec['rgb'] ? validate_rgb(spec['rgb']) : (fallback_rgb ? validate_rgb(fallback_rgb) : nil)
    texture_path = spec['texture'] ? safe_texture_path(spec['texture']) : nil
    name ||= File.basename(spec['texture'], File.extname(spec['texture']))[0, 64] if spec['texture']

    size_mm = nil
    if spec['size_mm']
      sz = spec['size_mm']
      unless sz.is_a?(Array) && sz.size == 2 && sz.all? { |n| n.is_a?(Numeric) && n.finite? && n.between?(1, 1_000_000) }
        raise ArgumentError, 'material.size_mm requires two numbers [width_mm, height_mm] between 1 and 1000000.'
      end
      size_mm = sz
    end

    if spec['pattern']
      raise ArgumentError, 'Give material.pattern or material.texture, not both; the size of a pattern goes inside it.' if spec['texture'] || spec['size_mm']

      pattern = SurfacePattern.spec(spec['pattern'], rgb)
      validate_rgb(pattern[:joint_rgb])
      name ||= SurfacePattern.name(pattern)
      texture_path = pattern_file(pattern)
      size_mm = SurfacePattern.repeat_mm(pattern)
    end

    alpha = nil
    if spec.key?('alpha') && !spec['alpha'].nil?
      a = spec['alpha']
      unless a.is_a?(Numeric) && a.finite? && a.between?(0.0, 1.0)
        raise ArgumentError, 'material.alpha must be a number between 0.0 and 1.0.'
      end
      alpha = a.to_f
    end

    if name.nil? && rgb.nil? && texture_path.nil?
      raise ArgumentError, 'material requires at least one of name, rgb, texture, or pattern.'
    end

    { name: name, rgb: rgb, texture_path: texture_path, size_mm: size_mm, alpha: alpha, pattern: !spec['pattern'].nil? }
  end

  def self.apply_material_spec(model, entity, mat_spec)
    return unless mat_spec

    if mat_spec[:name].nil? && mat_spec[:texture_path].nil? && mat_spec[:alpha].nil? && mat_spec[:rgb]
      entity.material = Sketchup::Color.new(*mat_spec[:rgb])
      return
    end

    mat_name = mat_spec[:name] || 'AI_Material'
    existed = !model.materials[mat_name].nil?
    mat = model.materials[mat_name] || model.materials.add(mat_name)

    if mat_spec[:texture_path]
      look = [mat_spec[:texture_path], *mat_spec[:size_mm]].join('|')
      # Many parts of one call share a material: load its picture once.
      if mat.texture.nil? || mat.get_attribute('AISketchBridge', 'texture_look') != look
        mat.texture = mat_spec[:texture_path]
        if mat.texture && mat_spec[:size_mm]
          mat.texture.size = [mat_spec[:size_mm][0].mm, mat_spec[:size_mm][1].mm]
        end
        mat.set_attribute('AISketchBridge', 'texture_look', look)
      end
    elsif mat_spec[:rgb] && (!existed || mat.texture.nil? || mat.get_attribute('AISketchBridge', 'texture_look'))
      # A picture that came with the file stays; one that was put on from here goes with the new colour.
      mat.texture = nil if mat.texture
      mat.delete_attribute('AISketchBridge', 'texture_look')
      mat.color = Sketchup::Color.new(*mat_spec[:rgb])
    end

    mat.alpha = mat_spec[:alpha] unless mat_spec[:alpha].nil?
    entity.material = mat
    lay_on_slopes(entity, mat, mat_spec[:pattern] ? mat_spec[:size_mm] : nil)
  end

  # On a slope the group's origin says nothing: every slope of a roof gets whole pieces from its own eave. Upright and level
  # faces take the material of the group, so that painting the group still changes them.
  def self.lay_on_slopes(entity, mat, size)
    return unless entity.respond_to?(:definition)

    entity.definition.entities.grep(Sketchup::Face).each do |f|
      if size && f.normal.z.abs.between?(0.02, 0.98)
        right = Z_AXIS.cross(f.normal).normalize
        up = f.normal.cross(right).normalize
        ends = f.vertices.map(&:position)
        first = ends[0]
        left, low = [right, up].map { |axis| ends.map { |p| (p - first).dot(axis) }.min }
        from = first.offset(right, left).offset(up, low)
        f.position_material(mat, [from, [0, 0, 1], from.offset(right, size[0].mm), [1, 0, 1], from.offset(up, size[1].mm), [0, 1, 1]].map { |p| p.is_a?(Array) ? Geom::Point3d.new(*p) : p }, true)
        f.set_attribute('AISketchBridge', 'laid', true)
      elsif f.get_attribute('AISketchBridge', 'laid')
        f.material = nil
        f.delete_attribute('AISketchBridge', 'laid')
      end
    end
  end

  def self.resolve_parent_entities(model, parent_group_name)
    return model.entities if parent_group_name.nil?

    name = validate_visible_name(parent_group_name, label: 'parent_group')
    existing = model.entities.grep(Sketchup::Group).find { |g| g.name == name }
    return existing.entities if existing

    parent = model.entities.add_group
    parent.name = name
    parent.entities
  end

  def self.apply_tag(model, entity, tag_name)
    return if tag_name.nil?

    name = validate_visible_name(tag_name, label: 'tag')
    layer = tag_layer(model, name) || tag_layer!(model, name).tap { |l| (rgb = material_tag_rgb(name)) && l.color = Sketchup::Color.new(*rgb) }
    entity.layer = layer
  end

  # The colour of a material tag in the tag set of setup_tags. Left to SketchUp a new tag has any colour, and cut faces take it over.
  def self.material_tag_rgb(name)
    return unless name.start_with?('m_') && defined?(IFC_BIM_FOLDERS)

    tags = IFC_BIM_FOLDERS.flat_map { |f| f['tags'] }.select { |t| t['name'].to_s.start_with?('m_') }
    (tags.find { |t| t['name'] == name } || tags.find { |t| t['name'][/\A[^#]+/] == name[/\A[^#]+/] })&.fetch('rgb', nil)
  end

  def self.list_materials(model)
    model_mats = model.materials.map do |m|
      c = m.color
      {
        'name' => m.name,
        'display_name' => m.display_name,
        'has_texture' => !m.texture.nil?,
        'color_rgb' => c ? [c.red, c.green, c.blue] : nil,
        'alpha' => m.alpha.round(3)
      }
    end
    textures = []
    if Dir.exist?(MATERIALS_DIR)
      Dir.children(MATERIALS_DIR).sort.each do |entry|
        full = File.join(MATERIALS_DIR, entry)
        next unless File.file?(full) && !File.symlink?(full)
        next unless ALLOWED_TEXTURE_EXT.include?(File.extname(entry).downcase)

        textures << entry
      end
    end
    {
      'materials_dir' => MATERIALS_DIR,
      'model_materials' => model_mats,
      'library_textures' => textures
    }
  end

  def self.apply_materials(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    assignments = request.fetch('assignments')
    unless assignments.is_a?(Array) && (1..64).cover?(assignments.size)
      raise ArgumentError, 'Provide 1–64 material assignments.'
    end

    parts = collect_instances_with_tr(model.entities).map(&:first).uniq
    by_id = {}
    by_name = Hash.new { |h, k| h[k] = [] }
    parts.each do |g|
      by_id[g.persistent_id.to_s] = g
      by_name[g.name] << g unless g.name.empty?
    end

    resolved = assignments.map do |item|
      raise ArgumentError, 'Each assignment must be an object.' unless item.is_a?(Hash)

      targets = []
      if item['target_id']
        g = by_id[item['target_id'].to_s]
        raise ArgumentError, "Group ID not found: #{item['target_id']}" unless g
        targets << g
      elsif item['target_name']
        tname = validate_visible_name(item['target_name'], label: 'target_name')
        matches = by_name[tname]
        raise ArgumentError, "Group name not found: #{tname}" if matches.empty?
        targets.concat(matches)
      else
        raise ArgumentError, 'Each assignment requires target_id or target_name.'
      end

      mat_spec = validate_material_spec(item['material'])
      tag_name = item['tag'] ? validate_visible_name(item['tag'], label: 'tag') : nil
      { targets: targets, mat_spec: mat_spec, tag: tag_name, label: item['target_name'] || item['target_id'].to_s }
    end

    preview_lines = resolved.take(15).map do |r|
      mat_label = r[:mat_spec][:name] || (r[:mat_spec][:rgb] ? "RGB(#{r[:mat_spec][:rgb].join(',')})" : 'Material')
      tex_note = r[:mat_spec][:texture_path] ? " [#{File.basename(r[:mat_spec][:texture_path])}]" : ''
      "#{r[:label]} -> #{mat_label}#{tex_note}"
    end
    preview_lines << "... (+#{resolved.size - 15} more)" if resolved.size > 15
    model_name = model.title.empty? ? 'Untitled' : model.title
    choice = confirm_edit("Apply materials in #{model_name}?\n\n#{preview_lines.join("\n")}") ? IDYES : IDNO
    raise 'User declined in SketchUp.' unless choice == IDYES

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    updated_ids = []
    model.start_operation('Apply Materials', true)
    begin
      resolved.each do |r|
        r[:targets].each do |g|
          apply_material_spec(model, g, r[:mat_spec])
          apply_tag(model, g, r[:tag]) if r[:tag]
          updated_ids << g.persistent_id.to_s
        end
      end
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    { 'updated_count' => updated_ids.size, 'updated_ids' => updated_ids }
  end

  def self.group_entities(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)

    group_name = validate_visible_name(request.fetch('group_name'), label: 'group_name')
    target_ids = request['target_ids']
    target_names = request['target_names']
    tag_name = request['tag'] ? validate_visible_name(request['tag'], label: 'tag') : nil
    as_component = request['as_component'] == true
    path_segments = validate_parent_path(request['parent_group'], request['parent_path'])

    if target_ids.nil? && target_names.nil?
      raise ArgumentError, 'Provide target_ids or target_names.'
    end

    id_set = target_ids ? target_ids.map(&:to_s) : []
    name_set = target_names ? target_names.map { |n| validate_visible_name(n, label: 'target_name') } : []
    raise ArgumentError, 'Provide 1–128 targets to group.' unless (1..128).cover?(id_set.size + name_set.size)

    source_entities = path_segments ? resolve_parent_path_entities(model, path_segments) : model.entities
    matched = source_entities.select do |e|
      id_set.include?(e.persistent_id.to_s) || (e.respond_to?(:name) && name_set.include?(e.name))
    end
    raise ArgumentError, 'No matching entities found in target context to group.' if matched.empty?

    kind_label = as_component ? 'Component' : 'Group'
    model_name = model.title.empty? ? 'Untitled' : model.title
    choice = confirm_edit("Wrap #{matched.size} entities into #{kind_label} '#{group_name}' in #{model_name}?") ? IDYES : IDNO
    raise 'User declined in SketchUp.' unless choice == IDYES

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    result_entity = nil
    edit_operation(model, "Create #{kind_label}") do
      if source_entities == model.entities
        new_group = source_entities.add_group(matched)
        new_group.name = group_name
        if as_component
          comp = new_group.to_component
          comp.definition.name = group_name
          comp.name = group_name
          result_entity = comp
        else
          result_entity = new_group
        end
      else
        # SketchUp Ruby API does not reliably support Entities#add_group(array)
        # outside model.active_entities. Rebuild safely inside the nested context.
        unless matched.all? { |e| e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance) }
          raise ArgumentError, 'Nested parent_path grouping only supports Group and ComponentInstance targets.'
        end

        if as_component
          defn = model.definitions.add(group_name)
          matched.each do |e|
            copy = defn.entities.add_instance(e.definition, e.transformation)
            copy.name = e.name unless e.name.empty?
            copy.material = e.material if e.material
            copy.layer = e.layer if e.layer
          end
          result_entity = source_entities.add_instance(defn, Geom::Transformation.new)
          result_entity.name = group_name
        else
          new_group = source_entities.add_group
          new_group.name = group_name
          matched.each do |e|
            copy = new_group.entities.add_instance(e.definition, e.transformation)
            copy.name = e.name unless e.name.empty?
            copy.material = e.material if e.material
            copy.layer = e.layer if e.layer
          end
          result_entity = new_group
        end
        matched.each { |e| e.erase! if e.valid? }
      end
      apply_tag(model, result_entity, tag_name) if tag_name
    end
    {
      'group_id' => result_entity.persistent_id.to_s,
      'group_name' => group_name,
      'type' => kind_label,
      'grouped_count' => matched.size
    }
  end
end
