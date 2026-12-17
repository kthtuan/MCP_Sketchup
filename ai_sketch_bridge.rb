require 'sketchup.rb'
require 'extensions.rb'

module AISketchBridge
  unless file_loaded?(__FILE__)
    extension = SketchupExtension.new('AI Sketch Bridge', 'ai_sketch_bridge/main')
    extension.description = 'Local MCP bridge for reviewed SketchUp modeling.'
    extension.version = '1.0.1'
    extension.creator = 'HTuan'
    Sketchup.register_extension(extension, true)
    file_loaded(__FILE__)
  end
end

