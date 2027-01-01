require 'zlib'
require 'json'
require 'fileutils'

module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[HATCH_DIR HATCH_PX HATCH_TILE_MM SECTION_FILLS HATCH_PATTERNS HATCH_SETTINGS_DICT HATCH_RULES].each { |c| remove_const(c) if const_defined?(c, false) }
  # CAD-style hatch fills for section cut faces. Each material key gets a tiling PNG drawn here
  # (no image library needed) and a HATCH_<key> material that uses it, so the model's own
  # materials keep their 3D look. Patterns follow the usual drafting conventions: ANSI31 for
  # brick, concrete with aggregate dots, cross-hatch for blockwork, dots for plaster, zigzag for
  # insulation, grain for timber, dense pairs for steel, earth, stone and glass.
  HATCH_DIR = File.join(ROOT, 'hatches')
  HATCH_PX = 96
  HATCH_TILE_MM = 300.0
  SECTION_FILLS = %w[hatch material white black].freeze
  HATCH_PATTERNS = %w[ansi31 ansi32 ansi33 ansi37 concrete plaster insulation wood earth stone glass membrane solid].freeze
  HATCH_SETTINGS_DICT = 'ai_sketch_bridge_hatch'

  HATCH_RULES = [
    [/glass|kinh/i, 'glass'],
    [/insul|cach_nhiet|wool|foam|eps|xps/i, 'insulation'],
    [/waterproof|chong_tham|membrane|bitum/i, 'membrane'],
    [/rhs|steel|metal|thep|alu|frame|iron/i, 'ansi32'],
    [/wood|timber|board|go\b|ply|mdf/i, 'wood'],
    [/earth|soil|dat\b|fill|sand|cat\b|gravel/i, 'earth'],
    [/block|aac|gach_nhe/i, 'ansi37'],
    [/brick|gach|masonry/i, 'ansi31'],
    [/concrete|be_?tong|slab|beam|column|rc\b/i, 'concrete'],
    [/roof|\bngoi\b/i, 'ansi33'],
    [/plaster|vua|screed|gypsum|render|trat|ceiling/i, 'plaster'],
    [/stone|da\b|granite|marble|ceramic|tile/i, 'ansi33'],
    [/\AI-(CABINET|FURNITURE)/, 'wood'],
    [/\AI-/, 'solid']
  ].freeze

  # Automatic pattern for a key. A key made of a tag and a material (A-WALL · Concrete) is matched
  # on the material first, then on the whole key.
  def self.hatch_pattern_for(key, model = nil)
    mat = model ? key_material_name(model, key) : nil
    [mat, key].compact.each do |text|
      rule = HATCH_RULES.find { |re, _| text.to_s.match?(re) }
      return rule[1] if rule
    end
    'ansi31'
  end

  # ---- tiny PNG writer (RGB, 8 bit)
  def self.png_bytes(w, h, rows)
    chunk = lambda do |type, data|
      [data.bytesize].pack('N') + type + data + [Zlib.crc32(type + data)].pack('N')
    end
    raw = rows.map { |r| "\x00".b + r.pack('C*') }.join
    "\x89PNG\r\n\x1a\n".b + chunk.('IHDR', [w, h, 8, 2, 0, 0, 0].pack('NNCCCCC')) +
      chunk.('IDAT', Zlib::Deflate.deflate(raw)) + chunk.('IEND', ''.b)
  end

  def self.hatch_pixels(pattern, bg, ink)
    n = HATCH_PX
    grid = Array.new(n) { Array.new(n, false) }
    put = lambda do |x, y|
      grid[y % n][x % n] = true
    end
    diag = lambda do |step, offset = 0, width = 1|
      n.times do |y|
        n.times do |x|
          d = (x + y + offset) % step
          put.(x, y) if d < width
        end
      end
    end
    dot = lambda do |cx, cy, r|
      (-r..r).each { |dx| (-r..r).each { |dy| put.(cx + dx, cy + dy) if dx * dx + dy * dy <= r * r } }
    end
    case pattern
    when 'ansi31', 'brick' then diag.(16)
    when 'solid' then nil
    when 'concrete'
      diag.(32)
      [[8, 20, 1], [30, 6, 1], [52, 40, 2], [70, 16, 1], [84, 66, 1], [20, 72, 2], [44, 86, 1], [62, 58, 1], [12, 48, 1], [88, 34, 1]].each { |x, y, r| dot.(x, y, r) }
      [[40, 28], [76, 82], [24, 56]].each do |x, y|
        6.times { |i| put.(x + i, y); put.(x + i / 2, y - i); put.(x + 6 - i / 2, y - i) }
      end
    when 'ansi37', 'block'
      diag.(16)
      n.times { |y| n.times { |x| put.(x, y) if (x - y) % 16 == 0 } }
    when 'plaster'
      (0...n).step(8) { |y| (0...n).step(8) { |x| put.(x + ((y / 8).odd? ? 4 : 0), y) } }
    when 'ansi33', 'stone' then diag.(24); diag.(24, 4)
    when 'ansi32', 'steel' then diag.(12); diag.(12, 3)
    when 'insulation'
      (0...n).step(24) do |y0|
        n.times { |x| put.(x, y0 + (x % 24 < 12 ? x % 12 : 12 - x % 12)) }
      end
    when 'membrane' then (0...n).step(6) { |y| n.times { |x| put.(x, y) } }
    when 'wood'
      (0...n).step(12) { |y0| n.times { |x| put.(x, y0 + (4 * Math.sin(x * 2 * Math::PI / n * 2)).round) } }
    when 'earth'
      (0...n).step(24) do |y0|
        (0...n).step(24) { |x0| 3.times { |k| put.(x0 + 2, y0 + 4 + k * 4); put.(x0 + 3, y0 + 4 + k * 4); put.(x0 + 4, y0 + 4 + k * 4) } }
        (0...n).step(24) { |x0| 8.times { |k| put.(x0 + 12 + k, y0 + 16 - k) } }
      end
    when 'glass' then diag.(48); diag.(48, 6)
    end
    grid.map { |row| row.flat_map { |on| on ? ink : bg } }
  end

  def self.hatch_file(pattern, bg, ink)
    FileUtils.mkdir_p(HATCH_DIR)
    path = File.join(HATCH_DIR, format('%s_%02x%02x%02x_%02x%02x%02x.png', pattern, *bg, *ink))
    File.binwrite(path, png_bytes(HATCH_PX, HATCH_PX, hatch_pixels(pattern, bg, ink))) unless File.file?(path)
    path
  end

  # ---- per-model settings (Section Hatch panel and update_section hatch_overrides)
  def self.hatch_settings(model)
    raw = model.get_attribute(HATCH_SETTINGS_DICT, 'settings')
    data = raw.is_a?(String) ? (JSON.parse(raw) rescue {}) : {}
    data['materials'] = {} unless data['materials'].is_a?(Hash)
    data
  end

  def self.hex_rgb(value)
    return nil unless value.is_a?(String) && value.match?(/\A#?[0-9a-fA-F]{6}\z/)

    value.delete('#').scan(/../).map { |h| h.to_i(16) }
  end

  def self.rgb_hex(rgb)
    format('#%02x%02x%02x', *rgb)
  end

  # Checks one material's overrides; unknown or out-of-range values raise.
  def self.clean_hatch_override(key, ov)
    raise ArgumentError, "hatch override for #{key} must be an object." unless ov.is_a?(Hash)

    out = {}
    if ov.key?('pattern')
      raise ArgumentError, "pattern must be one of #{HATCH_PATTERNS.join(', ')}." unless HATCH_PATTERNS.include?(ov['pattern'])
      out['pattern'] = ov['pattern']
    end
    if ov.key?('scale_mm')
      raise ArgumentError, 'scale_mm must be 20–5000.' unless ov['scale_mm'].is_a?(Numeric) && ov['scale_mm'].between?(20, 5000)
      out['scale_mm'] = ov['scale_mm'].to_f
    end
    %w[background line].each do |k|
      next unless ov.key?(k)
      raise ArgumentError, "#{k} must be a colour like #d9d2c5." unless hex_rgb(ov[k])
      out[k] = "##{ov[k].delete('#').downcase}"
    end
    if ov.key?('fill')
      raise ArgumentError, "fill must be one of #{SECTION_FILLS.join(', ')}." unless SECTION_FILLS.include?(ov['fill'])
      out['fill'] = ov['fill']
    end
    if ov.key?('image') && ov['image']
      path = ov['image'].to_s
      raise ArgumentError, 'image must be a .png or .jpg inside the hatches folder.' unless
        path.start_with?(HATCH_DIR) && path =~ /\.(png|jpe?g)\z/i && !path.include?('..') && File.file?(path)
      out['image'] = path
    end
    out
  end

  def self.save_hatch_overrides(model, overrides)
    raise ArgumentError, 'hatch_overrides must be an object of material names.' unless overrides.is_a?(Hash) && overrides.size <= 64

    data = hatch_settings(model)
    overrides.each do |key, ov|
      raise ArgumentError, 'Material names in hatch_overrides must be 1–64 characters.' unless key.is_a?(String) && (1..64).cover?(key.size)

      if ov.nil? || ov == {}
        data['materials'].delete(key)
      else
        data['materials'][key] = (data['materials'][key] || {}).merge(clean_hatch_override(key, ov))
      end
    end
    model.set_attribute(HATCH_SETTINGS_DICT, 'settings', JSON.generate(data))
    data
  end

  # What a key will be drawn with: saved overrides on top of the automatic choice. Settings saved
  # under the material name alone still apply to a key made of a tag and that material.
  def self.hatch_spec(model, key, part = nil)
    saved = hatch_settings(model)['materials']
    mat_name = key_material_name(model, key)
    ov = saved[key.to_s] || (mat_name && saved[mat_name]) || {}
    base = mat_name ? model.materials[mat_name] : nil
    c = base ? base.color : nil
    if c.nil? && part
      layer = part[:chain].reverse.map(&:layer).find { |l| l && l.name.start_with?('m_') }
      c = layer.color if layer
    end
    # No part given (the Section Hatch panel): an m_* tag key takes the tag colour, as the cut does.
    c ||= model.layers[key.to_s].color if c.nil? && key.to_s.start_with?('m_') && model.layers[key.to_s]
    c ||= Sketchup::Color.new(200, 200, 200)
    rgb = [c.red, c.green, c.blue]
    ink = rgb.map { |v| (v * 0.35).round }
    ink = [40, 40, 40] if ink.sum > 400
    {
      'pattern' => ov['pattern'] || hatch_pattern_for(key, model),
      'scale_mm' => ov['scale_mm'] || HATCH_TILE_MM,
      'background' => ov['background'] || rgb_hex(rgb.map { |v| (v + (255 - v) * 0.7).round }),
      'line' => ov['line'] || rgb_hex(ink),
      'fill' => ov['fill'],
      'image' => ov['image']
    }
  end

  # Fill for one material key. The section's fill applies unless the material has its own.
  # scale_mm is the pattern size at 1/100; a section with another print scale gets its own copy of
  # the hatch material, so the pattern looks the same on paper.
  def self.section_fill_material(model, key, part, fill, scale = nil)
    spec = hatch_spec(model, key, part)
    fill = spec['fill'] if spec['fill'] && fill == 'hatch'
    return cut_fill_material(model, key, part) if fill == 'material'

    if fill == 'white' || fill == 'black'
      name = fill == 'white' ? 'SF_white' : 'SF_black'
      mat = model.materials[name] || model.materials.add(name)
      mat.color = fill == 'white' ? Sketchup::Color.new(255, 255, 255) : Sketchup::Color.new(25, 25, 25)
      return mat
    end

    file = spec['image'] || hatch_file(spec['pattern'], hex_rgb(spec['background']), hex_rgb(spec['line']))
    size = spec['scale_mm'] * (scale || 100) / 100.0
    signature = "#{file}|#{size == spec['scale_mm'] ? spec['scale_mm'] : size}"
    suffix = scale && scale != 100 ? format(' 1-%g', scale) : ''
    name = "HATCH_#{key || 'none'}"[0, 64 - suffix.size] + suffix
    mat = model.materials[name] || model.materials.add(name)
    # A texture the user swapped in by hand survives until the settings change.
    if mat.get_attribute(SECTION_DICT, 'hatch_signature') != signature || !mat.texture
      mat.texture = file
      mat.texture.size = [size.mm, size.mm]
      mat.set_attribute(SECTION_DICT, 'hatch_signature', signature)
      mat.set_attribute(SECTION_DICT, 'hatch_pattern', spec['image'] ? 'image' : spec['pattern'])
    end
    mat
  end
end
