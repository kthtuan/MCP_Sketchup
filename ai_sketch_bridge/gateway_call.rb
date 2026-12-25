require 'json'
require 'open3'
require 'securerandom'
require 'tmpdir'

module AISketchBridge
  # Runs one command of the Node gateway and returns { ok:, text:, error: }.
  #
  # SketchUp on Windows is a program without a console, and what Node prints there can come back
  # empty although the command worked. So the gateway also writes its answer to a file this names
  # (--out-file), and that file is read first. `input` goes in through a file as well (--in-file).
  # A secret goes in as `secret`, through stdin only, and never touches the disk.
  def self.gateway_call(cmd, args, input: nil, secret: nil)
    stem = File.join(Dir.tmpdir, "asb_#{SecureRandom.hex(12)}")
    files = { '--out-file' => "#{stem}_out.json" }
    if input
      files['--in-file'] = "#{stem}_in.json"
      File.write(files['--in-file'], input, encoding: 'UTF-8', perm: 0o600)
    end
    extra = cmd.length > 1 ? files.to_a.flatten : [] # Bridge.exe alone does not know these options
    printed, status = Open3.capture2e(*cmd, *args, *extra, stdin_data: (secret || input).to_s)
    answer = read_gateway_answer(files['--out-file'])
    return { ok: answer['exit'] == 0, text: answer['text'].to_s, error: nil } if answer

    { ok: !status.nil? && status.success? == true, text: clean_gateway_text(printed), error: nil }
  rescue StandardError => e
    { ok: false, text: '', error: e.message }
  ensure
    files&.each_value { |path| File.delete(path) if File.file?(path) }
  end

  def self.read_gateway_answer(path)
    return nil unless File.file?(path)

    answer = JSON.parse(File.read(path, encoding: 'UTF-8'))
    answer.is_a?(Hash) && answer.key?('exit') ? answer : nil
  rescue JSON::ParserError, SystemCallError
    nil
  end

  def self.clean_gateway_text(text)
    text.to_s.dup.force_encoding('UTF-8').scrub('')
  end
end
