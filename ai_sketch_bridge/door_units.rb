require 'json'

# Puts doors and windows of the type library into the openings of walls, and changes them in place.
# The shape comes from the planning server through the Node gateway, which holds the token. The
# finished component remembers its spec, so another type, size or hinge side is a rebuild, never a stretch.
module AISketchBridge
  # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
  %i[DOOR_DICT DOOR_PLAN_SECONDS].each { |c| remove_const(c) if const_defined?(c, false) }
  DOOR_DICT = 'AISketchBridge'.freeze
  DOOR_PLAN_SECONDS = 25
  # Plans kept from before a reload may come from an older server.
  @door_plans = nil

  # MCP command. The dialog uses the same parts, with the server call in the background.
  def self.place_doors(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)
    ensure_root_editing_context(model)
    DoorLibrary.check_tag_map(request['tag_map']) if request.key?('tag_map')

    scene = door_scene(model)
    targets, skipped = door_targets(model, scene, request)
    if request['dry_run'] == true
      return { 'dry_run' => true, 'openings' => targets.map { |t| door_row(t) }, 'skipped' => skipped, 'tag_map' => door_tag_map(model),
               'tag_suggestion' => DoorLibrary.suggest_tags(model.layers.map(&:name), door_tag_map(model)),
               'note' => 'Nothing was built. Openings are read from the walls as they are now.' }
    end

    targets, untyped = targets.partition { |t| t[:spec] }
    skipped += untyped.map { |t| door_row(t).merge('reason' => "No type given for this #{t[:kind]}: send #{t[:kind]}_type, or type for the opening itself.") }
    raise ArgumentError, "Nothing to place. #{skipped.first(5).map { |s| s['reason'] }.uniq.join(' ')}" if targets.empty?

    changes = door_wall_changes(targets)
    missing = door_missing(model, targets)
    fetch_door_plans(missing) { |args| run_plan_cli('plan_doors', args) }
    count = targets.group_by { |t| t[:spec] }.map { |s, list| "#{list.size} x #{s['type']} #{DoorLibrary.size_text(s)}" }
    replaced = targets.count { |t| t[:door] }
    model_name = model.title.empty? ? 'Untitled' : model.title
    raise 'User declined in SketchUp.' unless confirm_edit("Place #{targets.size} doors and windows in #{model_name}?" \
      "#{replaced.positive? ? " #{replaced} standing there now will be replaced." : ''}" \
      "#{changes.empty? ? '' : " #{changes.size} #{changes.size == 1 ? 'wall gets' : 'walls get'} new or changed openings."}\n\n#{count.first(20).join("\n")}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    door_commit(model, targets, request['tag_map'], changes).merge('skipped' => skipped)
  end

  # Walls with their openings, and the library units already in the model. A part that is in the
  # model several times (a copied storey) is taken once: a change shows in every copy.
  def self.door_scene(model)
    seen = {}
    # The cut faces of a section carry the tags of what they cut; they are no finish and no wall.
    drawn = model.entities.reject { |e| e.is_a?(Sketchup::Group) && (e.get_attribute(SECTION_DICT, 'section_faces') || e.get_attribute(SECTION_DICT, 'key_board')) }
    nodes = collect_instances_with_tr(drawn).reject { |e, _| seen[e.entityID] || !(seen[e.entityID] = true) }
    doors = []
    walls = []
    inside = {}
    walk = ->(d) { d.entities.each { |e| (inside[e.entityID] = true) && walk.call(e.definition) if e.respond_to?(:definition) } }
    model.definitions.each { |d| walk.call(d) if door_record(d) }
    nodes.reject! { |e, _| inside[e.entityID] }
    nodes.each do |entity, parent_tr|
      record = door_record(entity.definition)
      if record
        doors << { entity: entity, parent_tr: parent_tr, record: record }
      elsif entity.layer.name !~ OPENING_TAG_RE && entity.name !~ FRAME_NAME_RE
        # A wall that turns corners counts once for each of its straight stretches.
        read_walls(entity, parent_tr).each do |wall|
          o = wall[:origin]
          walls << { entity: entity, parent_tr: parent_tr, read: wall, finish: !finish_kind(entity).nil?,
                     flat: { origin: [o.x.to_mm, o.y.to_mm, o.z.to_mm], along: [wall[:along].x, wall[:along].y], length: wall[:length],
                             height: wall[:height], thickness: wall[:thickness].to_mm } }
        end
      end
    end
    { nodes: nodes, walls: walls, doors: doors, finishes: door_finishes(nodes) }
  end

  # Floors and wall finishes, as eight corners in world mm: a unit stands on the one and is as deep as the other.
  def self.door_finishes(nodes)
    nodes.filter_map do |entity, parent_tr|
      kind = finish_kind(entity)
      next unless kind

      tr = parent_tr * entity.transformation
      { kind: kind =~ /FLOOR/i ? 'floor' : 'wall', corners: (0..7).map { |i| entity.definition.bounds.corner(i).transform(tr).to_a.map(&:to_mm) } }
    end
  end

  # The A-FINISH- group a part lies in, or nil.
  def self.finish_kind(entity)
    holder = entity.parent
    group = holder.is_a?(Sketchup::ComponentDefinition) && holder.instances.first
    group && [group.layer&.name, group.name].compact.find { |n| n =~ /\AA-FINISH-(FLOOR|WALL)/i }
  end

  def self.door_record(definition)
    text = definition.get_attribute(DOOR_DICT, 'door_spec')
    spec = text && JSON.parse(text)
    spec.is_a?(Hash) ? { 'spec' => spec, 'code' => definition.get_attribute(DOOR_DICT, 'door_code').to_s, 'key' => DoorLibrary.key(spec) } : nil
  rescue JSON::ParserError
    nil
  end

  # Where a unit stands now, whatever was done to it by hand: corner, x axis, size after scaling.
  # mirror: it was turned over left to right. Corner and x axis are then those it would have without.
  def self.door_stand(door)
    tr = door[:parent_tr] * door[:entity].transformation
    x = Geom::Vector3d.new(1, 0, 0).transform(tr)
    z = Geom::Vector3d.new(0, 0, 1).transform(tr)
    o = Geom::Point3d.new(0, 0, 0).transform(tr)
    spec = door[:record]['spec']
    corner = [o.x.to_mm, o.y.to_mm, o.z.to_mm]
    x_axis = [x.x.to_f / x.length.to_f, x.y.to_f / x.length.to_f]
    width = spec['width_mm'] * x.length.to_f
    y = Geom::Vector3d.new(0, 1, 0).transform(tr)
    mirror = x.x.to_f * y.y.to_f - x.y.to_f * y.x.to_f < 0
    corner, x_axis = [corner[0] + x_axis[0] * width, corner[1] + x_axis[1] * width, corner[2]], x_axis.map(&:-@) if mirror
    { corner: corner, x_axis: x_axis, width: width, height: spec['height_mm'] * z.length.to_f, mirror: mirror }
  end

  def self.door_centre(scene, wall)
    z = wall[:flat][:origin][2]
    level = scene[:walls].select { |w| (w[:flat][:origin][2] - z).abs < 1500 }
    ends = level.flat_map do |w|
      o, a, l = w[:flat].values_at(:origin, :along, :length)
      [[o[0], o[1]], [o[0] + a[0] * l, o[1] + a[1] * l]]
    end
    xs, ys = ends.transpose
    [(xs.min + xs.max) / 2.0, (ys.min + ys.max) / 2.0]
  end

  # One opening of a wall as a target: what stands in it and which way it faces.
  def self.door_target(scene, wall, opening)
    door = scene[:doors].find do |d|
      s = d[:stand] ||= door_stand(d)
      DoorLibrary.in_opening?(wall[:flat], opening, s[:corner], s[:x_axis], s[:width])
    end
    a = wall[:flat][:along]
    outward = if door
                x = door[:stand][:x_axis]
                x[0] * a[0] + x[1] * a[1] >= 0 ? 1 : -1
              else
                DoorLibrary.outward(wall[:flat], door_centre(scene, wall))
              end
    { wall: wall, finishes: scene[:finishes], opening: opening, kind: opening[:kind], door: door, outward: outward }
  end

  # A target for an opening that is cut together with the unit.
  def self.door_new_target(scene, wall, opening)
    { wall: wall, finishes: scene[:finishes], opening: opening, kind: opening[:kind], door: nil, new: true, outward: DoorLibrary.outward(wall[:flat], door_centre(scene, wall)) }
  end

  # selected: what counts as the selection, when it was noted before a group was closed.
  def self.door_targets(model, scene, request, selected = model.selection)
    skipped = []
    targets = []
    own = {}
    ids = ->(key) { Array(request[key]).map(&:to_s) }
    picked = request['selection'] == true ? door_selection(scene, selected) : { walls: [], doors: [] }
    wall_ids = ids.call('wall_ids')
    # Tiles and cladding have the same openings as the wall behind them, but no unit belongs in them.
    walls = scene[:walls].select { |w| (request['all'] == true && !w[:finish]) || wall_ids.include?(w[:entity].persistent_id.to_s) } | picked[:walls]
    (wall_ids - walls.map { |w| w[:entity].persistent_id.to_s }).each { |id| skipped << { 'wall_id' => id, 'reason' => 'Not one straight wall, or not found: give the id of the wall part itself.' } }

    Array(request['openings']).each do |row|
      raise ArgumentError, 'Each opening must be an object with wall_id and opening_id, or wall_id and from_mm, width_mm, height_mm for a new one.' unless row.is_a?(Hash) && row['wall_id'] && (row['opening_id'] || row['from_mm'])

      same = scene[:walls].select { |w| w[:entity].persistent_id.to_s == row['wall_id'].to_s }
      raise ArgumentError, "Wall #{row['wall_id']} turns corners or has walls joined to it: cut new openings in it with the Doors and Windows window, or build it as one wall for each straight side." if row['opening_id'].nil? && same.size > 1

      wall = same.find { |w| w[:read][:state][:openings].any? { |o| o[:id] == row['opening_id'] } } || same.first
      raise ArgumentError, "Wall #{row['wall_id']} not found, or not one straight wall: give the id of the wall part itself." if row['opening_id'].nil? && wall.nil?

      if row['opening_id'].nil?
        targets << door_new_target(scene, wall, WallOpenings.fresh(row['from_mm'], row['width_mm'], row['height_mm'], row['sill_mm'], wall[:read][:state][:base])).merge(row: row)
        next
      end
      opening = wall && wall[:read][:state][:openings].find { |o| o[:id] == row['opening_id'] }
      raise ArgumentError, "Opening #{row['opening_id']} of wall #{row['wall_id']} not found. inspect_entities lists the openings of a wall." unless opening

      own[[wall[:entity].entityID, opening[:id]]] = row
      targets << door_target(scene, wall, opening)
    end
    walls.each { |w| w[:read][:state][:openings].each { |o| targets << door_target(scene, w, o) unless own[[w[:entity].entityID, o[:id]]] } }

    door_ids = ids.call('door_ids')
    doors = scene[:doors].select { |d| door_ids.include?(d[:entity].persistent_id.to_s) } | picked[:doors]
    (door_ids - doors.map { |d| d[:entity].persistent_id.to_s }).each { |id| skipped << { 'door_id' => id, 'reason' => 'Not a door of the type library, or not found.' } }
    doors.each do |door|
      next if targets.any? { |t| t[:door].equal?(door) }

      targets << (door_home(scene, door) || { door: door, kind: door[:record]['code'].start_with?('W') ? 'window' : 'door' })
    end

    targets.reject! do |t|
      other = t[:wall] && !t[:door] && door_occupant(scene, t)
      asked = t[:wall] && ((own[[t[:wall][:entity].entityID, t[:opening][:id]]] || {})['opening_shape'] || request['opening_shape'])
      free = t[:wall] && !t[:opening][:shape] && !asked
      reason = if other
                 "'#{other.name.empty? ? other.definition.name : other.name}' (id #{other.persistent_id}) already stands in this opening: remove it first."
               elsif free
                 'This opening has a free shape, not a rectangle, one arc over straight jambs or a circle: give opening_shape to change it, or use plan_arch_opening.'
               end
      skipped << door_row(t).merge('reason' => reason) if reason
      reason
    end
    raise ArgumentError, "At most #{DoorLibrary::MAX_TARGETS} openings per call; this one has #{targets.size}." if targets.size > DoorLibrary::MAX_TARGETS

    targets.each do |t|
      row = t[:row] || (t[:wall] ? own[[t[:wall][:entity].entityID, t[:opening][:id]]] || {} : {})
      door_settle(t, row, request)
    end
    [targets, skipped]
  end

  # The type, size and settings of one target. opening_shape gives the opening another head first.
  def self.door_settle(target, row, request)
    old = target[:door] && target[:door][:record]['spec']
    type = row['type'] || request['type'] || request["#{target[:kind]}_type"] || (old && old['type'])
    if (row.key?('flip') ? row['flip'] : request['flip']) == true
      target[:outward] ? target[:outward] = -target[:outward] : target[:round] = true
    end
    return unless type

    given = DoorLibrary::SETTINGS.each_with_object({}) { |k, h| h[k] = row.key?(k) ? row[k] : request[k] }
    settings = DoorLibrary.settings_for(type, given, old)
    # A company file is as it was drawn: no hinge side or swing to choose.
    if type == CompanyDoors::TYPE
      settings = settings.slice('options')
      wanted = row.key?('mirror') ? row['mirror'] : request['mirror']
      target[:mirror] = wanted.nil? ? !!(old && old['type'] == type && (target[:door][:stand] ||= door_stand(target[:door]))[:mirror]) : wanted
    end
    change = DoorLibrary::OPENING_KEYS.map { |k| row[k] || request[k] }
    if target[:wall]
      base = target[:wall][:read][:state][:base]
      # Another kind of unit than before, and no sill given: a window does not stay down to the floor.
      stand = change[2].nil? && !(old && old['type'] == type) ? request['stand'] : nil
      o = WallOpenings.seated(target[:opening], stand, change[1], base)
      o = WallOpenings.adjusted(o, *change, base)
      o = WallOpenings.refined(o, base) || o
      target[:opening] = o
      seat = target[:seat] = DoorLibrary.seat(target[:wall][:flat], o, target[:finishes] || [])
      thickness = seat[:flat][:thickness]
      lift = seat[:lift]
      floor = o[:kind] == 'door'
    else
      s = target[:door][:stand] ||= door_stand(target[:door])
      change[2] = nil # without a wall there is nothing to measure a sill from
      o = WallOpenings.adjusted(DoorLibrary.as_opening(old, s[:width], s[:height]), *change, 0.0)
      thickness = old['wall_mm']
      floor = old['at_floor'] == true && o[:shape] != 'round'
    end
    target[:spec] = DoorLibrary.spec(type, o[:to] - o[:from], o[:head] - o[:sill] - lift.to_f, thickness, settings, floor, WallOpenings.shape_row(o))
  end

  # Walls whose outline has to change before the units go in: an opening is new, got another size or
  # shape, or its arc was drawn coarser than the frame that stands in it.
  def self.door_wall_changes(targets)
    targets.select { |t| t[:wall] && t[:spec] }.group_by { |t| [t[:wall][:entity].entityID, t[:wall][:read][:part]] }.values.filter_map do |list|
      wall = list.first[:wall]
      now = wall[:read][:state][:openings]
      known = list.reject { |t| t[:new] }
      pairs = now.map { |o| known.find { |t| t[:opening][:id] == o[:id] }.then { |t| [t ? t[:opening] : o, t] } } + (list - known).map { |t| [t[:opening], t] }
      next if known.size == list.size && pairs.map(&:first).zip(now).all? { |a, b| a.equal?(b) }

      WallOpenings.apart(pairs.map(&:first))
      fresh = WallOpenings.number(pairs.map { |o, t| o.merge(target: t) })
      part_numbers(fresh, wall[:read][:part]) if wall[:read][:part]
      fresh.each { |o| o.delete(:target)&.store(:final_id, o[:id]) }
      { wall: wall, openings: fresh, rings: checked_rings(wall[:read], fresh) }
    end
  end

  # The opening a unit stands in, or nil for a unit without a straight wall around it.
  def self.door_home(scene, door)
    s = door[:stand] ||= door_stand(door)
    scene[:walls].each do |w|
      o = w[:read][:state][:openings].find { |x| DoorLibrary.in_opening?(w[:flat], x, s[:corner], s[:x_axis], s[:width]) }
      return door_target(scene, w, o).merge(door: door) if o
    end
    nil
  end

  # What the user selected: walls and units, also inside selected groups, and a selected part of either.
  def self.door_selection(scene, selected)
    chosen = selected.select { |e| e.respond_to?(:definition) }
    inside = {}
    add = lambda do |entity, depth|
      next if inside[entity.entityID] || depth > 8

      inside[entity.entityID] = true
      entity.definition.entities.each { |e| add.call(e, depth + 1) if e.respond_to?(:definition) } unless door_record(entity.definition)
    end
    chosen.each { |e| add.call(e, 0) }
    { walls: scene[:walls].select { |w| inside[w[:entity].entityID] }, doors: scene[:doors].select { |d| inside[d[:entity].entityID] } }
  end

  # Something else that already fills the opening, such as a door from another library.
  def self.door_occupant(scene, target)
    f = target[:wall][:flat]
    o = target[:opening]
    corner = lambda do |u, v, d|
      Geom::Point3d.new((f[:origin][0] + f[:along][0] * u - f[:along][1] * d).mm, (f[:origin][1] + f[:along][1] * u + f[:along][0] * d).mm, (f[:origin][2] + v).mm)
    end
    space = Geom::BoundingBox.new
    [o[:from] - 150, o[:to] + 150].product([o[:sill] - 150, o[:head] + 150], [-1200, f[:thickness] + 1200]).each { |u, v, d| space.add(corner.call(u, v, d)) }
    middle = corner.call((o[:from] + o[:to]) / 2, (o[:sill] + o[:head]) / 2, f[:thickness] / 2)
    hit = scene[:nodes].find do |entity, parent_tr|
      next if entity.equal?(target[:wall][:entity])

      box = Geom::BoundingBox.new
      8.times { |i| box.add(entity.definition.bounds.corner(i).transform(parent_tr * entity.transformation)) }
      next if box.empty? || !space.contains?(box.min) || !space.contains?(box.max)

      width = o[:to] - o[:from]
      box.depth.to_mm > (o[:head] - o[:sill]) * 0.7 && [box.width, box.height].max.to_mm > width * 0.5 &&
        Math.hypot(box.center.x.to_mm - middle.x.to_mm, box.center.y.to_mm - middle.y.to_mm) < width / 2
    end
    hit && hit.first
  end

  def self.door_row(target)
    row = { 'kind' => target[:kind] }
    if target[:wall]
      o = target[:opening]
      row.merge!('wall_id' => target[:wall][:entity].persistent_id.to_s, 'wall' => target[:wall][:entity].name, 'opening_id' => o[:id],
                 'width_mm' => (o[:to] - o[:from]).round(1), 'height_mm' => (o[:head] - o[:sill]).round(1), 'sill_mm' => o[:sill].round(1),
                 'wall_mm' => target[:wall][:flat][:thickness].round(1), **WallOpenings.shape_row(o))
    end
    if target[:door]
      row.merge!('door_id' => target[:door][:entity].persistent_id.to_s, 'code' => target[:door][:record]['code'], 'type_now' => target[:door][:record]['spec']['type'])
    end
    row['type'] = target[:spec]['type'] if target[:spec]
    row
  end

  def self.door_tag_map(model)
    JSON.parse(model.get_attribute(DOOR_DICT, 'door_tag_map') || '{}')
  rescue JSON::ParserError
    {}
  end

  # Specs neither built in this model nor planned in this SketchUp session.
  def self.door_missing(model, targets)
    @door_plans ||= {}
    built = door_definitions(model)
    # A company file is on this computer: nothing to ask the server.
    specs = targets.map { |t| t[:spec] }.reject { |s| s['type'] == CompanyDoors::TYPE }.uniq { |s| DoorLibrary.key(s) }
    raise ArgumentError, "At most #{DoorLibrary::MAX_SPECS} different doors per call; this one has #{specs.size}." if specs.size > DoorLibrary::MAX_SPECS

    specs.reject { |s| @door_plans[DoorLibrary.key(s)] || built[DoorLibrary.key(s)] }
  end

  def self.door_definitions(model)
    model.definitions.each_with_object({}) do |d, h|
      record = door_record(d)
      h[record['key']] ||= d if record
    end
  end

  # Asks for the plans in as few calls as the server allows. The block sends one plan_doors call.
  def self.fetch_door_plans(specs)
    left = specs.each_with_index.to_h { |s, i| ["U#{i + 1}", s] }
    until left.empty?
      begin
        plan = yield(DoorLibrary.plan_arguments(left))
      rescue StandardError => e
        raise DoorLibrary.explain(e.message, left)
      end
      found = store_door_plans(left, plan)
      raise 'The planning server returned none of the doors asked for.' if found.empty?

      left = left.reject { |name, _| found.include?(name) }
    end
  end

  def self.store_door_plans(named, plan)
    units = DoorLibrary.units(plan, named.keys)
    units.each { |name, unit| @door_plans[DoorLibrary.key(named[name])] = unit }
    units.keys
  end

  # One planning call through the Node gateway, which reads the token itself. Blocks for a second or two.
  def self.run_plan_cli(tool, arguments)
    cmd = remote_cli_command(require_node: true)
    raise 'Node.js was not found. The door library needs it to reach the planning server: install Node.js LTS and try again.' unless cmd

    Sketchup.status_text = 'AI Sketch Bridge: planning doors...'
    reply = nil
    worker = Thread.new { reply = gateway_call(cmd, ['--plan', tool], input: JSON.generate(arguments)) }
    worker.report_on_exception = false
    unless worker.join(DOOR_PLAN_SECONDS)
      worker.kill
      raise 'The planning server did not answer in time. Try again.'
    end
    plan_answer(reply)
  ensure
    Sketchup.status_text = ''
  end

  # The same call in the background, for the window: the block gets the plan, or nil and what went wrong.
  def self.run_plan_async(tool, arguments, &done)
    cmd = remote_cli_command(require_node: true)
    return done.call(nil, 'Không tìm thấy Node.js. Cài Node.js LTS rồi thử lại.') unless cmd

    answer = nil
    Thread.new do
      answer = [plan_answer(gateway_call(cmd, ['--plan', tool], input: JSON.generate(arguments))), nil]
    rescue StandardError => e
      answer = [nil, e.message]
    end
    give_up = Time.now + DOOR_PLAN_SECONDS
    timer = UI.start_timer(0.2, true) do
      answer ||= [nil, 'Máy chủ không trả lời kịp. Thử lại sau.'] if Time.now > give_up
      next unless answer

      UI.stop_timer(timer)
      done.call(*answer)
    end
  end

  # The plan out of what gateway_call returned; otherwise raises with whatever the gateway did say.
  def self.plan_answer(reply)
    raise "Node.js could not be started: #{reply[:error]}" if reply[:error]

    lines = reply[:text].to_s.lines.map(&:strip).reject(&:empty?)
    answer = parse_plan_line(lines.reverse.find { |line| line.start_with?('{') })
    return answer['result'] if answer && answer['ok'] == true
    raise answer['error'].to_s if answer && !answer['error'].to_s.empty?

    raise 'Node.js ran but SketchUp got no answer from it.' if lines.empty?

    raise "The planning server gave no usable answer: #{lines.last[0, 300]}"
  end

  def self.parse_plan_line(line)
    answer = JSON.parse(line.to_s)
    answer.is_a?(Hash) ? answer : nil
  rescue JSON::ParserError
    nil
  end

  # Builds the missing components and puts every unit in its place, as one Undo step.
  def self.door_commit(model, targets, new_tags = nil, changes = door_wall_changes(targets))
    placements = []
    notes = []
    layers_before = model.layers.map(&:name)
    own = changes.map { |c| c[:wall][:entity] }.select { |e| run_made_all?([e]) }
    model.start_operation('Place Doors', true)
    begin
      map = door_tag_map(model).merge(new_tags || {})
      model.set_attribute(DOOR_DICT, 'door_tag_map', JSON.generate(map)) if new_tags && !new_tags.empty?
      changes.each { |c| rebuild_wall(model, c[:wall][:entity], c[:wall][:parent_tr], c[:wall][:read], c[:openings], *c[:rings]) }
      built = door_definitions(model)
      replaced = []
      @door_users = Hash.new { |h, k| h[k] = [] }
      model.definitions.each { |d| (record = door_record(d)) && @door_users[record['code']].concat(d.instances) }
      targets.each do |t|
        key = DoorLibrary.key(t[:spec])
        definition = built[key]
        if definition.nil? && t[:spec]['type'] == CompanyDoors::TYPE
          definition = built[key] = build_company_door(model, t[:spec], map, door_kept_code(targets, t[:spec]))
        elsif definition.nil?
          plan = (@door_plans || {}).fetch(key) { raise 'The bridge was reloaded meanwhile. Try again.' }
          definition = built[key] = build_door(model, t[:spec], plan, map, door_kept_code(targets, t[:spec]))
          code = definition.get_attribute(DOOR_DICT, 'door_code')
          notes.concat(plan['notes'].map { |n| "#{code}: #{n}" })
        end
        placements << put_door(model, t, definition, map, replaced)
      end
      drop_unused_doors(model, replaced)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      # A plan that cannot be drawn is asked for again next time.
      @door_plans = nil
      raise
    end
    @run_parts.record(own) unless own.empty?
    bare = targets.count { |t| t[:wall] && t[:spec]['at_floor'] == true && t[:seat] && t[:seat][:lift].zero? }
    notes << "#{bare} doors stand on the slab, no floor finish runs through them. If one is laid later, call place_doors again with their door_ids, as they become lower by its thickness." if bare.positive?
    done = { 'placements' => placements, 'types' => door_schedule(model, placements), 'notes' => notes,
      'tags_added' => model.layers.map(&:name) - layers_before,
      'note' => 'Each unit remembers its type and size. After an opening was moved or resized, or to change type, hinge or options, call place_doors again with door_ids.' }
    changes.empty? ? done : done.merge('walls_redrawn' => changes.map { |c| { 'wall_id' => c[:wall][:entity].persistent_id.to_s, 'openings' => WallOpenings.rows(c[:openings]) } })
  end

  def self.door_schedule(model, placements)
    codes = placements.map { |p| p['code'] }.uniq
    door_definitions(model).values.group_by { |d| d.get_attribute(DOOR_DICT, 'door_code') }.slice(*codes).map do |code, list|
      spec = door_record(list.first)['spec']
      { 'code' => code, 'type' => spec['type'], 'width_mm' => spec['width_mm'], 'height_mm' => spec['height_mm'],
        **spec.slice('arch_rise_mm', 'round'), **(spec['options'] || {}).slice('file'), 'count_in_model' => list.sum(&:count_used_instances) }
    end
  end

  # A unit that gets another type or size keeps its code in the schedule when every unit of that code
  # changes with it to the same new one. Read before anything is replaced in this call.
  def self.door_kept_code(targets, spec)
    wanted = DoorLibrary.code_key(spec)
    same = targets.select { |t| DoorLibrary.code_key(t[:spec]) == wanted }
    entities = same.filter_map { |t| t[:door] && t[:door][:entity] }
    same.filter_map { |t| t[:door] && t[:door][:record]['code'] }.uniq.find do |code|
      targets.none? { |t| t[:door] && t[:door][:record]['code'] == code && !same.include?(t) } && (@door_users[code] - entities).empty?
    end
  end

  def self.build_door(model, spec, plan, map, kept = nil)
    tag = DoorLibrary.unit_tag(plan['steps'])
    code = door_code(model, spec, tag, kept)
    open = spec['open_deg'].to_f.positive? ? " mở #{spec['open_deg'].round}°" : ''
    definition = model.definitions.add("#{code} #{plan['title']} #{DoorLibrary.size_text(spec)}#{open}")
    made = {}
    @unit_entities = definition.entities
    plan['steps'].each do |step|
      # The parts already lie inside the unit's own component.
      next if step['tool'] == 'group_entities' && step['id'].end_with?('_unit')

      args = DoorLibrary.localize(step['args'], map, plan['unit'], code).merge('model_token' => model_token(model), 'deadline' => Time.now.to_f + 600)
      sources = step['collect_created_ids_from']
      args['target_ids'] = sources.flat_map { |id| made.fetch(id) } if sources
      result = case step['tool']
               when 'create_extrusions' then create_extrusions(model, args)
               when 'create_mesh' then create_mesh(model, args)
               when 'follow_me' then follow_me(model, args)
               when 'group_entities' then group_entities(model, args)
               end
      made[step['id']] = result['group_id'] ? [result['group_id']] : result['created'].map { |c| c.is_a?(Hash) ? c['id'] : c }
    end
    remember_door(definition, spec, code, tag)
  ensure
    @unit_entities = nil
  end

  # The code in the schedule: the same as an equal unit, else the one it had, else the next free one.
  def self.door_code(model, spec, tag, kept)
    records = model.definitions.map { |d| door_record(d) }.compact
    twin = records.find { |r| DoorLibrary.code_key(r['spec']) == DoorLibrary.code_key(spec) }
    kept = nil unless kept && kept.start_with?(tag == 'A-WINDOW' ? 'W' : 'D')
    twin ? twin['code'] : kept || DoorLibrary.next_code(tag, records.map { |r| r['code'] })
  end

  def self.remember_door(definition, spec, code, tag)
    definition.set_attribute(DOOR_DICT, 'door_spec', JSON.generate(spec))
    definition.set_attribute(DOOR_DICT, 'door_code', code)
    definition.set_attribute(DOOR_DICT, 'door_tag', tag)
    definition
  end

  def self.put_door(model, target, definition, map, replaced)
    code = definition.get_attribute(DOOR_DICT, 'door_code')
    tag = definition.get_attribute(DOOR_DICT, 'door_tag') || 'A-DOOR'
    tag = map[tag] || tag
    door = target[:door]
    world = if target[:wall]
              at = DoorLibrary.place(target[:seat][:flat], target[:opening].merge(sill: target[:opening][:sill] + target[:seat][:lift]), target[:outward])
              door_transformation(at[:origin], at[:x_axis])
            else
              corner, x = door[:stand].values_at(:corner, :x_axis)
              # Turned round without a wall: about its own middle.
              wide, deep = target[:spec].values_at('width_mm', 'wall_mm')
              corner, x = [corner[0] + x[0] * wide - x[1] * deep, corner[1] + x[1] * wide + x[0] * deep, corner[2]], x.map(&:-@) if target[:round]
              door_transformation(corner, x)
            end
    world *= door_mirror(target[:spec]['width_mm']) if target[:mirror]
    if door
      entity = door[:entity]
      replaced << entity.definition unless entity.definition == definition
      entity.definition = definition
      entity.transformation = door[:parent_tr].inverse * world
      apply_tag(model, entity, tag)
    else
      entities, parent_tr = door_container(model, target[:wall], tag)
      entity = entities.add_instance(definition, parent_tr.inverse * world)
      apply_tag(model, entity, tag)
    end
    entity.name = code
    row = { 'id' => entity.persistent_id.to_s, 'code' => code, 'type' => target[:spec]['type'], 'replaced' => !door.nil? }
    row.merge!('wall_id' => target[:wall][:entity].persistent_id.to_s, 'opening_id' => target[:final_id] || target[:opening][:id]) if target[:wall]
    row
  end

  # A company file has no hinge side to choose: it is turned over about its own middle instead.
  def self.door_mirror(width)
    Geom::Transformation.axes(Geom::Point3d.new(width.mm, 0, 0), Geom::Vector3d.new(-1, 0, 0), Geom::Vector3d.new(0, 1, 0), Z_AXIS)
  end

  def self.door_transformation(origin, x_axis)
    x = Geom::Vector3d.new(x_axis[0], x_axis[1], 0)
    Geom::Transformation.axes(Geom::Point3d.new(*origin.map(&:mm)), x, Z_AXIS.cross(x), Z_AXIS)
  end

  # Next to the wall. When the walls stand in a group of their own (A-WALL), in a group beside it.
  def self.door_container(model, wall, tag)
    entity = wall[:entity]
    holder = entity.parent
    beside = holder.is_a?(Sketchup::ComponentDefinition) && holder.instances.first
    unless beside && (beside.name == entity.layer.name || (beside.layer && beside.name == beside.layer.name && beside.name !~ /\A(LVL-|m_)/) || beside.name =~ /\AA-WALL/i)
      return [entity.parent.entities, wall[:parent_tr]]
    end

    entities = beside.parent.entities
    outer = wall[:parent_tr] * beside.transformation.inverse
    group = entities.grep(Sketchup::Group).find { |g| g.name == tag }
    unless group
      group = entities.add_group
      group.name = tag
      group.layer = model.layers[tag] || model.layers.add(tag)
    end
    [group.definition.entities, outer * group.transformation]
  end

  # A type nobody uses any more should not stay behind in the file.
  def self.drop_unused_doors(model, definitions)
    return unless model.definitions.respond_to?(:remove)

    parts = lambda do |d|
      inner = d.entities.select { |e| e.respond_to?(:definition) }.map(&:definition).uniq
      [d] + inner.flat_map(&parts)
    end
    definitions.uniq.each do |d|
      next unless d.valid? && d.instances.empty?

      parts.call(d).uniq.each { |x| model.definitions.remove(x) if x.valid? && x.instances.empty? }
    end
  end
end
