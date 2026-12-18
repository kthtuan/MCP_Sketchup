require 'sketchup.rb'
require 'json'
require 'base64'
require 'fileutils'
require 'open3'
require 'securerandom'
require 'tmpdir'

module AISketchBridge
  module ChatDialog
    DIALOG_TITLE = 'AI Sketch Bridge — Chat' unless defined?(DIALOG_TITLE)
    PREF_KEY = 'ai_sketch_bridge_chat_v1' unless defined?(PREF_KEY)
    POLL_INTERVAL = 0.15 unless defined?(POLL_INTERVAL)
    MAX_PREVIEW_BYTES = 2 * 1024 * 1024 unless defined?(MAX_PREVIEW_BYTES)

    unless defined?(ALLOWED_PROVIDERS)
      ALLOWED_PROVIDERS = %w[agy gemini codex claude].freeze
    end

    unless defined?(IMAGE_EXT_MIME)
      IMAGE_EXT_MIME = {
        '.png' => 'image/png',
        '.jpg' => 'image/jpeg',
        '.jpeg' => 'image/jpeg',
        '.webp' => 'image/webp',
        '.gif' => 'image/gif'
      }.freeze
    end

    def self.open
      if @dialog && @dialog.visible?
        @dialog.bring_to_front
        return @dialog
      end

      @active_timers ||= []
      @dialog = UI::HtmlDialog.new(
        dialog_title: DIALOG_TITLE,
        preferences_key: PREF_KEY,
        scrollable: true,
        resizable: true,
        width: 440,
        height: 740,
        min_width: 360,
        min_height: 520,
        style: UI::HtmlDialog::STYLE_DIALOG
      )

      register_callbacks(@dialog)
      @dialog.set_on_closed { cleanup_timers }
      @dialog.set_file(File.join(AISketchBridge::EXTENSION_ROOT, 'ui', 'chat.html'))
      @dialog.show
      @dialog
    end

    def self.cleanup_timers
      return unless @active_timers

      @active_timers.each do |tid|
        begin
          UI.stop_timer(tid)
        rescue StandardError
          nil
        end
      end
      @active_timers.clear
    end

    def self.active_model_title
      model = Sketchup.active_model
      return '' unless model

      title = model.title.to_s
      title.empty? ? 'Untitled' : title
    rescue StandardError
      ''
    end

    def self.call_js(fn_name, payload)
      return unless @dialog && @dialog.visible?

      json = JSON.generate(payload)
      json = json.gsub("\u2028", '\\u2028').gsub("\u2029", '\\u2029')
      @dialog.execute_script("window.ASB && window.ASB.#{fn_name} && window.ASB.#{fn_name}(#{json});")
    rescue StandardError => e
      warn "[AI Sketch Bridge Chat] JS call #{fn_name} failed: #{e.class}: #{e.message}"
    end

    def self.sanitize_utf8(str)
      out = str.to_s.dup
      out.force_encoding('UTF-8')
      out = out.scrub('') unless out.valid_encoding?
      out
    end

    def self.parse_json_output(raw)
      text = sanitize_utf8(raw).strip
      return nil if text.empty?

      begin
        parsed = JSON.parse(text)
        return parsed if parsed.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end

      # Fallback: scan lines from the end for a standalone JSON object
      text.lines.reverse_each do |line|
        candidate = line.strip
        next unless candidate.start_with?('{') && candidate.end_with?('}')

        begin
          parsed = JSON.parse(candidate)
          return parsed if parsed.is_a?(Hash)
        rescue JSON::ParserError
          next
        end
      end

      # Last resort: extract outermost {...}
      first_brace = text.index('{')
      last_brace = text.rindex('}')
      if first_brace && last_brace && last_brace > first_brace
        begin
          parsed = JSON.parse(text[first_brace..last_brace])
          return parsed if parsed.is_a?(Hash)
        rescue JSON::ParserError
          nil
        end
      end

      nil
    end

    def self.run_cli_async(args, stdin_data: nil, &on_done)
      cmd = AISketchBridge.remote_cli_command(require_node: true)
      unless cmd
        result = {
          done: true,
          ok: false,
          stdout: '',
          exit_status: -1,
          error: 'Khong tim thay AI Sketch Bridge CLI. Hay cai dat Node.js LTS (https://nodejs.org).'
        }
        on_done.call(result) if on_done
        return
      end

      payload_str = stdin_data.nil? ? nil : stdin_data.to_s.encode('UTF-8', invalid: :replace, undef: :replace)
      state = { done: false, ok: false, stdout: '', exit_status: -1, error: nil }

      Thread.new do
        in_path = nil
        out_path = File.join(Dir.tmpdir, "asb_chat_#{SecureRandom.hex(8)}_out.json")
        begin
          extra_args = ['--out-file', out_path]
          unless payload_str.nil?
            in_path = File.join(Dir.tmpdir, "asb_chat_#{SecureRandom.hex(8)}_in.json")
            File.write(in_path, payload_str, encoding: 'UTF-8')
            extra_args += ['--in-file', in_path]
          end
          out, status_obj = Open3.capture2e(*cmd, *args, *extra_args, stdin_data: payload_str || '')
          payload_str = nil
          status = status_obj ? status_obj.exitstatus.to_i : 0
          file_out = File.file?(out_path) ? File.read(out_path, encoding: 'UTF-8') : ''
          state[:stdout] = sanitize_utf8(file_out.empty? ? out : file_out)
          state[:exit_status] = status
          state[:ok] = (status == 0)
        rescue StandardError => e
          payload_str = nil
          state[:ok] = false
          state[:error] = e.message
        ensure
          File.delete(in_path) if in_path && File.exist?(in_path)
          File.delete(out_path) if out_path && File.exist?(out_path)
          state[:done] = true
        end
      end

      @active_timers ||= []
      timer_id = nil
      timer_id = UI.start_timer(POLL_INTERVAL, true) do
        next unless state[:done]

        if timer_id
          UI.stop_timer(timer_id)
          @active_timers.delete(timer_id)
        end
        begin
          on_done.call(state) if on_done
        rescue StandardError => e
          warn "[AI Sketch Bridge Chat] Async callback error: #{e.class}: #{e.message}"
        end
      end
      @active_timers << timer_id if timer_id
    end

    def self.build_state_payload(cli_data, error_msg: nil)
      base = {
        'cli' => {
          'agy' => { 'installed' => false, 'cmd' => nil },
          'gemini' => { 'installed' => false, 'cmd' => nil },
          'codex' => { 'installed' => false, 'cmd' => nil },
          'claude' => { 'installed' => false, 'cmd' => nil }
        },
        'kts_hint' => '(not set)',
        'settings' => {
          'mode' => 'cli',
          'provider' => 'gemini',
          'api_provider' => 'gemini',
          'model' => '',
          'has_api_key' => false,
          'api_key_hint' => ''
        }
      }
      merged = cli_data.is_a?(Hash) ? base.merge(cli_data) : base
      merged['model_title'] = active_model_title
      merged['bridge_running'] = AISketchBridge.running?
      merged['cli_error'] = error_msg if error_msg && !error_msg.empty?
      merged
    end

    def self.refresh_state_async
      run_cli_async(['--cli-status']) do |res|
        parsed = parse_json_output(res[:stdout])
        err_msg = if parsed
                    nil
                  else
                    res[:error] || (res[:ok] ? nil : res[:stdout].strip)
                  end
        call_js('setState', build_state_payload(parsed, error_msg: err_msg))
      end
    end

    def self.build_attachment(path)
      ext = File.extname(path).downcase
      mime = IMAGE_EXT_MIME[ext]
      is_image = !mime.nil?
      preview_data_url = nil

      if is_image && File.file?(path) && File.size(path) <= MAX_PREVIEW_BYTES
        b64 = Base64.strict_encode64(File.binread(path))
        preview_data_url = "data:#{mime};base64,#{b64}"
      end

      {
        'path' => path,
        'name' => File.basename(path),
        'is_image' => is_image,
        'preview_data_url' => preview_data_url
      }
    end

    def self.handle_send_message(raw_payload)
      # Start MCP bridge silently so CLI/MCP can connect without blocking modal
      AISketchBridge.start(silent: true)

      json_str = raw_payload.is_a?(String) ? raw_payload : JSON.generate(raw_payload)
      req_meta = begin
        JSON.parse(json_str)
      rescue StandardError
        {}
      end

      request_id = SecureRandom.hex(8)
      call_js('onChatStart', request_id)

      run_cli_async(['--chat'], stdin_data: json_str) do |res|
        parsed = parse_json_output(res[:stdout])
        if parsed && parsed.key?('ok')
          call_js('onChatResult', parsed)
        else
          err_text = res[:error]
          if err_text.nil? || err_text.empty?
            out_clean = res[:stdout].to_s.strip
            err_text = out_clean.empty? ? 'Khong nhan duoc phan hoi tu AI CLI.' : out_clean
          end
          call_js(
            'onChatResult',
            {
              'ok' => false,
              'reply' => '',
              'error' => err_text,
              'provider' => req_meta['provider'],
              'mode' => req_meta['mode']
            }
          )
        end
      end
    end

    def self.handle_pick_files
      path = UI.openpanel(
        'Chon anh / file dinh kem',
        '',
        'Images & Docs|*.png;*.jpg;*.jpeg;*.webp;*.pdf;*.json;*.txt||'
      )
      return if path.nil? || path.empty? || !File.file?(path)

      call_js('addAttachments', [build_attachment(path)])
    rescue StandardError => e
      call_js('onActionToast', { 'ok' => false, 'message' => "Khong the mo file: #{e.message}" })
    end

    def self.handle_capture_viewport
      model = Sketchup.active_model
      unless model
        call_js('onActionToast', { 'ok' => false, 'message' => 'Hay mo mot model SketchUp truoc.' })
        return
      end

      captures_dir = defined?(AISketchBridge::CAPTURES_DIR) ? AISketchBridge::CAPTURES_DIR : File.join(Dir.home, '.ai_sketch_bridge', 'captures')
      FileUtils.mkdir_p(captures_dir, mode: 0700)
      filename = "chat_view_#{Time.now.strftime('%Y%m%d_%H%M%S')}_#{SecureRandom.hex(2)}.png"
      out_path = File.join(captures_dir, filename)

      ok = model.active_view.write_image(
        filename: out_path,
        width: 960,
        height: 540,
        antialias: true,
        compression: 0.9
      )
      unless ok && File.file?(out_path)
        call_js('onActionToast', { 'ok' => false, 'message' => 'Khong the chup goc nhin SketchUp.' })
        return
      end

      call_js('addAttachments', [build_attachment(out_path)])
      call_js('onActionToast', { 'ok' => true, 'message' => 'Da chup goc nhin hien tai.' })
    rescue StandardError => e
      call_js('onActionToast', { 'ok' => false, 'message' => "Loi chup goc nhin: #{e.message}" })
    end

    def self.handle_undo_last
      Sketchup.send_action('editUndo:')
      call_js('onActionToast', { 'ok' => true, 'message' => 'Da Undo thao tac gan nhat.' })
    rescue StandardError => e
      call_js('onActionToast', { 'ok' => false, 'message' => "Khong the Undo: #{e.message}" })
    end

    def self.handle_cli_action(flag, provider, start_toast: nil, success_fallback: nil)
      prov = provider.to_s.strip.downcase
      unless ALLOWED_PROVIDERS.include?(prov)
        call_js('onActionToast', { 'ok' => false, 'message' => "Provider khong hop le: #{prov}" })
        return
      end

      call_js('onActionToast', { 'ok' => true, 'message' => start_toast }) if start_toast

      run_cli_async([flag, prov]) do |res|
        parsed = parse_json_output(res[:stdout])
        if parsed
          ok = parsed.key?('ok') ? parsed['ok'] == true : res[:ok]
          msg = parsed['message'] || parsed['error'] || (ok ? success_fallback : 'Thao tac that bai.')
        else
          ok = res[:ok]
          out_clean = res[:stdout].to_s.strip
          msg = res[:error] || (out_clean.empty? ? (ok ? success_fallback : 'Thao tac that bai.') : out_clean)
        end
        call_js('onActionToast', { 'ok' => ok, 'message' => msg.to_s })
        refresh_state_async
      end
    end

    def self.handle_save_ai_settings(raw_payload)
      json_str = raw_payload.is_a?(String) ? raw_payload : JSON.generate(raw_payload)
      run_cli_async(['--save-ai-settings'], stdin_data: json_str) do |res|
        parsed = parse_json_output(res[:stdout])
        if res[:ok] && parsed && (parsed.key?('cli') || parsed.key?('settings'))
          call_js('setState', build_state_payload(parsed))
          call_js('onActionToast', { 'ok' => true, 'message' => 'Da luu cai dat AI.' })
        elsif res[:ok]
          call_js('onActionToast', { 'ok' => true, 'message' => 'Da luu cai dat AI.' })
          refresh_state_async
        else
          err = (parsed && (parsed['error'] || parsed['message'])) || res[:error] || res[:stdout].to_s.strip
          err = 'Khong the luu cai dat AI.' if err.to_s.empty?
          call_js('onActionToast', { 'ok' => false, 'message' => err.to_s })
        end
      end
    end

    def self.handle_save_kts_token(token)
      token_str = token.to_s.strip
      if token_str.empty?
        call_js('onActionToast', { 'ok' => false, 'message' => 'Vui long nhap KTS API Token.' })
        return
      end

      stdin_payload = token_str + "\n"
      token_str = nil

      run_cli_async(['--set-token'], stdin_data: stdin_payload) do |res|
        out_clean = res[:stdout].to_s.strip
        msg = res[:error] || (out_clean.empty? ? (res[:ok] ? 'Da luu KTS API Token.' : 'Luu KTS API Token that bai.') : out_clean)
        call_js('onActionToast', { 'ok' => res[:ok], 'message' => msg })
        refresh_state_async
      end
      stdin_payload = nil
    end

    def self.handle_clear_kts_token
      run_cli_async(['--clear-token']) do |res|
        out_clean = res[:stdout].to_s.strip
        msg = res[:error] || (out_clean.empty? ? (res[:ok] ? 'Da xoa KTS API Token.' : 'Xoa KTS API Token that bai.') : out_clean)
        call_js('onActionToast', { 'ok' => res[:ok], 'message' => msg })
        refresh_state_async
      end
    end

    def self.handle_check_kts_status
      run_cli_async(['--check']) do |res|
        out_clean = res[:stdout].to_s.strip
        msg = res[:error] || (out_clean.empty? ? 'Khong co phan hoi tu --check.' : out_clean)
        call_js('onActionToast', { 'ok' => res[:ok], 'message' => msg })
        refresh_state_async
      end
    end

    def self.register_callbacks(dialog)
      dialog.add_action_callback('ready') do |_ctx|
        refresh_state_async
      end

      dialog.add_action_callback('send_message') do |_ctx, json_str|
        handle_send_message(json_str)
      end

      dialog.add_action_callback('pick_files') do |_ctx|
        handle_pick_files
      end

      dialog.add_action_callback('capture_viewport') do |_ctx|
        handle_capture_viewport
      end

      dialog.add_action_callback('undo_last') do |_ctx|
        handle_undo_last
      end

      dialog.add_action_callback('cli_login') do |_ctx, provider|
        handle_cli_action(
          '--cli-login',
          provider,
          start_toast: "Dang mo trinh duyet dang nhap #{provider}...",
          success_fallback: "Da mo cua so dang nhap #{provider}."
        )
      end

      dialog.add_action_callback('cli_install') do |_ctx, provider|
        handle_cli_action(
          '--cli-install',
          provider,
          start_toast: "Dang cai dat #{provider} CLI, vui long cho...",
          success_fallback: "Da cai dat #{provider} CLI."
        )
      end

      dialog.add_action_callback('save_ai_settings') do |_ctx, json_str|
        handle_save_ai_settings(json_str)
      end

      dialog.add_action_callback('save_kts_token') do |_ctx, token|
        handle_save_kts_token(token)
      end

      dialog.add_action_callback('clear_kts_token') do |_ctx|
        handle_clear_kts_token
      end

      dialog.add_action_callback('check_kts_status') do |_ctx|
        handle_check_kts_status
      end
    end
  end
end
