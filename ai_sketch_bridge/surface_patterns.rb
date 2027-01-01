require 'fileutils'

module AISketchBridge
  # Pictures of tiles, bricks, stone, boards and roof tiles, drawn here for the size, joint and colour that was asked for, so
  # that a texture shows the real pieces: one repeat of the picture covers a whole number of them. No image files needed.
  # Plain Ruby: tests/test_surface_patterns.rb.
  module SurfacePattern
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[KINDS KEYS BONDS MAX_PX ROOFS MIX_MAX DRAWN].each { |c| remove_const(c) if const_defined?(c, false) }
    KEYS = %w[kind size_mm joint_mm joint_rgb bond turn style mix_rgb].freeze
    BONDS = { 'grid' => 1, 'half' => 2, 'third' => 3 }.freeze # rows until the joints are over each other again
    MAX_PX = 1000
    MIX_MAX = 5
    # Raise this when coverings are drawn differently: a picture is kept by its name, so a new drawing needs a new name.
    DRAWN = 2
    # size: usual piece in mm, along the row and across it; tone: how far pieces differ in lightness, of 255.
    KINDS = {
      'tile' => { size: [600, 600], joint: 2, bond: 'grid', rgb: [226, 222, 214], tone: 3 },
      'brick' => { size: [220, 60], joint: 10, bond: 'half', rgb: [168, 88, 64], tone: 16 },
      'stone' => { size: [600, 300], joint: 3, bond: 'half', rgb: [150, 146, 140], tone: 5 },
      'wood' => { size: [1200, 120], joint: 1, bond: 'third', rgb: [170, 124, 82], tone: 12 },
      'roof' => { size: [300, 340], joint: 4, bond: 'half', rgb: [150, 72, 56], tone: 10 }
    }.freeze
    # Roof coverings. size: what stays visible of a piece, along the eave and up the slope. round: how far its lower edge is
    # drawn in at the sides, as a part of its height. runs: no rows, one length from eave to ridge.
    ROOFS = {
      'flat' => { size: [300, 340], joint: 4, bond: 'half', rgb: [74, 76, 80], tone: 9 },
      'wave' => { size: [300, 340], joint: 3, bond: 'grid', rgb: [158, 74, 52], tone: 8 },
      'glazed' => { size: [300, 340], joint: 3, bond: 'grid', rgb: [38, 78, 120], tone: 4 },
      'interlocking' => { size: [200, 227], joint: 3, bond: 'grid', rgb: [176, 84, 54], tone: 14 },
      'barrel' => { size: [200, 300], joint: 2, bond: 'grid', rgb: [186, 98, 60], tone: 10 },
      'fish_scale' => { size: [160, 96], joint: 3, bond: 'half', rgb: [170, 82, 56], tone: 16, round: 0.62 },
      'pointed' => { size: [150, 89], joint: 3, bond: 'half', rgb: [160, 76, 52], tone: 16, round: 0.6 },
      'slate' => { size: [250, 200], joint: 3, bond: 'half', rgb: [82, 88, 96], tone: 14 },
      'shingle' => { size: [330, 143], joint: 5, bond: 'third', rgb: [92, 88, 84], tone: 18 },
      'sheet' => { size: [200, 1000], joint: 0, bond: 'grid', rgb: [122, 130, 138], tone: 0, runs: true },
      'seam' => { size: [400, 1000], joint: 0, bond: 'grid', rgb: [86, 92, 98], tone: 0, runs: true }
    }.freeze

    class << self
      # Fills in what was left out: { kind:, size:, joint:, joint_rgb:, bond:, turn:, rgb: }.
      def spec(given, rgb = nil)
        raise ArgumentError, 'pattern must be an object.' unless given.is_a?(Hash)

        extra = given.keys - KEYS
        raise ArgumentError, "unknown key #{extra.first} in pattern." if extra.any?

        usual = KINDS[given['kind']] || raise(ArgumentError, "pattern kind must be one of #{KINDS.keys.join(', ')}.")
        style = given['style']
        unless style.nil?
          raise ArgumentError, 'pattern style belongs to kind roof.' unless given['kind'] == 'roof'

          usual = ROOFS[style] || raise(ArgumentError, "pattern style must be one of #{ROOFS.keys.join(', ')}.")
        end
        mix = given['mix_rgb'] || []
        raise ArgumentError, "pattern mix_rgb must be 1 to #{MIX_MAX} colours [r, g, b] that occur beside the main one." unless given['mix_rgb'].nil? || (mix.is_a?(Array) && mix.size.between?(1, MIX_MAX) && mix.all? { |c| c.is_a?(Array) && c.size == 3 && c.all? { |v| v.is_a?(Integer) && v.between?(0, 255) } })

        size = given['size_mm'] || usual[:size]
        raise ArgumentError, 'pattern size_mm must be two numbers from 10 to 5000: the length of a piece along its row and its height.' unless size.is_a?(Array) && size.size == 2 && size.all? { |v| v.is_a?(Numeric) && v.between?(10, 5000) }

        joint = given['joint_mm'] || usual[:joint]
        raise ArgumentError, 'pattern joint_mm must be a number from 0 to 50, smaller than the piece.' unless joint.is_a?(Numeric) && joint.between?(0, 50) && joint < size.min

        bond = given['bond'] || usual[:bond]
        raise ArgumentError, "pattern bond must be one of #{BONDS.keys.join(', ')}." unless BONDS.key?(bond)
        raise ArgumentError, 'pattern turn must be true or false.' unless [nil, true, false].include?(given['turn'])

        rgb ||= usual[:rgb]
        dark = given['kind'] == 'brick' ? [196, 190, 180] : rgb.map { |v| (v * 0.55).round }
        { kind: given['kind'], size: size, joint: joint, joint_rgb: given['joint_rgb'] || dark, bond: bond, turn: given['turn'] == true, rgb: rgb, style: style, mix: mix }
      end

      # Pieces in one repeat, [along the row, rows]: enough that they do not look stamped, and whole for the bond.
      def count(spec)
        w, h = module_mm(spec)
        rows = BONDS[spec[:bond]]
        return [(2400.0 / w).round.clamp(2, 16), ((2400.0 / h / rows).round * rows).clamp(rows, 24)] if spec[:style]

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
        format('%s %gx%g %02x%02x%02x', [spec[:kind], spec[:style]].compact.join(' '), *spec[:size], *spec[:rgb]) + (spec[:turn] ? ' turned' : '') + (spec[:mix].empty? ? '' : " mix #{hex(spec[:mix])}")
      end

      def file_name(spec)
        format('%s_%gx%g_j%g_%s%s_%02x%02x%02x_%02x%02x%02x%s.png', [spec[:kind], spec[:style]].compact.join('-'), *spec[:size], spec[:joint], spec[:bond], spec[:turn] ? '_turned' : '', *spec[:rgb], *spec[:joint_rgb], (spec[:mix].empty? ? '' : "_#{hex(spec[:mix])}") + (spec[:style] || spec[:mix].any? ? "_v#{DRAWN}" : ''))
      end

      def hex(colours)
        colours.map { |c| format('%02x%02x%02x', *c) }.join('-')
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
        roof = ROOFS[spec[:style]]
        tone = (roof || KINDS[spec[:kind]])[:tone]
        pieces = Array.new(rows) { Array.new(cols) { { tone: (random.rand * 2 - 1) * tone, u: random.rand(256), v: random.rand(256) } } }
        unless spec[:mix].empty?
          colours = [spec[:rgb], *spec[:mix]]
          # Every colour gets its share, in an order that shows no pattern.
          order = Array.new(rows * cols) { |i| colours[i % colours.size] }.shuffle(random: random)
          pieces.flatten.each_with_index { |p, i| p[:rgb] = order[i] }
        end
        noise = Array.new(256 * 256) { random.rand }
        red, green, blue = spec[:rgb]
        dark = spec[:joint_rgb]
        out = roof ? roof_rows(spec, roof, pieces, noise, [cols, rows, wide, high], gap) : Array.new(high * rows) do |y|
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
            red, green, blue = piece[:rgb] if piece[:rgb]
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

      # Seen from the front, light from the upper left. Each piece lies over the upper end of the one below and throws a shadow on it.
      def roof_rows(spec, roof, pieces, noise, grid, gap)
        cols, rows, wide, high = grid
        step = BONDS[spec[:bond]]
        total = wide * cols
        dark = spec[:joint_rgb]
        runs = roof[:runs]
        drawn_in = Array.new(wide) { |x| roof[:round] ? edge(spec[:style], (2 * x + 1.0) / wide - 1) * roof[:round] * high : 0.0 }
        profile = Array.new(wide) { |x| profile(spec[:style], (x + 0.5) / wide) }
        lip = [high * 0.05, 1.5].max
        Array.new(high * rows) do |y|
          row, py = (high * rows - 1 - y).divmod(high)
          line = []
          total.times do |x|
            r = row
            up = py
            col, px = ((x + (r % step) * wide / step) % total).divmod(wide)
            cast = nil
            if up < drawn_in[px]
              # Past the rounded end: the piece of the row below shows here, in the shadow of this one.
              cast = drawn_in[px] - up
              up += high
              r = (row - 1) % rows
              col, px = ((x + (r % step) * wide / step) % total).divmod(wide)
            end
            piece = pieces[r][col]
            light = profile[px] + piece[:tone] + roof_grain(spec[:style], noise, piece, px, up)
            share = 0.0
            unless runs
              above = up - drawn_in[px]
              light += 16 if cast.nil? && above >= gap[1] && above < gap[1] + lip
              # The end of the piece above throws its shadow on the top of this one.
              near = cast || (high - up + drawn_in_above(drawn_in, px, wide, step))
              light -= 46 * (1 - near / (high * 0.22)).clamp(0.0, 1.0)
              share = [px <= gap[0] && !%w[barrel].include?(spec[:style]) ? joint_share(px, gap[0]) * 0.8 : 0.0, cast.nil? ? joint_share(above, gap[1]) : 0.0].max
            end
            rest = 1 - share
            red, green, blue = piece[:rgb] || spec[:rgb]
            # Shade keeps the hue: a dark side of a red tile stays red, not black.
            lit = (1 + light / 140.0) * rest
            line << (red * lit + dark[0] * share).round.clamp(0, 255) << (green * lit + dark[1] * share).round.clamp(0, 255) << (blue * lit + dark[2] * share).round.clamp(0, 255)
          end
          line
        end
      end

      def drawn_in_above(drawn_in, px, wide, step)
        drawn_in[(px + wide / step) % wide]
      end

      # Height of the lower edge at a place across the piece, -1 to 1: round like a scale, or hollow towards a tip.
      def edge(style, at)
        style == 'pointed' ? at.abs**0.75 : 1 - Math.sqrt(1 - at * at)
      end

      # Lightness across a piece from its shape.
      def profile(style, at)
        turn = Math::PI * 2
        case style
        when 'wave' then Math.cos(turn * (at * 2 + 0.1)) * 26
        when 'glazed' then Math.cos(turn * (at * 2 + 0.1)) * 24 + (Math.cos(turn * (at * 2 + 0.16)) > 0.93 ? 52 : 0)
        when 'interlocking'
          # A flat pan with a raised rim on each side and a rib in the middle.
          near = [at, 1 - at, (at - 0.5).abs].min
          near < 0.07 ? 26 * Math.cos(near / 0.07 * Math::PI / 2) - (at > 0.5 ? 14 : 0) : -6
        when 'barrel'
          # Covers over pans: the round back catches the light on its left, the hollow lies in shadow.
          at < 0.62 ? Math.cos((at / 0.62 - 0.36) * Math::PI) * 30 : -42 - Math.sin((at - 0.62) / 0.38 * Math::PI) * 26
        when 'sheet'
          at < 0.16 ? 30 : (at < 0.22 ? -34 : 0)
        when 'seam'
          at < 0.03 ? 60 : (at < 0.075 ? -64 : 0)
        when 'pointed', 'fish_scale' then (0.5 - at) * 16
        else 0
        end
      end

      def roof_grain(style, noise, piece, x, y)
        fine = noise[((y + piece[:v]) % 256) * 256 + (x + piece[:u]) % 256] - 0.5
        case style
        when 'shingle' then fine * 58
        when 'slate' then (smooth(noise, piece[:u] + x / 22.0, piece[:v] + y / 5.0) - 0.5) * 34
        when 'sheet', 'seam' then 0
        when 'glazed' then (smooth(noise, piece[:u] + x / 30.0, piece[:v] + y / 30.0) - 0.5) * 8
        else (smooth(noise, piece[:u] + x / 9.0, piece[:v] + y / 9.0) - 0.5) * 16 + fine * 8
        end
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
