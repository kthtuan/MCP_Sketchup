require 'fileutils'

module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[VIEW_PRESETS MAX_VIEWS VIEW_KEYS].each { |c| remove_const(c) if const_defined?(c, false) }
  # Where the camera stands, seen from the middle of the model, with +Y as the back and +X as the right.
  # Straight-on views are drawn without perspective, like an elevation or plan.
  VIEW_PRESETS = {
    'front' => [0, -1, 0], 'back' => [0, 1, 0], 'left' => [-1, 0, 0], 'right' => [1, 0, 0], 'top' => [0, 0, 1],
    'front_left' => [-1, -1.4, 0.7], 'front_right' => [1, -1.4, 0.7],
    'back_left' => [-1, 1.4, 0.7], 'back_right' => [1, 1.4, 0.7]
  }.freeze
  MAX_VIEWS = 8
  VIEW_KEYS = %w[name preset eye_mm target_mm perspective fov_deg hide_tags zoom_to_ids].freeze

  # Checks one entry of capture_view's views and fills in its defaults. No SketchUp calls.
  def self.view_spec(item, index)
    raise ArgumentError, "View #{index + 1} must be an object." unless item.is_a?(Hash)

    extra = item.keys - VIEW_KEYS
    raise ArgumentError, "Unknown key in view #{index + 1}: #{extra.first}" unless extra.empty?

    preset = item['preset']
    raise ArgumentError, "preset must be one of #{VIEW_PRESETS.keys.join(', ')}." if preset && !VIEW_PRESETS.key?(preset)

    eye, target = %w[eye_mm target_mm].map { |k| item[k] && triple(item[k], positive: false).map(&:to_f) }
    raise ArgumentError, "View #{index + 1} needs a preset, or eye_mm and target_mm." unless preset ? !(eye || target) : eye && target
    raise ArgumentError, "View #{index + 1}: eye_mm and target_mm must be at least 1 mm apart." if eye && Math.sqrt(eye.zip(target).sum { |a, b| (a - b)**2 }) < 1

    name = item['name'] || preset || "view#{index + 1}"
    raise ArgumentError, 'View name: use 1-32 letters, digits, - or _.' unless name.is_a?(String) && name.match?(/\A[A-Za-z0-9_-]{1,32}\z/)

    fov = item['fov_deg']
    raise ArgumentError, 'fov_deg must be 10-100.' unless fov.nil? || (fov.is_a?(Numeric) && fov.between?(10, 100))

    straight = preset && VIEW_PRESETS[preset].count(0) == 2
    perspective = item.key?('perspective') ? item['perspective'] == true : !straight
    hide = item['hide_tags'] || []
    raise ArgumentError, 'hide_tags must list up to 64 tag names.' unless hide.is_a?(Array) && hide.size <= 64 && hide.all?(String)

    zoom = item['zoom_to_ids'] || []
    raise ArgumentError, 'zoom_to_ids must list up to 64 entity IDs.' unless zoom.is_a?(Array) && zoom.size <= 64

    direction = preset ? VIEW_PRESETS[preset] : target.zip(eye).map { |t, e| e - t }
    upright = direction[0].abs + direction[1].abs > 1e-6 * direction.map(&:abs).max
    { name: name, eye: eye, target: target, direction: direction, up: upright ? [0, 0, 1] : [0, 1, 0],
      perspective: perspective, fov: (fov || 35).to_f, hide: hide, zoom: zoom.map(&:to_s) }
  end

  # Several pictures in one call. The user's camera and tags are put back afterwards.
  def self.capture_views(model, request)
    views = request['views']
    raise ArgumentError, "views must list 1-#{MAX_VIEWS} views." unless views.is_a?(Array) && (1..MAX_VIEWS).cover?(views.size)
    raise ArgumentError, 'Put zoom_to_ids inside each view when you send views.' if request.key?('zoom_to_ids')

    width = request['width'] || 1280
    height = request['height'] || 720
    unless width.is_a?(Integer) && width.between?(320, 1920) && height.is_a?(Integer) && height.between?(240, 1080)
      raise ArgumentError, 'width must be 320–1920 and height must be 240–1080.'
    end
    specs = views.each_with_index.map { |v, i| view_spec(v, i) }
    raise ArgumentError, 'Give every view its own name.' unless specs.map { |s| s[:name].downcase }.uniq.size == specs.size

    base = request['filename'] || "view_#{Time.now.strftime('%Y%m%d_%H%M%S')}"
    base = base.to_s.sub(/\.(png|jpe?g)\z/i, '')
    raise ArgumentError, 'filename: use 1-64 letters, digits, spaces, - or _.' unless base.match?(/\A[\p{L}\p{N}_-][\p{L}\p{N} _-]{0,63}\z/)

    specs.flat_map { |s| s[:hide] }.uniq.each { |t| raise ArgumentError, "Tag not found: #{t}" unless tag_layer(model, t) }
    raise ArgumentError, 'The model is empty.' if model.entities.length.zero?

    FileUtils.mkdir_p(CAPTURES_DIR, :mode => 0700)
    view = model.active_view
    old = view.camera
    kept = Sketchup::Camera.new(old.eye, old.target, old.up, old.perspective?)
    old.perspective? ? kept.fov = old.fov : kept.height = old.height
    pictures = begin
      specs.map do |s|
        path = File.join(CAPTURES_DIR, "#{base}_#{s[:name]}.png")
        raise ArgumentError, 'Capture symlinks are not allowed.' if File.symlink?(path)

        with_hidden_tags(model, s[:hide]) do
          aim(model, view, s)
          ok = view.write_image(filename: path, width: width, height: height, antialias: true)
          raise "SketchUp failed to export view #{s[:name]}." unless ok
        end
        { 'name' => s[:name], 'path' => path }
      end
    ensure
      view.camera = kept
    end
    { 'views' => pictures, 'width' => width, 'height' => height }
  end

  # Hides tags for one picture only: the change is rolled back, so the file is not left modified by it.
  def self.with_hidden_tags(model, names)
    return yield if names.empty?

    model.start_operation('Capture view', true)
    begin
      names.each { |n| tag_layer(model, n).visible = false }
      yield
    ensure
      model.abort_operation
    end
  end

  def self.aim(model, view, spec)
    return frame_box(view, spec, bounds_of(model, spec)) unless spec[:zoom].empty?

    if spec[:eye]
      eye, target = [spec[:eye], spec[:target]].map { |p| Geom::Point3d.new(*p.map(&:mm)) }
      camera = Sketchup::Camera.new(eye, target, Geom::Vector3d.new(*spec[:up]), spec[:perspective])
      spec[:perspective] ? camera.fov = spec[:fov] : camera.height = eye.distance(target) * 0.7
      view.camera = camera
    else
      frame_box(view, spec, model.bounds)
      view.zoom_extents
    end
  end

  def self.bounds_of(model, spec)
    box = Geom::BoundingBox.new
    collect_instances_with_tr(model.entities).each do |e, tr|
      next unless spec[:zoom].include?(e.persistent_id.to_s)

      8.times { |i| box.add(e.definition.bounds.corner(i).transform(tr * e.transformation)) }
    end
    raise ArgumentError, "View #{spec[:name]}: none of zoom_to_ids is in the model." if box.empty?

    box
  end

  # Moves the camera back or in along its own direction until the box fits.
  def self.frame_box(view, spec, box)
    direction = Geom::Vector3d.new(*spec[:direction]).normalize
    size = [box.diagonal, 100.mm].max
    away = spec[:perspective] ? size / (2 * Math.tan(spec[:fov].degrees / 2)) * 1.15 : size * 2
    camera = Sketchup::Camera.new(box.center.offset(direction, away), box.center, Geom::Vector3d.new(*spec[:up]), spec[:perspective])
    spec[:perspective] ? camera.fov = spec[:fov] : camera.height = size * 1.1
    view.camera = camera
  end
end
