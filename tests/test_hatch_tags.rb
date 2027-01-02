# The tags that carry the hatches into Hidden Line, without SketchUp: ruby tests/test_hatch_tags.rb
require 'tmpdir'
module AISketchBridge
  ROOT = Dir.mktmpdir
  SECTION_DICT = 'section'.freeze
  KEY_SEPARATOR = ' · '.freeze
end
class Numeric; def to_mm; self * 25.4; end; end
module Sketchup
  Color = Struct.new(:red, :green, :blue)
  class Thing
    attr_accessor :name
    def initialize(name = nil); @name = name; @notes = {}; end
    def get_attribute(_d, k); @notes[k]; end
    def set_attribute(_d, k, v); @notes[k] = v; end
  end
  class Face < Thing
    attr_accessor :material, :layer
    def initialize(material, layer); super(); @material = material; @layer = layer; end
  end
  class Group < Thing
    attr_reader :entities
    def initialize(entities); super(); @entities = entities; end
  end
end
%w[hatch hatch_tags].each { |f| load File.expand_path("../ai_sketch_bridge/#{f}.rb", __dir__) }
B = AISketchBridge
H = B::HatchTags
$failed = 0
def check(name, ok, detail = nil)
  puts "#{ok ? 'ok  ' : 'FAIL'} #{name}#{detail && !ok ? " (#{detail})" : ''}"
  $failed += 1 unless ok
end

class Material < Sketchup::Thing
  attr_accessor :color, :texture
  def self.make(name, rgb, pattern = nil, mm = 300)
    new(name).tap do |m|
      m.color = Sketchup::Color.new(*rgb)
      next unless pattern

      m.texture = Struct.new(:width).new(mm / 25.4)
      m.set_attribute(nil, 'hatch_pattern', pattern)
    end
  end
end
class Layers < Array
  def [](name); find { |l| l.name == name }; end
  def remove(layer); delete(layer); end
end
Model = Struct.new(:layers, :entities, :definitions)

check('a hatch keeps its name, another material gets the prefix', [H.tag_name('HATCH_m_brick#1'), H.tag_name('ANNO_INK')] == %w[HATCH_m_brick#1 HATCH_ANNO_INK])
file, size = B.hatch_tag_tile(Material.make('HATCH_m_brick#1', [200, 100, 50], 'ansi31', 150))
check('a hatch becomes black on white in its own size', File.basename(file) == 'ansi31_ffffff_191919.png' && File.file?(file) && (size - 150).abs < 1e-6, [file, size])
file, = B.hatch_tag_tile(Material.make('SF_cut_line', [0, 0, 0]))
check('a plain colour becomes a picture of that colour', File.basename(file) == 'solid_000000_000000.png', file)
file, = B.hatch_tag_tile(Material.make('HATCH_x', [0, 0, 0], 'image'))
check('a lost picture of the user falls back to a hatch', File.basename(file).start_with?('ansi31_ffffff'), file)
check('the same picture in another folder is the same', H.signature('/a/x.png', 300) == H.signature('/b/x.png', 300.0) && H.signature('/a/x.png', 300) != H.signature('/a/x.png', 150))

# The round through a model, with the file of SketchUp replaced by plain tags.
H.define_singleton_method(:available?) { true }
loads = []
B.define_singleton_method(:load_picture_tags) { |model, tiles| loads << tiles.size; tiles.keys.to_h { |n| [n, Sketchup::Thing.new(n).tap { |l| model.layers << l }] } }
B.define_singleton_method(:find_or_create_tag_folder) { |*_| [nil, false] }
plain = Sketchup::Thing.new('Layer0')
theirs = Sketchup::Thing.new('HATCH_m_wood')
brick = Material.make('HATCH_m_brick#1', [200, 100, 50], 'ansi31')
wood = Material.make('HATCH_m_wood', [200, 100, 50], 'wood')
faces = [brick, brick, wood, nil].map { |m| Sketchup::Face.new(m, plain) }
inner = Sketchup::Group.new(faces[2, 2])
holder = Sketchup::Group.new(faces[0, 2] + [inner])
model = Model.new(Layers.new([plain, theirs]), [], [holder, inner])
done = B.paint_hatch_tags(model, [holder])
check('each painted face is on the tag of its hatch, also in groups', done == { 'hatch_tags' => 2 } && faces.map { |f| f.layer.name } == ['HATCH_m_brick#1', 'HATCH_m_brick#1', 'HATCH_m_wood 2', 'Layer0'], faces.map { |f| f.layer.name })
B.paint_hatch_tags(model, [holder])
check('nothing is loaded the second time', loads == [2], loads)
brick.texture = Struct.new(:width).new(150 / 25.4)
B.paint_hatch_tags(model, [holder])
check('a new size replaces the tag under the same name', loads == [2, 1] && faces[0].layer.name == 'HATCH_m_brick#1' && model.layers.size == 4, [loads, model.layers.map(&:name)])
B.define_singleton_method(:load_picture_tags) { |*_| raise 'no library' }
wood.texture = Struct.new(:width).new(1)
done = B.paint_hatch_tags(model, [holder])
check('a failure leaves the tags as they were and says so', done['hatch_tags_warning'].include?('no library') && faces[2].layer.name == 'HATCH_m_wood 2', done)
H.define_singleton_method(:available?) { false }
check('not on this system: says so', B.paint_hatch_tags(model, [holder])['hatch_tags_warning'].include?('Windows'))
exit 1 if $failed.positive?
