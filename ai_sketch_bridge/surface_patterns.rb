require 'fileutils'

module AISketchBridge
  # Pictures of tiles, bricks, stone, boards and roof tiles, drawn here for the size, joint and colour that was asked for, so
  # that a texture shows the real pieces: one repeat of the picture covers a whole number of them. No image files needed.
  # Plain Ruby: tests/test_surface_patterns.rb.
  module SurfacePattern
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[KINDS KEYS BONDS MAX_PX].each { |c| remove_const(c) if const_defined?(c, false) }
    KEYS = %w[kind size_mm joint_mm joint_rgb bond turn].freeze
    BONDS = { 'grid' => 1, 'half' => 2, 'third' => 3 }.freeze # rows until the joints are over each other again
    MAX_PX = 1000
    # size: usual piece in mm, along the row and across it; tone: how far pieces differ in lightness, of 255.
    KINDS = {
      'tile' => { size: [600, 600], joint: 2, bond: 'grid', rgb: [226, 222, 214], tone: 3 },
      'brick' => { size: [220, 60], joint: 10, bond: 'half', rgb: [168, 88, 64], tone: 16 },
      'stone' => { size: [600, 300], joint: 3, bond: 'half', rgb: [150, 146, 140], tone: 5 },
      'wood' => { size: [1200, 120], joint: 1, bond: 'third', rgb: [170, 124, 82], tone: 12 },
      'roof' => { size: [300, 340], joint: 4, bond: 'half', rgb: [150, 72, 56], tone: 10 }
    }.freeze

    class << self
      # Fills in what was left out: { kind:, size:, joint:, joint_rgb:, bond:, turn:, rgb: }.
      def spec(given, rgb = nil)
        raise ArgumentError, 'pattern must be an object.' unless given.is_a?(Hash)

        extra = given.keys - KEYS
        raise ArgumentError, "unknown key #{extra.first} in pattern." if extra.any?

        usual = KINDS[given['kind']] || raise(ArgumentError, "pattern kind must be one of #{KINDS.keys.join(', ')}.")
        size = given['size_mm'] || usual[:size]
        raise ArgumentError, 'pattern size_mm must be two numbers from 10 to 5000: the length of a piece along its row and its height.' unless size.is_a?(Array) && size.size == 2 && size.all? { |v| v.is_a?(Numeric) && v.between?(10, 5000) }

        joint = given['joint_mm'] || usual[:joint]
        raise ArgumentError, 'pattern joint_mm must be a number from 0 to 50, smaller than the piece.' unless joint.is_a?(Numeric) && joint.between?(0, 50) && joint < size.min

        bond = given['bond'] || usual[:bond]
        raise ArgumentError, "pattern bond must be one of #{BONDS.keys.join(', ')}." unless BONDS.key?(bond)
        raise ArgumentError, 'pattern turn must be true or false.' unless [nil, true, false].include?(given['turn'])

        rgb ||= usual[:rgb]
        dark = given['kind'] == 'brick' ? [196, 190, 180] : rgb.map { |v| (v * 0.55).round }
        { kind: given['kind'], size: size, joint: joint, joint_rgb: given['joint_rgb'] || dark, bond: bond, turn: given['turn'] == true, rgb: rgb }
      end

      # Pieces in one repeat, [along the row, rows]: enough that they do not look stamped, and whole for the bond.
      def count(spec)
        w, h = module_mm(spec)
        rows = BONDS[spec[:bond]]
        long = spec[:kind] == 'stone' ? 3600.0 : 2400.0
        [(long / w).round.clamp(2, 6), ((long / h / rows).round * rows).clamp(rows * 2, 12)]
      end

      def module_mm(spec)
        spec[:size].map { |v| v + spec[:joint] }
      end

      # Real size of one repeat, [width, height] in mm.
      def repeat_mm(spec)
        out = module_mm(spec).zip(count(spec)).map { |mm, n| mm * n }
        spec[:turn] ? out.reverse : out
      end

      def name(spec)
        format('%s %gx%g %02x%02x%02x', spec[:kind], *spec[:size], *spec[:rgb]) + (spec[:turn] ? ' turned' : '')
      end

      def file_name(spec)
        format('%s_%gx%g_j%g_%s%s_%02x%02x%02x_%02x%02x%02x.png', spec[:kind], *spec[:size], spec[:joint], spec[:bond], spec[:turn] ? '_turned' : '', *spec[:rgb], *spec[:joint_rgb])
      end

      # The picture: rows from the top, each a flat list of r, g, b.
      def pixels(spec)
        cols, rows = count(spec)
        mm = module_mm(spec)
        scale = MAX_PX / [mm[0] * cols, mm[1] * rows].max.to_f
        # A whole number of pixels to each piece keeps the joints even.
        wide, high = mm.map { |v| [(v * scale).round, 4].max }
        gap = [wide, high].zip(mm).map { |px, v| spec[:joint] * px / v.to_f }
        # A fine joint is drawn a pixel wide, or it would fade away.
        gap = gap.map { |v| [v, 1.0].max } if spec[:joint].positive?
        step = BONDS[spec[:bond]]
        random = Random.new(7)
        tone = KINDS[spec[:kind]][:tone]
        pieces = Array.new(rows) { Array.new(cols) { { tone: (random.rand * 2 - 1) * tone, u: random.rand(256), v: random.rand(256) } } }
        noise = Array.new(256 * 256) { random.rand }
        red, green, blue = spec[:rgb]
        dark = spec[:joint_rgb]
        out = Array.new(high * rows) do |y|
          # The first row of the picture is the top one; rows count from the bottom, where a wall starts.
          up = high * rows - 1 - y
          row, py = up.divmod(high)
          shift = (row % step) * wide / step
          across = joint_share(py, gap[1])
          line = []
          (wide * cols).times do |x|
            col, px = ((x + shift) % (wide * cols)).divmod(wide)
            piece = pieces[row][col]
            light = piece[:tone] + grain(spec[:kind], noise, piece, px, py, wide, high)
            # How much of this pixel is joint.
            share = px <= gap[0] ? [joint_share(px, gap[0]), across].max : across
            rest = 1 - share
            line << ((red + light) * rest + dark[0] * share).round.clamp(0, 255) << ((green + light) * rest + dark[1] * share).round.clamp(0, 255) << ((blue + light) * rest + dark[2] * share).round.clamp(0, 255)
          end
          line
        end
        spec[:turn] ? turned(out) : out
      end

      private

      def joint_share(at, gap)
        (gap - at).clamp(0.0, 1.0)
      end

      # Lightness of a spot inside a piece, so that it reads as stone, wood or clay.
      def grain(kind, noise, piece, x, y, wide, high)
        case kind
        when 'wood'
          (smooth(noise, piece[:u] + x / 60.0, piece[:v] + y / 2.5) - 0.5) * 34 + (smooth(noise, piece[:v] + x / 14.0, piece[:u] + y / 1.2) - 0.5) * 12
        when 'stone'
          (smooth(noise, piece[:u] + x / 9.0, piece[:v] + y / 9.0) - 0.5) * 9 + (noise[((y + piece[:v]) % 256) * 256 + (x + piece[:u]) % 256] - 0.5) * 20
        when 'brick'
          (smooth(noise, piece[:u] + x / 5.0, piece[:v] + y / 5.0) - 0.5) * 24
        when 'roof'
          # Round across, and dark at its upper end, where the next course lies over it.
          roll = Math.sin(Math::PI * (x + 0.5) / wide)
          over = (y / high.to_f - 0.8).clamp(0.0, 0.2) * 5
          (roll - 0.6) * 44 - over * 60 + (smooth(noise, piece[:u] + x / 9.0, piece[:v] + y / 9.0) - 0.5) * 12
        else
          (smooth(noise, piece[:u] + x / 50.0, piece[:v] + y / 50.0) - 0.5) * 5
        end
      end

      def smooth(noise, u, v)
        i, j = u.floor, v.floor
        a, b = u - i, v - j
        under = (j & 255) << 8
        over = ((j + 1) & 255) << 8
        i &= 255
        k = (i + 1) & 255
        low = noise[under + i]
        low += (noise[under + k] - low) * a
        top = noise[over + i]
        top += (noise[over + k] - top) * a
        low + (top - low) * b
      end

      # A quarter turn: the rows of pieces run upwards.
      def turned(rows)
        wide = rows[0].size / 3
        Array.new(wide) { |x| rows.reverse.flat_map { |r| r[x * 3, 3] } }
      end
    end
  end

  # The picture of a pattern as a file, drawn once.
  def self.pattern_file(spec)
    folder = File.join(ROOT, 'patterns')
    path = File.join(folder, SurfacePattern.file_name(spec))
    return path if File.file?(path)

    rows = SurfacePattern.pixels(spec)
    FileUtils.mkdir_p(folder)
    File.binwrite(path, png_bytes(rows[0].size / 3, rows.size, rows))
    path
  end
end
