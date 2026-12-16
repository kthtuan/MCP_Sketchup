require 'json'
require 'net/http'
require 'uri'
require 'tmpdir'

module AISketchBridge
  ROOT = File.join(Dir.home, '.ai_sketch_bridge') unless defined?(ROOT)
  MATERIALS_DIR = File.join(ROOT, 'materials') unless defined?(MATERIALS_DIR)
  unless defined?(ALLOWED_TEXTURE_EXT)
    ALLOWED_TEXTURE_EXT = %w[.png .jpg .jpeg .bmp .tif .tiff .webp].freeze
  end
  unless defined?(GITHUB_REPO)
    GITHUB_REPO = 'kthtuan/MCP_Sketchup'.freeze
  end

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

    alpha = nil
    if spec.key?('alpha') && !spec['alpha'].nil?
      a = spec['alpha']
      unless a.is_a?(Numeric) && a.finite? && a.between?(0.0, 1.0)
        raise ArgumentError, 'material.alpha must be a number between 0.0 and 1.0.'
      end
      alpha = a.to_f
    end

    if name.nil? && rgb.nil? && texture_path.nil?
      raise ArgumentError, 'material requires at least one of name, rgb, or texture.'
    end

    { name: name, rgb: rgb, texture_path: texture_path, size_mm: size_mm, alpha: alpha }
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
      mat.texture = mat_spec[:texture_path]
      if mat.texture && mat_spec[:size_mm]
        mat.texture.size = [mat_spec[:size_mm][0].mm, mat_spec[:size_mm][1].mm]
      end
    elsif mat_spec[:rgb] && (!existed || mat.texture.nil?)
      mat.color = Sketchup::Color.new(*mat_spec[:rgb])
    end

    mat.alpha = mat_spec[:alpha] unless mat_spec[:alpha].nil?
    entity.material = mat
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
    layer = model.layers[name] || model.layers.add(name)
    entity.layer = layer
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

  def self.collect_groups(entities, out = [])
    entities.grep(Sketchup::Group).each do |g|
      out << g
      collect_groups(g.entities, out)
    end
    out
  end

  def self.apply_materials(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    raise 'Exit group/component editing first.' if model.active_path

    assignments = request.fetch('assignments')
    unless assignments.is_a?(Array) && (1..64).cover?(assignments.size)
      raise ArgumentError, 'Provide 1–64 material assignments.'
    end

    all_groups = collect_groups(model.entities)
    by_id = {}
    by_name = Hash.new { |h, k| h[k] = [] }
    all_groups.each do |g|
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
    choice = UI.messagebox("Apply materials in #{model_name}?\n\n#{preview_lines.join("\n")}", MB_YESNO)
    raise 'User declined in SketchUp.' unless choice == IDYES

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    updated_ids = []
    model.start_operation('AI Sketch Bridge: Apply materials', true)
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
    raise 'Exit group/component editing first.' if model.active_path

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
    choice = UI.messagebox("Wrap #{matched.size} entities into #{kind_label} '#{group_name}' in #{model_name}?", MB_YESNO)
    raise 'User declined in SketchUp.' unless choice == IDYES

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    result_entity = nil
    model.start_operation("AI Sketch Bridge: Create #{kind_label}", true)
    begin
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
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    {
      'group_id' => result_entity.persistent_id.to_s,
      'group_name' => group_name,
      'type' => kind_label,
      'grouped_count' => matched.size
    }
  end

  def self.http_get_follow(url, limit = 5)
    raise 'Too many redirects.' if limit <= 0

    uri = URI.parse(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = 8
    http.read_timeout = 15
    req = Net::HTTP::Get.new(uri.request_uri)
    req['User-Agent'] = "AI-Sketch-Bridge/#{extension_version}"
    req['Accept'] = 'application/vnd.github+json'
    res = http.request(req)
    case res
    when Net::HTTPRedirection
      http_get_follow(res['location'], limit - 1)
    else
      res
    end
  end

  def self.check_for_updates
    res = http_get_follow("https://api.github.com/repos/#{GITHUB_REPO}/releases/latest")
    if res.code == '200'
      release = JSON.parse(res.body)
      tag = release['tag_name'].to_s.sub(/\Av/i, '')
      rbz_asset = (release['assets'] || []).find { |a| a['name'].to_s.downcase.end_with?('.rbz') }
      if !tag.empty? && Gem::Version.new(tag) > Gem::Version.new(extension_version)
        if rbz_asset && rbz_asset['browser_download_url']
          msg = "AI Sketch Bridge v#{tag} is available (current: v#{extension_version}).\nDownload and install now?"
          return unless UI.messagebox(msg, MB_YESNO) == IDYES

          dl = http_get_follow(rbz_asset['browser_download_url'])
          raise "Download failed (HTTP #{dl.code})." unless dl.code == '200'

          tmp_rbz = File.join(Dir.tmpdir, "AI_Sketch_Bridge_#{tag}.rbz")
          File.binwrite(tmp_rbz, dl.body)
          begin
            Sketchup.install_from_archive(tmp_rbz)
          ensure
            File.delete(tmp_rbz) if File.exist?(tmp_rbz)
          end
          reload_code!(interactive: false)
          UI.messagebox("Updated AI Sketch Bridge to v#{extension_version}!")
        else
          msg = "AI Sketch Bridge v#{tag} is available (current: v#{extension_version}). Open GitHub Releases?"
          UI.openURL("https://github.com/#{GITHUB_REPO}/releases") if UI.messagebox(msg, MB_YESNO) == IDYES
        end
        return
      else
        UI.messagebox("AI Sketch Bridge v#{extension_version} is up to date.")
        return
      end
    end

    # Fallback: check version in main branch if no GitHub Release is published yet
    raw_res = http_get_follow("https://raw.githubusercontent.com/#{GITHUB_REPO}/main/ai_sketch_bridge.rb")
    if raw_res.code == '200' && raw_res.body =~ /extension\.version\s*=\s*['"]([0-9]+\.[0-9]+\.[0-9]+)['"]/
      remote_ver = Regexp.last_match(1)
      if Gem::Version.new(remote_ver) > Gem::Version.new(extension_version)
        msg = "Version v#{remote_ver} is on GitHub main (current: v#{extension_version}). Open GitHub repo?"
        UI.openURL("https://github.com/#{GITHUB_REPO}") if UI.messagebox(msg, MB_YESNO) == IDYES
      else
        UI.messagebox("AI Sketch Bridge v#{extension_version} is up to date.")
      end
    else
      UI.messagebox("Could not check GitHub updates right now (HTTP #{res.code}).")
    end
  rescue StandardError => e
    UI.messagebox("Update check failed: #{e.message}")
  end
end
