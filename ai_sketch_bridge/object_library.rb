require 'json'
require 'digest'
require 'fileutils'

# Furniture, sanitary fixtures, plants and cars from a folder of .skp files the user has: finding them, measuring them once,
# and standing them against a wall of a house built with create_walls or the 2D plan. The files are only read; what was
# measured is kept on this computer. The planning part is plain Ruby: tests/test_object_library.rb.
module AISketchBridge
  module ObjectLibrary
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[KINDS SYMBOL SIDES MAX_FILES MAX_DEPTH MAX_BYTES MANY_FACES MAX_WALK SWING FRONT TOL HUNG].each { |c| remove_const(c) if const_defined?(c, false) }
    MAX_FILES = 3000
    MAX_DEPTH = 6
    MAX_BYTES = 20 * 1024 * 1024
    MANY_FACES = 30_000
    MAX_WALK = 200_000
    SWING = 800.0 # mm kept free before a door
    FRONT = 600.0 # mm a person needs before a piece
    TOL = 1.0
    HUNG = 2500.0 # mm; a body drawn higher than this above its origin is not meant to hang there
    # Tags of the lines a file brings along for the plan. They lie on the floor and would show in every perspective.
    SYMBOL = /2d|\bsign\b|_sign\b|symbol|ky.?hieu/i.freeze
    # Which way a side looks in plan, as an angle from +x.
    SIDES = { 'right' => 0, 'back' => 90, 'left' => 180, 'front' => 270 }.freeze
    # kind => [tag, words in file and folder names without accents]. The first that fits counts.
    KINDS = {
      'toilet' => ['I-SANITARY', /toilet|urinal|\bwc\b|bon cau|\bxi bet\b|closet/], 'basin' => ['I-SANITARY', /basin|lavabo|chau rua mat|washstand/],
      'shower' => ['I-SANITARY', /shower|voi sen|\bsen tam\b/], 'bath' => ['I-SANITARY', /\bbath|bon tam/],
      'wardrobe' => ['I-CABINET', /wardrobe|tu (quan )?ao/], 'bed' => ['I-FURNITURE', /\bbed\b|\bbeds\b|giuong/],
      'lamp' => ['I-LIGHTING', /lamp|\blights?\b|\bden\b|chandelier/],
      'sofa' => ['I-FURNITURE', /sofa|couch|\bset \d/], 'desk' => ['I-FURNITURE', /\bdesk|ban lam viec|office table/], 'dining' => ['I-FURNITURE', /dining|dinner|ban an\b|seat table/],
      'tv' => ['I-CABINET', /\btv\b|television|ke ti ?vi/], 'fridge' => ['I-APPLIANCE', /fridge|refrigerator|tu lanh/], 'machine' => ['I-APPLIANCE', /washing|water tank|bon ?nuoc|may giat|machine|heater|conditioner|\boven\b|\bhood\b|\bstove\b|\bcooker\b|\bbep tu\b/],
      'kitchen' => ['I-CABINET', /kitchen|tu bep|\bbep\b|\bsink\b/], 'cabinet' => ['I-CABINET', /cabinet|shelf|shelves|\btu\b|\bke\b|drawer/], 'altar' => ['I-FURNITURE', /altar|ban tho/],
      'chair' => ['I-FURNITURE', /chair|\bghe\b|stool|bench/], 'table' => ['I-FURNITURE', /table|\bban\b/],
      'motorbike' => ['I-DECOR', /motor|xe may|bike|scooter/], 'car' => ['I-DECOR', /\bcars?\b|o to\b|\bxe hoi\b/], 'plant' => ['I-DECOR', /plant|\btrees?\b|\bcay\b|flower|\bhoa\b/]
    }.freeze

    class << self
      attr_writer :home

      def home = @home || ROOT
      def store = File.join(home, 'objects.json')

      def kept
        data = CompanyDoors.read_json(store)
        data.is_a?(Hash) ? { 'objects' => {} }.merge(data) : { 'objects' => {} }
      end

      def folder = kept['folder']

      def folder=(path)
        full = path.to_s.strip.gsub(/\A["']+|["']+\z/, '').tr('\\', '/').sub(%r{(?<=[^/:])/+\z}, '')
        raise ArgumentError, "There is no folder #{full} on this computer." unless full.match?(%r{\A([a-z]:/|/)}i) && File.directory?(full)

        CompanyDoors.write_json(store, kept.merge('folder' => full))
      end

      def keep(rel, row)
        data = kept
        data['objects'][full(rel)] = row.merge('stamp' => stamp(rel))
        CompanyDoors.write_json(store, data)
      end

      # What was measured of a file, unless it changed since.
      def known(rel, data = kept)
        row = data['objects']["#{data['folder']}/#{rel}"]
        row if row && row['stamp'] == stamp(rel)
      end

      def stamp(rel) = File.stat(full(rel)).then { |s| "#{s.size}|#{s.mtime.to_i}" }

      # The full path of a file of the library; nothing outside of it.
      def full(rel)
        root = folder or raise 'No object library was chosen yet. Ask the user to choose the folder of their .skp furniture in SketchUp: Extensions > AI Sketch Bridge > Object Library...'
        ok = rel.is_a?(String) && rel =~ /\.skp\z/i && !rel.start_with?('/', '\\') && rel !~ /\A[a-z]:/i && !rel.split(%r{[/\\]}).include?('..')
        raise ArgumentError, 'file must be a .skp inside the object library, as find_objects gives it.' unless ok

        path = File.join(root, rel.tr('\\', '/'))
        raise ArgumentError, "There is no file #{rel} in the object library." unless File.file?(path)

        path
      end

      def files
        root = folder or full('x.skp')
        raise "The object library #{root} cannot be opened. Check the drive." unless File.directory?(root)

        found = []
        queue = [['', 0]]
        until queue.empty? || found.size >= MAX_FILES
          at, depth = queue.shift
          Dir.children(File.join(root, at), encoding: 'UTF-8').sort.each do |n|
            next if n.start_with?('.', '$', '~')

            rel = at.empty? ? n : "#{at}/#{n}"
            if File.directory?(File.join(root, rel)) then queue << [rel, depth + 1] if depth < MAX_DEPTH
            elsif n =~ /\.skp\z/i then found << rel
            end
          end
        end
        found.first(MAX_FILES)
      end

      # What a file is, by its own name first, then by its folders from the nearest up.
      def kind(rel)
        rel.sub(/\.skp\z/i, '').split('/').reverse_each do |part|
          text = CompanyDoors.plain(part)
          hit = KINDS.find { |_, (_, words)| text.match?(words) }
          return hit[0] if hit
        end
        nil
      end

      def words?(rel, text)
        asked = CompanyDoors.plain(text)
        # A word for a kind finds that kind, whatever language the files are named in; only the name of the file counts besides.
        named = KINDS.find { |_, (_, words)| asked.match?(words) }
        return true if named && kind(rel) == named[0]

        hay = CompanyDoors.plain(named ? File.basename(rel, '.*') : rel)
        asked.split.all? { |w| hay.include?(w) }
      end

      # Width, depth and height as somebody before the piece sees them. Without a known back: along x and y.
      def size(row)
        x, y, z = row['min'].zip(row['max']).map { |a, b| (b - a).round }
        %w[left right].include?(row['back']) ? [y, x, z] : [x, y, z]
      end

      # The side a piece turns to the wall. planes: { side => share of that side which is covered by flat faces, 0 to 1 }.
      # A file is often drawn with its origin in the middle of the back (in a corner it tells nothing); else the back is flatter than the front, while left
      # and right are alike. Nil when nothing tells.
      def back(low, high, planes)
        at = { 'left' => low[0], 'right' => high[0], 'front' => low[1], 'back' => high[1] }.select { |_, v| v.abs <= 5 }.keys
        if at.size == 1
          k = %w[left right].include?(at[0]) ? 1 : 0
          return at[0] if ((low[k] + high[k]) / 2.0).abs <= (high[k] - low[k]) * 0.1
        end

        pairs = [%w[left right], %w[front back]].map { |a, b| [(planes[a] - planes[b]).abs, planes[a] > planes[b] ? a : b] }.sort_by(&:first)
        pairs[1][1] if pairs[1][0] >= 0.15 && pairs[1][0] >= pairs[0][0] * 1.5
      end

      # How high the body of a file is drawn above its origin: a basin or a shower hangs there. What reaches below stands on its lowest point.
      def hung(row) = row['min'][2].between?(0, HUNG) ? row['min'][2] : 0

      # Where a piece goes. spec: { 'id', 'at_mm', 'back_to' or 'turn_deg', 'base_mm', 'gap_mm' }; row: what was measured.
      # solids as for FinishPlan; sheets: boxes of wall finishes; floors: boxes of floor finishes; level: of the storey.
      # Returns { turn:, move: [x, y, z], box:, notes: [] } in the mm of the plan.
      def place(spec, row, solids, sheets, floors, level)
        id = spec['id']
        at = spec['at_mm']
        raise ArgumentError, "#{id}: at_mm must be a point [x, y] in the room, in plan mm." unless at.is_a?(Array) && at.size == 2 && at.all? { |v| v.is_a?(Numeric) && v.finite? }

        side = spec['back_to']
        raise ArgumentError, "#{id}: give back_to (front, back, left or right: the wall it stands against) or turn_deg, not both." if side && spec['turn_deg']
        raise ArgumentError, "#{id}: back_to must be front, back, left or right." unless side.nil? || SIDES.key?(side)
        raise ArgumentError, "#{id}: which side of this file goes to the wall is not known. Look at its picture and give back: left (its -x side), right (+x), front (-y) or back (+y)." if side && !SIDES.key?(row['back'])

        turn = side ? (SIDES[side] - SIDES[row['back']]) % 360 : (spec['turn_deg'] || 0)
        raise ArgumentError, "#{id}: turn_deg must be 0, 90, 180 or 270." unless [0, 90, 180, 270].include?(turn)

        body = turned(row['min'], row['max'], turn)
        long = body[3] - body[0]
        deep = body[4] - body[1]
        z = floor_under(at, solids, floors, level) + hung(row) + (spec['base_mm'] || 0)
        spot = [at[0] - long / 2.0, at[1] - deep / 2.0]
        if side
          k = %w[left right].include?(side) ? 0 : 1
          ahead = %w[right back].include?(side)
          from, to = k.zero? ? [spot[1], spot[1] + deep] : [spot[0], spot[0] + long]
          wall = surface(solids.reject { |s| s[:type] == 'slab' }.map { |s| s[:box] } + sheets, at, k, ahead, [from, to], [z, z + body[5] - body[2]])
          raise ArgumentError, "#{id}: there is no wall #{side} of at_mm at this height." unless wall

          spot[k] = ahead ? wall - (k.zero? ? long : deep) - (spec['gap_mm'] || 0) : wall + (spec['gap_mm'] || 0)
        end
        box = [*spot, z, spot[0] + long, spot[1] + deep, z + body[5] - body[2]].map { |v| v.round(2) }
        { turn: turn, move: [box[0] - body[0], box[1] - body[1], box[2] - body[2]], box: box, notes: remarks(id, box, side, solids) }
      end

      def overlap?(a, b, by = TOL)
        (0..2).all? { |i| a[i] < b[i + 3] - by && b[i] < a[i + 3] - by }
      end

      private

      def turned(low, high, turn)
        c, s = { 0 => [1, 0], 90 => [0, 1], 180 => [-1, 0], 270 => [0, -1] }[turn]
        xs, ys = [low, high].product([low, high]).map { |a, b| [a[0] * c - b[1] * s, a[0] * s + b[1] * c] }.transpose
        [xs.min, ys.min, low[2], xs.max, ys.max, high[2]]
      end

      # The finish the piece stands on, else the slab, else the level of the storey.
      def floor_under(at, solids, floors, level)
        on = ->(b) { at[0].between?(b[0], b[3]) && at[1].between?(b[1], b[4]) && b[5].between?(level - 400, level + 300) }
        own = floors.select(&on).min_by { |b| (b[3] - b[0]) * (b[4] - b[1]) }
        return own[5] if own

        solids.select { |s| s[:type] == 'slab' }.map { |s| s[:box] }.select(&on).map { |b| b[5] }.max || level
      end

      # The first face met when going from at towards a side, on the width and height of the piece.
      def surface(boxes, at, k, ahead, along, height)
        o = 1 - k
        near = boxes.select { |b| b[o] < along[1] - TOL && b[o + 3] > along[0] + TOL && b[2] < height[1] - TOL && b[5] > height[0] + TOL }
        ahead ? near.map { |b| b[k] }.select { |v| v >= at[k] - TOL }.min : near.map { |b| b[k + 3] }.select { |v| v <= at[k] + TOL }.max
      end

      def remarks(id, box, side, solids)
        hit = solids.select { |s| overlap?(box, s[:box]) }.map { |s| s[:id] }
        raise ArgumentError, "#{id}: runs into #{hit.first(5).join(', ')}. Move at_mm or choose a smaller piece." if hit.any?

        notes = solids.select { |s| s[:type] == 'wall' }.flat_map do |w|
          k = w[:box][3] - w[:box][0] >= w[:box][4] - w[:box][1] ? 0 : 1
          w[:openings].filter_map do |from, to, sill, head|
            door = sill < 50
            room = w[:box].dup
            room[k], room[k + 3] = w[:box][k] + from, w[:box][k] + to
            room[1 - k] -= door ? SWING : 150
            room[4 - k] += door ? SWING : 150
            room[2], room[5] = w[:box][2] + sill, w[:box][2] + head
            "#{id}: stands #{door ? 'in the way of the door' : 'before the window'} in #{w[:id]}." if overlap?(box, room)
          end
        end
        if side
          k = %w[left right].include?(side) ? 0 : 1
          free = box.dup
          %w[right back].include?(side) ? (free[k], free[k + 3] = box[k] - FRONT, box[k]) : (free[k], free[k + 3] = box[k + 3], box[k + 3] + FRONT)
          notes << "#{id}: less than #{FRONT.round} mm free before it." if solids.any? { |s| s[:type] != 'slab' && overlap?(free, s[:box]) }
        end
        notes
      end
    end
  end

  # ---------------------------------------------------------------- in SketchUp
  # Every file names its tags its own way. In the copy inside the model the lines for the plan and the body they stand for
  # get these two, so that a flat plan shows the one and every other picture the other.
  def self.object_tags(model, scenes = nil)
    pair = %w[I-SYMBOL-2D I-BODY-3D].map { |n| model.layers[n] }
    return pair unless scenes && pair.all?

    scenes.each { |page| pair.zip(top_view?(page) ? [true, false] : [false, true]) { |l, on| page.set_visibility(l, on) } }
    pair
  end

  # A flat scene that looks straight down on a cut: a plan.
  def self.top_view?(page)
    camera = page.camera
    !camera.perspective? && camera.direction.parallel?(Z_AXIS) && camera.direction.z.negative? && !page.name.start_with?('MB mái')
  end

  def self.part_tags(model, definition)
    return if definition.get_attribute('AISketchBridge', 'object_tags')

    sign = ->(e) { e.layer.name.match?(ObjectLibrary::SYMBOL) }
    held = Hash.new { |h, d| h[d] = false; h[d] = d.entities.any? { |e| sign.(e) || (e.respond_to?(:definition) && h[e.definition]) } }
    return unless held[definition]

    symbol, body = %w[I-SYMBOL-2D I-BODY-3D].map { |n| model.layers[n] || model.layers.add(n) }
    seen = {}
    walk = lambda do |d|
      next if seen[d]

      seen[d] = true
      d.entities.to_a.each do |e|
        if sign.(e) then e.layer = symbol
        elsif e.respond_to?(:definition) && held[e.definition] then walk.(e.definition)
        elsif e.layer.visible? then e.layer = body
        end
      end
    end
    walk.(definition)
    definition.set_attribute('AISketchBridge', 'object_tags', true)
  end

  # Tags that came with the files and hold nothing: with an empty tag in the model SketchUp asks at the next save whether to purge what is not used.
  def self.drop_empty_tags(model, before)
    fresh = model.layers.to_a - before
    return if fresh.empty?

    held = {}
    model.entities.each { |e| held[e.layer] = true }
    model.definitions.each { |d| d.entities.each { |e| held[e.layer] = true } }
    fresh.each { |l| model.layers.remove(l) unless held[l] }
  end

  # Box, faces and back side of a loaded file, without the lines it brings for the plan.
  def self.object_row(definition)
    low = [Float::INFINITY] * 3
    high = [-Float::INFINITY] * 3
    flats = []
    count = 0
    symbol = false
    add = lambda do |p|
      [p.x, p.y, p.z].each_with_index { |v, i| v = v.to_mm; low[i] = v if v < low[i]; high[i] = v if v > high[i] }
    end
    walk = lambda do |entities, tr, depth|
      entities.each do |e|
        next if e.hidden?

        if e.layer.name.match?(ObjectLibrary::SYMBOL)
          symbol = true
        elsif !e.layer.visible?
          next
        elsif e.is_a?(Sketchup::Face)
          next if (count += 1) > ObjectLibrary::MAX_WALK

          points = e.outer_loop.vertices.map { |v| v.position.transform(tr) }
          points.each(&add)
          axis = [0, 1].find { |i| points.map { |p| p.to_a[i] }.minmax.then { |a, b| (b - a).to_mm < 1 } } or next
          ring = points.map { |p| [p.to_a[1 - axis].to_mm, p.z.to_mm] }
          flats << [axis, points[0].to_a[axis].to_mm, ring.each_index.sum { |i| ring[i - 1][0] * ring[i][1] - ring[i][0] * ring[i - 1][1] }.abs / 2]
        elsif e.is_a?(Sketchup::Edge)
          e.vertices.each { |v| add.(v.position.transform(tr)) } if e.faces.empty?
        elsif e.respond_to?(:definition) && depth < 12
          walk.(e.definition.entities, tr * e.transformation, depth + 1)
        end
      end
    end
    walk.(definition.entities, Geom::Transformation.new, 0)
    raise 'There is no solid shape in this file, only lines for a plan or nothing at all.' unless low[0].finite? && (0..2).all? { |i| high[i] - low[i] > 0.5 }

    planes = { 'left' => [0, low[0]], 'right' => [0, high[0]], 'front' => [1, low[1]], 'back' => [1, high[1]] }.to_h do |side, (axis, at)|
      whole = (high[1 - axis] - low[1 - axis]) * (high[2] - low[2])
      [side, [flats.select { |a, v, _| a == axis && (v - at).abs <= 15 }.sum { |_, _, area| area } / whole, 1.0].min]
    end
    { 'min' => low.map { |v| v.round(1) }, 'max' => high.map { |v| v.round(1) }, 'back' => ObjectLibrary.back(low, high, planes), 'faces' => count, 'symbol_2d' => symbol }.compact
  end

  # Loads a file, measures it and takes it out again.
  def self.measure_object(model, rel)
    path = ObjectLibrary.full(rel)
    raise ArgumentError, "#{rel} has #{File.size(path) / 1_048_576} MB: too heavy to put into a house, perhaps a whole drawing." if File.size(path) > ObjectLibrary::MAX_BYTES

    model.start_operation('Measure object', true)
    begin
      row = object_row(load_object(model, rel))
      # A chair turns its back to nobody's wall, and its shape does not tell which side that is.
      row.delete('back') if ObjectLibrary.kind(rel) == 'chair'
    ensure
      model.abort_operation
    end
    ObjectLibrary.keep(rel, row)
    row
  end

  def self.load_object(model, rel)
    path = ObjectLibrary.full(rel)
    found = Sketchup.version.to_i >= 21 ? model.definitions.load(path, allow_newer: true) : model.definitions.load(path)
    found || raise("SketchUp cannot read #{rel}.")
  rescue IOError, ArgumentError => e
    raise "SketchUp cannot read #{rel}: #{e.message}"
  end

  def self.object_picture(rel)
    path = ObjectLibrary.full(rel)
    out = File.join(ObjectLibrary.home, 'object_pictures', "#{Digest::SHA256.hexdigest("#{path}|#{ObjectLibrary.stamp(rel)}")[0, 32]}.png")
    return out if File.file?(out)

    FileUtils.mkdir_p(File.dirname(out))
    Sketchup.save_thumbnail(path, out) && File.file?(out) ? out : nil
  end

  def self.find_objects(model, request)
    kind = request['kind']
    raise ArgumentError, "kind must be one of #{ObjectLibrary::KINDS.keys.join(', ')}." unless kind.nil? || ObjectLibrary::KINDS.key?(kind)

    all = ObjectLibrary.files
    kinds = all.to_h { |rel| [rel, ObjectLibrary.kind(rel)] }
    wanted = request['files'] || all.select { |rel| (kind.nil? || kinds[rel] == kind) && (request['text'].nil? || ObjectLibrary.words?(rel, request['text'])) }
    raise ArgumentError, 'files takes up to 12 files, as given by this tool.' if request['files'] && !(wanted.is_a?(Array) && (1..12).cover?(wanted.size))

    limit = request['limit'] || 40
    stop = Time.now + 15
    problems = []
    data = ObjectLibrary.kept
    rows = wanted.first(limit).map do |rel|
      row = ObjectLibrary.known(rel, data)
      if row.nil? && request['files'] && Time.now < stop
        begin
          ensure_root_editing_context(model)
          row = measure_object(model, rel)
        rescue StandardError => e
          problems << "#{rel}: #{e.message}"
        end
      end
      { 'file' => rel, 'kind' => kinds[rel] || ObjectLibrary.kind(rel) }.merge(row ? object_facts(row) : {}).merge(request['files'] ? { 'picture' => object_picture(rel) } : {}).compact
    end
    { 'folder' => ObjectLibrary.folder, 'files_in_library' => all.size, 'kinds' => kinds.values.compact.tally, 'found' => wanted.size, 'objects' => rows, 'problems' => problems,
      'next_step' => 'Send the files that may fit as files to measure them and get a picture; look at the picture (crop_image reads it) and check the side that goes to the wall. Then place_objects.' }
  end

  def self.object_facts(row)
    w, d, h = ObjectLibrary.size(row)
    { 'width_mm' => w, 'depth_mm' => d, 'height_mm' => h, 'above_floor_mm' => ObjectLibrary.hung(row).round.then { |v| v if v.positive? }, 'back' => row['back'] || 'unknown', 'back_confirmed' => row['confirmed'] == true, 'faces' => row['faces'], 'symbol_2d' => row['symbol_2d'],
      'heavy' => row['faces'] > ObjectLibrary::MANY_FACES || nil }.compact
  end

  def self.place_objects(model, request)
    raise 'The active model changed. Call model_info again.' unless request['model_token'] == model_token(model)

    ensure_root_editing_context(model)
    list = request['objects']
    raise ArgumentError, 'Give 1 to 40 objects.' unless list.is_a?(Array) && (1..40).cover?(list.size) && list.all?(Hash)

    twice = list.map { |o| o['id'] }.tally.select { |_, n| n > 1 }.keys
    raise ArgumentError, "Every object needs an id of its own: #{twice.join(', ')}." if twice.any?

    house, rows = finish_house(model, request['house'])
    solids, floors, paths = finish_frame(model, rows)
    shift = rows.first['origin'] || [0, 0]
    boxes = lambda do |storey, kind|
      group = finish_group(model, paths[storey] + [kind])
      group ? group.definition.entities.select { |e| e.respond_to?(:definition) }.map { |e| plan_box(e, shift) } : []
    end
    held = Hash.new { |h, k| h[k] = boxes.(k, 'A-FINISH-FLOOR') }
    sheets = Hash.new { |h, k| h[k] = boxes.(k, 'A-FINISH-WALL') }
    others = Hash.new { |h, k| h[k] = %w[I-SANITARY I-FURNITURE I-CABINET I-APPLIANCE I-LIGHTING I-DECOR].flat_map { |t| boxes.(k, t) } }
    problems = []
    notes = []
    plan = list.filter_map do |o|
      id = validate_visible_name(o['id'], label: 'id')
      storey = o['storey'] || (floors.size == 1 ? floors.keys.first : nil)
      raise ArgumentError, "#{id}: storey must be one of #{floors.keys.join(', ')}." unless floors.key?(storey)

      row = ObjectLibrary.known(o['file']) || measure_object(model, o['file'])
      if o['back']
        raise ArgumentError, "#{id}: back must be left, right, front or back." unless ObjectLibrary::SIDES.key?(o['back'])

        row = row.merge('back' => o['back'], 'confirmed' => true)
      end
      tag = o['tag'] || ObjectLibrary::KINDS.dig(ObjectLibrary.kind(o['file']), 0) || 'I-FURNITURE'
      made = ObjectLibrary.place(o, row, solids, sheets[storey], held[storey], floors[storey])
      notes.concat(made[:notes])
      notes << "#{id}: #{row['faces']} faces, heavy for a house." if row['faces'] > ObjectLibrary::MANY_FACES
      notes << "#{id}: the side at the wall was guessed. Check it in a picture; if it is wrong, delete it and place it again with back." if o['back_to'] && !row['confirmed']
      near = others[storey].any? { |b| ObjectLibrary.overlap?(made[:box], b) }
      notes << "#{id}: overlaps another object." if near
      others[storey] << made[:box]
      made.merge(id: id, file: o['file'], row: row, storey: storey, path: validate_parent_path(nil, paths[storey] + [tag]), tag: validate_visible_name(tag, label: 'tag'), told: !o['back'].nil?)
    rescue ArgumentError, RuntimeError => e
      problems << (e.message.start_with?(o['id'].to_s) ? e.message : "#{o['id']}: #{e.message}")
      nil
    end
    raise ArgumentError, "Nothing was placed. Correct these first: #{problems.first(20).join(' ')}" if problems.any?

    raise 'User declined in SketchUp.' unless confirm_edit("Place #{plan.size} objects in #{house || 'this model'}?\n\n#{plan.first(30).map { |p| "#{p[:id]}: #{p[:file]}" }.join("\n")}")

    check_deadline(request)
    raise 'The editing context changed.' unless Sketchup.active_model == model && model.active_path.nil?

    made = []
    tags = model.layers.to_a
    model.start_operation('Place Objects', true)
    begin
      loaded = Hash.new { |h, k| h[k] = load_object(model, k) }
      plan.each { |p| part_tags(model, loaded[p[:file]]) }
      plan.each do |p|
        model.layers[p[:tag]] || model.layers.add(p[:tag])
        target = resolve_parent_path_entities(model, p[:path])
        move = [p[:move][0] + shift[0], p[:move][1] + shift[1], p[:move][2]].map(&:mm)
        item = target.add_instance(loaded[p[:file]], Geom::Transformation.translation(move) * Geom::Transformation.rotation(ORIGIN, Z_AXIS, p[:turn].degrees))
        item.name = p[:id]
        item.layer = model.layers[p[:tag]]
        item.set_attribute('AISketchBridge', 'object_file', p[:file])
        made << item
      end
      drop_empty_tags(model, tags)
      object_tags(model, model.pages.to_a)
      model.commit_operation
    rescue StandardError
      model.abort_operation
      raise
    end
    plan.each { |p| ObjectLibrary.keep(p[:file], p[:row]) if p[:told] }
    symbol, = object_tags(model)
    { 'created' => made.map { |e| e.persistent_id.to_s }, 'objects' => plan.map { |p| { 'id' => p[:id], 'storey' => p[:storey], 'box_mm' => p[:box], 'turn_deg' => p[:turn], 'tag' => p[:tag] } }, 'to_look_at' => notes,
      'plan_symbols' => symbol ? 'Tag I-SYMBOL-2D holds the lines for the plan, I-BODY-3D the bodies they stand for. Plans show the first, all other scenes the second.' : nil,
      'next_step' => 'Show the user a picture of each room, then run check_clashes. If there are scenes, call create_scene_set again to draw their cuts again.' }.compact
  end

  # The box of a part inside a storey, in the mm of the plan.
  def self.plan_box(entity, shift)
    b = entity.bounds
    low, high = [b.min, b.max].map { |p| [p.x, p.y, p.z].map(&:to_mm) }
    [low[0] - shift[0], low[1] - shift[1], low[2], high[0] - shift[0], high[1] - shift[1], high[2]]
  end

  def self.choose_object_library
    now = ObjectLibrary.folder
    path = UI.select_directory(title: 'Chọn thư mục đồ nội thất, thiết bị (.skp). File trong đó chỉ được đọc.', directory: now && File.directory?(now) ? now : '')
    return unless path.is_a?(String) && !path.empty?

    ObjectLibrary.folder = path
    UI.messagebox("Thư viện đồ: #{ObjectLibrary.folder}\n#{ObjectLibrary.files.size} file .skp.")
  rescue StandardError => e
    UI.messagebox(e.message)
  end
end
