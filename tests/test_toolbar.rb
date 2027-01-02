# Run with any Ruby 2.7+: ruby tests/test_toolbar.rb
# Loads main.rb with a stand-in SketchUp and presses the toolbar buttons.
MB_YESNO = 4
IDYES = 6
MF_ENABLED = 0
MF_GRAYED = 1
MF_CHECKED = 8
MF_UNCHECKED = 0
TB_NEVER_SHOWN = -1
Object.class_eval do
  def file_loaded?(_path); false; end

  def file_loaded(_path); end
end

module UI
  class Command
    attr_accessor :small_icon, :large_icon, :tooltip, :status_bar_text
    attr_reader :name

    def initialize(name, &action)
      @name = name
      @action = action
    end

    def set_validation_proc(&block); @state = block; end

    def state; @state ? @state.call : MF_ENABLED; end

    def press; @action.call; end
  end

  class Toolbar
    class << self; attr_accessor :last; end
    attr_reader :items

    def initialize(_name)
      @items = []
      Toolbar.last = self
    end

    def add_item(cmd); @items << cmd; end

    def add_separator; @items << nil; end

    def get_last_state; TB_NEVER_SHOWN; end

    def show; end
  end

  class Menu
    class << self; attr_accessor :actions; end
    def add_submenu(_name); Menu.new; end

    def add_item(name, &block)
      (Menu.actions ||= {})[name] = block
      name
    end

    def add_separator; end

    def set_validation_proc(_item); end
  end

  class << self
    attr_accessor :boxes, :timers
    def menu(_name); Menu.new; end

    def inputbox(_prompts, defaults, _lists, _title); defaults; end

    def messagebox(text, _type = nil)
      (self.boxes ||= []) << text
      IDYES
    end
  end
end

module Sketchup
  class AppObserver; end
  class << self
    attr_accessor :status_text
    def require(_path); end
  end
end

load File.expand_path('../ai_sketch_bridge/updates.rb', __dir__)
load File.expand_path('../ai_sketch_bridge/approvals.rb', __dir__)
module AISketchBridge
  module ConnectionDialog
    class << self
      attr_accessor :dropped
      def drop_legacy_chat_api_key; self.dropped = true; end
      def open; end
    end
  end
end
path = File.expand_path('../ai_sketch_bridge/main.rb', __dir__)
eval(File.read(path, encoding: 'UTF-8').sub(/^require 'sketchup.rb'\r?\n/, ''), TOPLEVEL_BINDING, path)

# The real start and stop touch files and timers; only their state matters here.
module AISketchBridge
  class << self
    attr_accessor :log
    def start(silent: false)
      (self.log ||= []) << [:start, silent]
      @timer = 1
    end

    def stop
      (self.log ||= []) << [:stop]
      end_auto_approve
      @timer = nil
    end

    def reload_code!(interactive: false)
      (self.log ||= []) << [:code, interactive]
      true
    end
  end
end

def check(ok, text)
  raise text unless ok
end

B = AISketchBridge
items = UI::Toolbar.last.items
buttons = items.compact
check(buttons.map(&:name) == ['AI Connection', 'Load Tag Template', 'Section Hatch', '2D Technical Look', 'Doors and Windows', '2D Plan', 'Start bridge', 'Stop bridge', 'Reload bridge', 'Auto-approve AI edits'], 'Button order')
check(AISketchBridge::ConnectionDialog.dropped, 'The old chat API key is cleared on load')
check(!UI::Menu.actions.key?('Open AI Chat...') && UI::Menu.actions.key?('AI Connection...'), 'Menu has AI Connection, not the chat')
check(items.count(nil) == 2, 'Two separators')
buttons.each { |b| [b.small_icon, b.large_icon].each { |f| check(File.file?(f), "Missing icon #{f}") } }
%w[connect tags hatch look2d doors plan start stop reload auto].each do |k|
  ["#{k}.svg", "#{k}_24.png", "#{k}_32.png"].each { |f| check(File.file?(File.expand_path("../ai_sketch_bridge/ui/icons/#{f}", __dir__)), "Missing #{f}") }
end
_connect, _tags, _hatch, _look, _doors, _plan, start, stop, reload, auto = buttons

check(start.state == MF_ENABLED && stop.state == MF_GRAYED, 'Stopped: only Start is live')
start.press
check(B.running? && start.state == MF_GRAYED && stop.state == MF_ENABLED, 'Running: only Stop is live')
start.press
check(B.log == [[:start, true]], 'Start is silent and does not start twice')
auto.press
check(B.auto_approve? && auto.state == MF_CHECKED && UI.boxes.size == 1, 'Auto-approve asks once, then shows a tick')
B.log.clear
reload.press
check(B.log == [[:code, false], [:stop], [:start, true]], 'Reload restarts the session')
check(B.running? && !B.auto_approve? && auto.state == MF_UNCHECKED, 'Reload turns auto-approve off')
stop.press
check(!B.running? && stop.state == MF_GRAYED, 'Stop stops')
reload.press
check(B.running?, 'Reload also starts a stopped bridge')
B.log.clear
UI::Menu.actions.fetch('Reload bridge').call
check(B.log.last == [:start, true], 'The menu item does the same')
check(UI.boxes.size == 1, 'Buttons must not open boxes that block the bridge')
puts 'toolbar: OK'
