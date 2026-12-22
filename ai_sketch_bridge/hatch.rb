require 'zlib'
require 'fileutils'

module AISketchBridge
  # CAD-style hatch fills for section cut faces. Each material key gets a tiling PNG drawn here
  # (no image library needed) and a HATCH_<key> material that uses it, so the model's own
  # materials keep their 3D look. Patterns follow the usual drafting conventions: ANSI31 for
  # brick, concrete with aggregate dots, cross-hatch for blockwork, dots for plaster, zigzag for
  # insulation, grain for timber, dense pairs for steel, earth, stone and glass.
  HATCH_DIR = File.join(ROOT, 'hatches') unless defined?(HATCH_DIR)
  HATCH_PX = 96 unless defined?(HATCH_PX)
  HATCH_TILE_MM = 300.0 unless defined?(HATCH_TILE_MM)
  SECTION_FILLS = %w[hatch material white black].freeze unless defined?(SECTION_FILLS)

  HATCH_RULES = [
    [/glass|kinh/i, 'glass'],
    [/insul|cach_nhiet|wool|foam|eps|xps/i, 'insulation'],
    [/waterproof|chong_tham|membrane|bitum/i, 'membrane'],
    [/rhs|steel|metal|thep|alu|frame|iron/i, 'steel'],
    [/wood|timber|board|go\b|ply|mdf/i, 'wood'],
    [/earth|soil|dat\b|fill|sand|cat\b|gravel/i, 'earth'],
    [/block|aac|gach_nhe/i, 'block'],
    [/brick|gach|masonry/i, 'brick'],
    [/concrete|be_?tong|slab|beam|column|rc\b/i, 'concrete'],
    [/plaster|vua|screed|gypsum|render|trat|ceiling/i, 'plaster'],
    [/stone|da\b|granite|marble|ceramic|tile/i, 'stone']
  ].freeze unless defined?(HATCH_RULES)

  def self.hatch_pattern_for(key)
    rule = HATCH_RULES.find { |re, _| key.to_s.match?(re) }
    rule ? rule[1] : 'ansi31'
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
    when 'concrete'
      diag.(32)
      [[8, 20, 1], [30, 6, 1], [52, 40, 2], [70, 16, 1], [84, 66, 1], [20, 72, 2], [44, 86, 1], [62, 58, 1], [12, 48, 1], [88, 34, 1]].each { |x, y, r| dot.(x, y, r) }
      [[40, 28], [76, 82], [24, 56]].each do |x, y|
        6.times { |i| put.(x + i, y); put.(x + i / 2, y - i); put.(x + 6 - i / 2, y - i) }
      end
    when 'block'
      diag.(16)
      n.times { |y| n.times { |x| put.(x, y) if (x - y) % 16 == 0 } }
    when 'plaster'
      (0...n).step(8) { |y| (0...n).step(8) { |x| put.(x + ((y / 8).odd? ? 4 : 0), y) } }
    when 'stone' then diag.(24); diag.(24, 4)
    when 'steel' then diag.(12); diag.(12, 3)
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

  # Fill for one material key. fill: hatch (pattern on a light tint of the material colour),
  # material (flat material colour, the old behaviour), white, black.
  def self.section_fill_material(model, key, part, fill)
    base = cut_fill_material(model, key, part)
    return base if fill == 'material'

    if fill == 'white' || fill == 'black'
      name = fill == 'white' ? 'SF_white' : 'SF_black'
      mat = model.materials[name] || model.materials.add(name)
      mat.color = fill == 'white' ? Sketchup::Color.new(255, 255, 255) : Sketchup::Color.new(25, 25, 25)
      return mat
    end

    pattern = hatch_pattern_for(key)
    c = base.color
    tint = [c.red, c.green, c.blue].map { |v| (v + (255 - v) * 0.7).round }
    ink = [c.red, c.green, c.blue].map { |v| (v * 0.35).round }
    ink = [40, 40, 40] if ink.sum > 400
    name = "HATCH_#{key || 'none'}"[0, 64]
    mat = model.materials[name] || model.materials.add(name)
    file = hatch_file(pattern, tint, ink)
    if mat.get_attribute(SECTION_DICT, 'hatch_file') != file || !mat.texture
      mat.texture = file
      mat.texture.size = [HATCH_TILE_MM.mm, HATCH_TILE_MM.mm]
      mat.set_attribute(SECTION_DICT, 'hatch_file', file)
      mat.set_attribute(SECTION_DICT, 'hatch_pattern', pattern)
    end
    mat
  end
end
