require 'sketchup.rb'
require 'extensions.rb'

module AISketchBridge
  EXTENSION_ROOT = File.expand_path('ai_sketch_bridge', File.dirname(__FILE__)) unless defined?(EXTENSION_ROOT)

  # Installing over a running copy: SketchUp keeps the old version loaded until it restarts,
  # so say so instead of leaving old menus and tools in place without a word.
  if file_loaded?(__FILE__) && respond_to?(:extension_version)
    installed = File.read(__FILE__)[/extension\.version = '([0-9.]+)'/, 1] rescue nil
    if installed && installed != extension_version
      UI.start_timer(1, false) do
        UI.messagebox("AI Sketch Bridge #{installed} is installed.\n\n" \
                      "Close SketchUp completely and open it again to use it. " \
                      "Until then the old version #{extension_version} keeps running.")
      end
    end
  end

  unless file_loaded?(__FILE__)
    extension = SketchupExtension.new('AI Sketch Bridge', 'ai_sketch_bridge/main')
    extension.description = 'Local MCP bridge for reviewed SketchUp modeling.'
    extension.version = '1.20.0'
    extension.creator = 'HTuan'
    Sketchup.register_extension(extension, true)
    file_loaded(__FILE__)
  end
end

