require 'fileutils'

# crop_image: cut a region out of an image file on this computer at its original resolution, so an
# AI client that only sees a scaled-down copy of a drawing can read small dimension text. Read-only:
# the source is never changed; the crop is written to ~/.ai_sketch_bridge/captures/ like capture_view.
module AISketchBridge
  module ImageCrop
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[MAX_SIDE MAX_SOURCE_BYTES MAX_SOURCE_PIXELS EXTS].each { |c| remove_const(c) if const_defined?(c, false) }
    MAX_SIDE = 2000
    MAX_SOURCE_BYTES = 50 * 1024 * 1024
    MAX_SOURCE_PIXELS = 60_000_000
    EXTS = %w[.png .jpg .jpeg .bmp .tif .tiff .webp].freeze

    class << self
      def crop(request)
        path = validate_path(request['path'])
        left, top, right, bottom = validate_region(request['region'])

        rep = begin
          Sketchup::ImageRep.new(path)
        rescue StandardError
          raise ArgumentError, "SketchUp cannot read #{File.basename(path)}. Save it as PNG or JPG and try again."
        end
        width = rep.width
        height = rep.height
        raise ArgumentError, 'The image is empty.' unless width.positive? && height.positive?
        raise ArgumentError, 'The image is too large to crop.' if width * height > MAX_SOURCE_PIXELS

        bytes = rep.bits_per_pixel / 8
        raise ArgumentError, 'Unsupported pixel format.' unless [3, 4].include?(bytes)

        stride = width * bytes + rep.row_padding
        data = rep.data

        x0, x1 = pixel_range(left, right, width)
        y0, y1 = pixel_range(top, bottom, height)
        cw = x1 - x0
        ch = y1 - y0
        scale = [MAX_SIDE.to_f / [cw, ch].max, 1.0].min
        ow = [(cw * scale).round, 1].max
        oh = [(ch * scale).round, 1].max

        xs = ow == cw ? nil : Array.new(ow) { |i| (i * cw / ow) }
        # ImageRep rows run from the top of the picture down, in data and in set_data (measured in SketchUp 2025).
        rows = Array.new(oh) do |j|
          src_y = y0 + (oh == ch ? j : (j * ch / oh))
          base = src_y * stride + x0 * bytes
          line = data.byteslice(base, cw * bytes)
          if xs
            px = line.unpack("a#{bytes}" * cw)
            px.values_at(*xs).join
          else
            line
          end
        end
        out = rows.join

        result = Sketchup::ImageRep.new
        result.set_data(ow, oh, bytes * 8, 0, out)
        FileUtils.mkdir_p(CAPTURES_DIR, :mode => 0o700)
        stem = File.basename(path, '.*').gsub(/[^0-9A-Za-z_-]+/, '_')[0, 40]
        out_path = File.join(CAPTURES_DIR, "crop_#{stem}_#{Time.now.strftime('%Y%m%d_%H%M%S_%L')}.png")
        # save_file returns nil in SketchUp 2025 even when it wrote the file, so look at the file itself.
        result.save_file(out_path)
        raise 'SketchUp could not write the cropped image.' unless File.size?(out_path)

        {
          'path' => out_path,
          'source' => { 'name' => File.basename(path), 'width_px' => width, 'height_px' => height },
          'crop_px' => { 'x' => x0, 'y' => y0, 'width' => cw, 'height' => ch },
          'output_px' => { 'width' => ow, 'height' => oh },
          'scale' => (ow.to_f / cw).round(4),
          'note' => scale < 1 ? "The region was larger than #{MAX_SIDE} px, so it was scaled down; crop a smaller region to read it at full resolution." : nil
        }.compact
      end

      # First pixel and the one after the last. A share such as 0.55 is not exact in binary, hence the margin.
      def pixel_range(from, to, size)
        first = (from * size + 1e-6).floor.clamp(0, size - 1)
        [first, (to * size - 1e-6).ceil.clamp(first + 1, size)]
      end

      def validate_path(path)
        raise ArgumentError, 'Give path: the full path of an image file on this computer.' unless path.is_a?(String) && !path.strip.empty?
        raise ArgumentError, 'path is too long.' if path.length > 1024
        raise ArgumentError, 'path contains control characters.' if path.match?(/[\x00-\x1f]/)

        full = File.expand_path(path.strip)
        raise ArgumentError, "Only #{EXTS.join(', ')} images can be cropped." unless EXTS.include?(File.extname(full).downcase)
        raise ArgumentError, "File not found: #{full}" unless File.file?(full)
        raise ArgumentError, 'Links are not accepted.' if File.symlink?(full)
        raise ArgumentError, "The file is larger than #{MAX_SOURCE_BYTES / 1024 / 1024} MB." if File.size(full) > MAX_SOURCE_BYTES

        full
      end

      # region: [left, top, right, bottom] as shares 0..1 of the width and height, measured from the top left.
      def validate_region(region)
        return [0.0, 0.0, 1.0, 1.0] if region.nil?
        ok = region.is_a?(Array) && region.size == 4 && region.all? { |v| v.is_a?(Numeric) && v.finite? && v >= 0 && v <= 1 }
        raise ArgumentError, 'region must be [left, top, right, bottom], each a share from 0 to 1 of the width or height.' unless ok

        left, top, right, bottom = region.map(&:to_f)
        raise ArgumentError, 'region right must be greater than left, and bottom greater than top.' unless right > left && bottom > top

        [left, top, right, bottom]
      end
    end
  end
end
