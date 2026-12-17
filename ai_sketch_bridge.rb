require 'sketchup.rb'
require 'extensions.rb'

module AISketchBridge
  EXTENSION_ROOT = File.expand_path('ai_sketch_bridge', File.dirname(__FILE__)) unless defined?(EXTENSION_ROOT)

  unless file_loaded?(__FILE__)
    extension = SketchupExtension.new('AI Sketch Bridge', 'ai_sketch_bridge/main')
    extension.description = 'Local MCP bridge for reviewed SketchUp modeling.'
    extension.version = '1.1.2'
    extension.creator = 'HTuan'
    Sketchup.register_extension(extension, true)
    file_loaded(__FILE__)
  end
end

