require 'sketchup.rb'
require 'json'
require 'open3'
require 'securerandom'
require 'tmpdir'

module AISketchBridge
  # "AI Connection" window: the remote server token (save, clear, check; only a masked hint is
  # ever shown), whether the bridge is running, and one click to register the MCP gateway in the
  # AI apps on this computer. The AI work itself happens in ChatGPT, Antigravity, Claude or
  # another MCP client, not inside SketchUp.
  module ConnectionDialog
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[DIALOG_TITLE PREF_KEY POLL_INTERVAL MAX_TOKEN_LENGTH].each { |c| remove_const(c) if const_defined?(c, false) }
    DIALOG_TITLE = 'AI Sketch Bridge — Kết nối AI'
    PREF_KEY = 'ai_sketch_bridge_connection_v1'
    POLL_INTERVAL = 0.15
    MAX_TOKEN_LENGTH = 4096

    def self.open
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
        return @dialog
      end

      @dialog = UI::HtmlDialog.new(
        dialog_title: DIALOG_TITLE,
        preferences_key: PREF_KEY,
        scrollable: true,
        resizable: true,
        width: 420,
        height: 560,
        min_width: 360,
        min_height: 420,
        style: UI::HtmlDialog::STYLE_DIALOG
      )
      register_callbacks(@dialog)
      @dialog.set_on_closed { stop_timers }
      @dialog.set_file(File.join(AISketchBridge::EXTENSION_ROOT, 'ui', 'connection.html'))
      @dialog.show
      @dialog
    end

    def self.register_callbacks(dialog)
      dialog.add_action_callback('ready') { |_ctx| refresh }
      dialog.add_action_callback('save_token') { |_ctx, token| save_token(token) }
      dialog.add_action_callback('clear_token') { |_ctx| run_action(['--clear-token'], 'Đã xoá token.') }
      dialog.add_action_callback('check') { |_ctx| run_action(['--check'], nil, show_output: true) }
      dialog.add_action_callback('install_mcp') { |_ctx| run_action(['--install'], 'Đã đăng ký MCP cho các ứng dụng AI.', show_output: true) }
      dialog.add_action_callback('start_bridge') do |_ctx|
        AISketchBridge.start(silent: true)
        refresh
      end
    end

    def self.refresh
      state = {
        'bridge_running' => AISketchBridge.running?,
        'model_title' => model_title,
        'cli_found' => !AISketchBridge.remote_cli_command(require_node: true).nil?,
        'token_hint' => nil
      }
      unless state['cli_found']
        call_js('setState', state)
        return
      end

      run_cli_async(['--token-hint']) do |res|
        line = res[:stdout].to_s.strip.lines.last.to_s.strip
        state['token_hint'] = res[:ok] && !line.empty? && !line.start_with?('[LOI]') ? line : '(unknown)'
        call_js('setState', state)
      end
    end

    def self.save_token(token)
      value = token.to_s.strip
      if value.empty?
        call_js('toast', { 'ok' => false, 'message' => 'Hãy nhập token.' })
        return
      end
      if value.length > MAX_TOKEN_LENGTH || value.match?(/[\x00-\x1f]/)
        call_js('toast', { 'ok' => false, 'message' => 'Token không hợp lệ.' })
        return
      end
      run_action(['--set-token'], 'Đã lưu token. Khởi động lại ứng dụng AI để thấy đủ công cụ.', stdin_data: "#{value}\n")
    end

    # Runs a gateway command; never puts the token or its output into the log.
    def self.run_action(args, success, stdin_data: nil, show_output: false)
      unless AISketchBridge.remote_cli_command(require_node: true)
        call_js('toast', { 'ok' => false, 'message' => 'Không tìm thấy Node.js. Cài Node.js LTS (https://nodejs.org) rồi mở lại cửa sổ này.' })
        return
      end
      call_js('busy', true)
      run_cli_async(args, stdin_data: stdin_data) do |res|
        out = res[:stdout].to_s.strip
        message = if res[:ok]
                    success || (out.empty? ? 'Xong.' : out.lines.last.to_s.strip)
                  else
                    res[:error] || (out.empty? ? 'Thao tác không thành công.' : out.lines.last.to_s.strip)
                  end
        call_js('busy', false)
        call_js('toast', { 'ok' => res[:ok], 'message' => message })
        call_js('showOutput', out) if show_output
        refresh
      end
    end

    def self.run_cli_async(args, stdin_data: nil, &on_done)
      cmd = AISketchBridge.remote_cli_command(require_node: true)
      unless cmd
        on_done&.call({ done: true, ok: false, stdout: '', error: 'Không tìm thấy Node.js.' })
        return
      end

      state = { done: false, ok: false, stdout: '', error: nil }
      Thread.new do
        begin
          out, status = Open3.capture2e(*cmd, *args, stdin_data: stdin_data.to_s)
          state[:stdout] = sanitize(out)
          state[:ok] = status && status.exitstatus.to_i.zero?
        rescue StandardError => e
          state[:error] = e.message
        ensure
          state[:done] = true
        end
      end

      @timers ||= []
      timer = nil
      timer = UI.start_timer(POLL_INTERVAL, true) do
        next unless state[:done]

        UI.stop_timer(timer)
        @timers.delete(timer)
        begin
          on_done&.call(state)
        rescue StandardError => e
          warn "[AI Sketch Bridge] Connection window: #{e.class}: #{e.message}"
        end
      end
      @timers << timer
    end

    def self.stop_timers
      (@timers || []).each { |t| UI.stop_timer(t) rescue nil }
      @timers = []
    end

    def self.call_js(fn, payload)
      return unless @dialog && @dialog.visible?

      json = JSON.generate([payload])[1..-2].gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')
      @dialog.execute_script("window.ASB && window.ASB.#{fn} && window.ASB.#{fn}(#{json});")
    rescue StandardError => e
      warn "[AI Sketch Bridge] Connection window: #{e.class}: #{e.message}"
    end

    def self.sanitize(text)
      out = text.to_s.dup.force_encoding('UTF-8')
      out.valid_encoding? ? out : out.scrub('')
    end

    def self.model_title
      model = Sketchup.active_model
      return '' unless model

      model.title.to_s.empty? ? 'Untitled' : model.title.to_s
    rescue StandardError
      ''
    end

    # The in-SketchUp chat is gone, so a direct API key it kept has no use any more. Remove only
    # the key fields from the chat's own settings file; the server token lives elsewhere.
    def self.drop_legacy_chat_api_key
      file = legacy_chat_settings_path
      return false unless file && File.file?(file) && !File.symlink?(file) && File.size(file) <= 32_768

      data = JSON.parse(File.read(file, encoding: 'UTF-8'))
      return false unless data.is_a?(Hash) && (data.key?('api_key_dpapi') || data.key?('api_key'))

      data.delete('api_key_dpapi')
      data.delete('api_key')
      tmp = "#{file}.tmp"
      File.write(tmp, JSON.pretty_generate(data), encoding: 'UTF-8')
      File.rename(tmp, file)
      true
    rescue StandardError => e
      warn "[AI Sketch Bridge] Could not remove the old chat API key: #{e.class}"
      false
    end

    def self.legacy_chat_settings_path
      return ENV['AI_SKETCH_CHAT_SETTINGS'] if ENV['AI_SKETCH_CHAT_SETTINGS'] && !ENV['AI_SKETCH_CHAT_SETTINGS'].empty?

      if Sketchup.platform == :platform_win
        base = ENV['LOCALAPPDATA'] && !ENV['LOCALAPPDATA'].empty? ? ENV['LOCALAPPDATA'] : File.join(Dir.home, 'AppData', 'Local')
        File.join(base, 'AI-Sketch-Bridge', 'chat_settings.json')
      else
        File.join(Dir.home, '.ai_sketch_bridge', 'chat_settings.json')
      end
    end
  end
end
