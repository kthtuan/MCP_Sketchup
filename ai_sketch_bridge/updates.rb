require 'json'

module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[LATEST_RELEASE_API RELEASES_PAGE UPDATE_PREFS UPDATE_CHECK_SECONDS].each { |c| remove_const(c) if const_defined?(c, false) }
  # Check for updates: asks GitHub for the latest published (signed) release and, when it is
  # newer, offers to open its download page. Nothing is downloaded or installed automatically:
  # the signed .rbz is installed by the user in Extension Manager, then SketchUp is restarted.
  # The daily check runs at most once a day, a few seconds after SketchUp starts, and can be
  # turned off in the menu. It sends no model data, only an anonymous request for the release.
  LATEST_RELEASE_API = 'https://api.github.com/repos/kthtuan/MCP_Sketchup/releases/latest'.freeze
  RELEASES_PAGE = 'https://github.com/kthtuan/MCP_Sketchup/releases/latest'.freeze
  UPDATE_PREFS = 'AISketchBridge'.freeze
  UPDATE_CHECK_SECONDS = 24 * 60 * 60

  # "v1.5.1" -> [1, 5, 1]; nil for anything that is not major.minor.patch.
  def self.parse_version(text)
    m = text.to_s.strip.match(/\Av?(\d+)\.(\d+)\.(\d+)\z/)
    m && m.captures.map(&:to_i)
  end

  def self.newer_version?(latest, current)
    a = parse_version(latest)
    b = parse_version(current)
    !a.nil? && !b.nil? && (a <=> b) == 1
  end

  def self.update_check_due?(last_check, now)
    last = last_check.to_i
    last <= 0 || now.to_i - last >= UPDATE_CHECK_SECONDS || last > now.to_i
  end

  def self.daily_update_check?
    Sketchup.read_default(UPDATE_PREFS, 'daily_update_check', true) != false
  end

  def self.toggle_daily_update_check
    Sketchup.write_default(UPDATE_PREFS, 'daily_update_check', !daily_update_check?)
  end

  # Called once at start-up. Quiet: it only speaks when a newer version exists.
  def self.schedule_daily_update_check
    return unless daily_update_check?
    return unless update_check_due?(Sketchup.read_default(UPDATE_PREFS, 'last_update_check', 0), Time.now)

    UI.start_timer(15, false) { check_for_updates(quiet: true) }
  rescue StandardError
    nil
  end

  def self.check_for_updates(quiet: false)
    unless defined?(Sketchup::Http::Request)
      UI.openURL(RELEASES_PAGE) unless quiet
      return
    end
    request = Sketchup::Http::Request.new(LATEST_RELEASE_API, Sketchup::Http::GET)
    request.headers = { 'Accept' => 'application/vnd.github+json', 'User-Agent' => 'AI-Sketch-Bridge' }
    # Keep a reference until the answer arrives, or Ruby may collect the request.
    @update_request = request
    request.start do |_req, response|
      @update_request = nil
      handle_update_response(response, quiet)
    end
  rescue StandardError => e
    UI.messagebox("Could not check for updates: #{e.message}") unless quiet
  end

  def self.handle_update_response(response, quiet)
    unless response && response.status_code == 200
      UI.messagebox("Could not check for updates (HTTP #{response&.status_code}). Try again later.") unless quiet
      return
    end
    Sketchup.write_default(UPDATE_PREFS, 'last_update_check', Time.now.to_i)
    release = JSON.parse(response.body)
    latest = release['tag_name'].to_s
    current = extension_version
    page = release['html_url'].to_s.start_with?('https://github.com/kthtuan/MCP_Sketchup/') ? release['html_url'] : RELEASES_PAGE

    if newer_version?(latest, current)
      msg = "AI Sketch Bridge #{latest.sub(/\Av/, '')} is available (you have #{current}).\n\n" \
            "Open the download page now?\n\n" \
            "1. Download AI_Sketch_Bridge_#{latest.sub(/\Av/, '')}.rbz.\n" \
            "2. Window > Extension Manager > Install Extension, choose the file, answer Yes to replace the old version.\n" \
            "3. Close SketchUp completely and open it again. The old version stays loaded until you do."
      UI.openURL(page) if UI.messagebox(msg, MB_YESNO) == IDYES
    elsif !quiet
      UI.messagebox("AI Sketch Bridge #{current} is the latest version.")
    end
  rescue JSON::ParserError
    UI.messagebox('Could not read the update information. Try again later.') unless quiet
  end
end
