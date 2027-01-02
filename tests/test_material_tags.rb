# The colour a new material tag gets, without SketchUp: ruby tests/test_material_tags.rb
require_relative '../ai_sketch_bridge/tag_names'
require_relative '../ai_sketch_bridge/tags'
require_relative '../ai_sketch_bridge/materials'
rgb = ->(name) { AISketchBridge.material_tag_rgb(name) }
def check(label)
  raise "FAILED: #{label}" unless yield

  puts "ok - #{label}"
end
check('a roofing tag is brown, as in the tag set') { rgb.('m_roofing') == [150, 90, 80] }
check('numbered tags go by their own colour, else by their kind') { rgb.('m_concrete#2') == [190, 190, 190] && rgb.('m_concrete#7') == [150, 150, 150] && rgb.('m_metal') == rgb.('m_metal#3') }
check('other tags keep what SketchUp gives them') { rgb.('A-WALL').nil? && rgb.('m_unheard_of').nil? }
puts 'material tags: OK'
