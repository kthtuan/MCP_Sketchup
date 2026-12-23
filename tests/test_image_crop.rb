# frozen_string_literal: true

# crop_image without SketchUp: ruby tests/test_image_crop.rb
# The stand-in for ImageRep behaves as measured in SketchUp 2025: rows run from the top down and
# save_file returns nil although the file is written.
require 'tmpdir'

module Sketchup
  class ImageRep
    class << self
      attr_accessor :source, :last, :write
    end
    self.write = true
    attr_reader :width, :height, :data, :bits_per_pixel, :row_padding

    def initialize(path = nil)
      @width, @height, @data, @row_padding = self.class.source if path
      @bits_per_pixel = 24
    end

    def set_data(width, height, bits, padding, data)
      @width, @height, @bits_per_pixel, @row_padding, @data = width, height, bits, padding, data
      self.class.last = self
    end

    def save_file(path)
      File.binwrite(path, 'png') if self.class.write
      nil
    end
  end
end

module AISketchBridge
  CAPTURES_DIR = File.join(Dir.mktmpdir, 'captures')
end
require_relative '../ai_sketch_bridge/image_crop'

def check(label, ok, extra = nil)
  raise "FAILED: #{label} #{extra}" unless ok

  puts "ok   #{label}"
end

def pixel(x, y) = [x & 255, (x >> 8) + ((y >> 8) << 4), y & 255].pack('C3')

def source(width, height, padding)
  rows = Array.new(height) { |y| Array.new(width) { |x| pixel(x, y) }.join + "\0" * padding }
  Sketchup::ImageRep.source = [width, height, rows.join, padding]
end

crop = AISketchBridge::ImageCrop
rep = Sketchup::ImageRep
file = File.join(Dir.mktmpdir, 'plan.png')
File.binwrite(file, 'x')

source(150, 100, 2)
r = crop.crop('path' => file, 'region' => [0.2, 0.1, 0.4, 0.2])
check('region is measured from the top', r['crop_px'] == { 'x' => 30, 'y' => 10, 'width' => 30, 'height' => 10 }, r)
check('first pixel is the top left of the region', rep.last.data.byteslice(0, 3) == pixel(30, 10))
check('last pixel is the bottom right of the region', rep.last.data.byteslice(-3, 3) == pixel(59, 19))
check('written although save_file returns nil', File.size?(r['path']))

r = crop.crop('path' => file)
check('whole image is unchanged', rep.last.data.byteslice(0, 3) == pixel(0, 0) && rep.last.data.byteslice(-3, 3) == pixel(149, 99) && r['scale'] == 1.0)

source(6000, 10, 0)
r = crop.crop('path' => file, 'region' => [0.5, 0, 0.55, 1])
check('no extra pixel from rounding', r['crop_px'].values_at('x', 'width') == [3000, 300], r)
r = crop.crop('path' => file)
check('a wide image is scaled to 2000 px', r['output_px']['width'] == 2000 && r['note'], r)

rep.write = false
begin
  crop.crop('path' => file)
  check('a missing output file is an error', false)
rescue RuntimeError => e
  check('a missing output file is an error', e.message.include?('could not write'))
end
puts 'image crop: OK'
