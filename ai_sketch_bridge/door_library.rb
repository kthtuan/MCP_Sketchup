require 'json'
require 'digest'

# Doors and windows from the type library: what one is made of (its spec), what to ask the planning
# server for, and where it stands in a wall. Sizes in mm. Plain Ruby, no SketchUp calls:
# tests/test_door_library.rb runs without SketchUp.
module AISketchBridge
  module DoorLibrary
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TAG_HINTS SETTINGS OPENING_KEYS STEP_TOOLS REFUSALS SCREEN_REFUSALS SCREEN_GROUPS WALL_REFUSALS NOTES TYPE_RE MAX_TARGETS MAX_SPECS NEAR UNHINGED].each { |c| remove_const(c) if const_defined?(c, false) }
    SETTINGS = %w[hinge swing open_deg options].freeze
    # What changes the opening in the wall before the unit is built for it.
    OPENING_KEYS = %w[width_mm height_mm sill_mm opening_shape].freeze
    REFUSALS = {
      /\Ais limited to ([\d.]+) mm in width/ => 'chỉ rộng tối đa %s mm',
      /\Ais limited to ([\d.]+) mm in height/ => 'chỉ cao tối đa %s mm',
      /\Aneeds a height of at least ([\d.]+) mm/ => 'cần ô cao ít nhất %s mm',
      /\Aneeds leaves of ([\d.]+) to ([\d.]+) mm/ => 'cần mỗi cánh rộng %s–%s mm',
      /\Ahas no room for side glass/ => 'không đủ chỗ cho vách kính bên cạnh',
      /\Ais too low under this arch/ => 'không đủ cao dưới vòm này',
      /\Aneeds a round opening/ => 'cần ô tròn',
      /\Aneeds an arched opening/ => 'cần ô vòm',
      /\Ahas no form for a round opening/ => 'không dùng được cho ô tròn',
      /\Ahas no form for an arched opening/ => 'không dùng được cho ô vòm'
    }.freeze
    # Glass blocks, ventilation blocks, fins: they have no leaves, so their refusals name other settings.
    SCREEN_GROUPS = %w[block screen].freeze
    SCREEN_REFUSALS = {
      /takes too many parts for one screen: use larger blocks/ => 'Ô này cần quá nhiều viên. Nhập Cỡ viên gạch lớn hơn, hoặc chia thành nhiều ô.',
      /takes too many parts for one screen|Too many fins/ => 'Ô này cần quá nhiều thanh. Nhập Khoảng cách lớn hơn, hoặc chia thành nhiều ô.',
      /smaller than one block/ => 'Ô nhỏ hơn một viên gạch. Nhập Cỡ viên gạch nhỏ hơn.',
      /must sit inside the wall thickness/ => 'Chiều sâu lớn hơn bề dày tường. Nhập Chiều sâu nhỏ hơn.',
      /fins touch each other|cells of the lattice are too small/ => 'Các thanh sát vào nhau. Nhập Khoảng cách lớn hơn hoặc thanh mỏng hơn.',
      /fins are too thick for this depth|blades do not fit between/ => 'Thanh không vừa chiều sâu này. Nhập thanh mỏng hơn hoặc góc xoay nhỏ hơn.'
    }.freeze
    # What the wall refuses.
    WALL_REFUSALS = {
      /\AThese openings do not fit: .*The wall is (\d+) mm long and (\d+) mm high/m =>
        'Ô cửa vượt ra ngoài tường hoặc chồng lên ô khác; tường này dài %s, cao %s mm. Bấm vào chỗ trống rộng hơn, chọn cỡ nhỏ hơn, hoặc nhập Cao bậu thấp hơn.',
      /must leave at least 1 mm of wall at both ends/ => 'Ô cửa vượt quá đầu tường. Bấm xa đầu tường hơn hoặc chọn cỡ nhỏ hơn.',
      /\A.* and .* overlap\.\z/ => 'Ô cửa chồng lên ô bên cạnh. Bấm vào chỗ trống rộng hơn hoặc chọn cỡ nhỏ hơn.'
    }.freeze
    NOTES = {
      /Whole blocks leave an edge of (\d+) mm at the sides and (\d+) mm above and below\. An opening of (\d+) x (\d+) mm fits without\./ =>
        'gạch nguyên viên còn viền trát %s mm hai bên, %s mm trên dưới; ô %s x %s thì vừa khít.',
      /Fins longer than (\d+) mm: check the span or add a support behind them\./ => 'lam dài hơn %s mm, nên kiểm độ võng hoặc thêm thanh đỡ phía sau.',
      /The box needs ([\d.]+) mm above the opening and into the room: check the ceiling, beams and side walls there\./ => 'hộp cuốn cần %s mm phía trên ô và vào trong phòng, nên kiểm trần, dầm và tường hai bên.',
      /Wider than (\d+) mm: check the span with the shutter maker\./ => 'rộng hơn %s mm, nên hỏi nhà sản xuất cửa cuốn về khẩu độ.',
      /(\d+) doors stand on the slab, no floor finish runs through them\..*/m => '%s cửa đang đứng trên sàn thô; lát sàn sau thì chọn cửa rồi bấm Áp lại để cửa đứng trên lớp lát.',
      /(\d+) leaves, one would be wider than (\d+) mm/ => 'chia %s cánh, vì một cánh sẽ rộng hơn %s mm.',
      /leaves of about (\d+) mm, usual for this type is (\d+) to (\d+) mm/ => 'mỗi cánh khoảng %s mm, loại này thường từ %s đến %s mm.',
      /fixed glass of ([\d.]+) mm above the leaves, the opening is higher than (\d+) mm/ => 'thêm ô kính cố định cao %s mm trên cánh, vì ô cao hơn %s mm.'
    }.freeze
    # The only commands a door plan may run.
    STEP_TOOLS = %w[create_extrusions create_mesh follow_me group_entities].freeze
    TYPE_RE = /\A[a-z][a-z0-9_]{1,40}\z/.freeze
    MAX_TARGETS = 200
    MAX_SPECS = 60
    NEAR = 60.0
    # Types without a hinge side: they slide, roll, stand still, or hang from the top.
    UNHINGED = /sliding|roller|fixed|awning|\A(lift_door|alu_louvre|glass_block|vent_|fins_|lattice|round_|company_file)/.freeze
    # Names an office may use for the tags of a unit.
    TAG_HINTS = {
      'A-DOOR' => /\A(?!.*(window|cửa sổ|cua so)).*(\bdoors?\b|cửa đi|cua di|cửa|\bcua\b)/i,
      'A-WINDOW' => /\bwindows?\b|cửa sổ|cua so/i,
      'A-FINISH-WALL' => /casing|nẹp|\bnep\b|architrave/i
    }.freeze

    class << self
      # What decides the shape of a unit. Two openings with the same spec share one component.
      # at_floor: the opening goes down to the floor, where a window type gets no sill to trip over.
      # head: { 'arch_rise_mm' => } or { 'round' => true } for an opening that is not a rectangle.
      def spec(type, width, height, wall, settings = {}, at_floor = false, head = {})
        raise ArgumentError, "Unknown door type: #{type.inspect}" unless type.is_a?(String) && TYPE_RE.match?(type)

        check_settings(settings)
        out = { 'type' => type, 'width_mm' => tidy(width), 'height_mm' => tidy(height), 'wall_mm' => tidy(wall) }
        SETTINGS.each { |k| out[k] = settings[k] unless settings[k].nil? || settings[k] == {} }
        out['at_floor'] = true if at_floor
        # A half round is exactly half the width, however the wall was measured.
        rise = head['arch_rise_mm']
        out['arch_rise_mm'] = (rise - out['width_mm'] / 2.0).abs <= 0.5 ? tidy(out['width_mm'] / 2.0, 2) : tidy(rise) if rise
        out.merge!('round' => true, 'height_mm' => out['width_mm']) if head['round']
        out
      end

      # The unit as an opening of its own, for one that stands without a wall: its size after it was
      # scaled by hand, its head scaled along. A half round stays half round, a circle a circle.
      def as_opening(spec, width, height)
        rise = spec['arch_rise_mm']
        rise &&= (rise - spec['width_mm'] / 2.0).abs <= 0.5 ? width / 2.0 : [rise * height / spec['height_mm'], width / 2.0].min
        high = spec['round'] ? width : height
        { kind: spec['at_floor'] ? 'door' : 'window', from: 0.0, to: width.to_f, sill: 1000.0, head: 1000.0 + high,
          shape: spec['round'] ? 'round' : rise ? 'arch' : 'rect', rise: rise }
      end

      def check_settings(settings)
        raise ArgumentError, 'Door settings must be an object.' unless settings.is_a?(Hash)
        raise ArgumentError, 'hinge must be left, right or both.' unless [nil, 'left', 'right', 'both'].include?(settings['hinge'])
        raise ArgumentError, 'swing must be in or out.' unless [nil, 'in', 'out'].include?(settings['swing'])

        deg = settings['open_deg']
        raise ArgumentError, 'open_deg must be 0 to 90.' unless deg.nil? || (deg.is_a?(Numeric) && deg.finite? && deg.between?(0, 90))
        raise ArgumentError, 'options must be an object.' unless settings['options'].nil? || settings['options'].is_a?(Hash)
      end

      def key(spec)
        Digest::SHA256.hexdigest(JSON.generate(sorted(spec)))
      end

      # The code of a unit in the door schedule stays the same however far its leaves are drawn open.
      def code_key(spec)
        key(spec.reject { |k, _| k == 'open_deg' })
      end

      # A new unit starts from what stood there: the same type keeps its settings unless they are
      # given again; another type starts from its own defaults and keeps only the hinge side.
      def settings_for(type, given, old_spec)
        given = given.select { |k, v| SETTINGS.include?(k) && !v.nil? }
        # An awning window can only open outwards, whatever was said for the doors of the same call.
        given = given.merge('swing' => 'out') if type.to_s.include?('awning') && given['swing'] == 'in'
        return given unless old_spec

        kept = old_spec['type'] == type ? old_spec.select { |k, _| SETTINGS.include?(k) } : old_spec.select { |k, _| k == 'hinge' }
        merged = kept.merge(given)
        merged['options'] = deep_merge(kept['options'], given['options']) if kept['options'] && given['options']
        merged
      end

      # Arguments of plan_doors: every unit at the origin, to be moved into its opening afterwards.
      def plan_arguments(specs_by_name)
        { 'project' => 'Library', 'level' => 'Unit',
          'openings' => specs_by_name.map do |name, s|
            q = { 'name' => name, 'origin_mm' => [0, 0, 0] }.merge(s)
            q['options'] = { 'sill' => false }.merge(q['options'] || {}) if q.delete('at_floor')
            q
          end }
      end

      # The tag of the unit itself: a glazed wall is a window also where it stands on the floor.
      def unit_tag(steps)
        unit = steps.find { |s| s['id'].to_s.end_with?('_unit') }
        (unit && unit['args']['tag']) || 'A-DOOR'
      end

      # The answer of plan_doors by unit name: the steps to run, the title and the notes of each.
      # Units the server left for a next call are missing here.
      def units(plan, names)
        raise 'The planning server sent no door plan.' unless plan.is_a?(Hash) && plan['kind'] == 'doors' && plan['steps'].is_a?(Array)

        metrics = plan['metrics'] || {}
        warnings = Array(metrics['warnings'])
        listed = Array(metrics['units']).each_with_object({}) { |u, h| h[u['name']] = u }
        names.each_with_object({}) do |name, out|
          next unless listed[name]

          steps = plan['steps'].select { |s| s['id'].to_s.start_with?("#{name}_") }
          raise "The plan of #{name} is empty." if steps.empty?

          steps.each { |s| raise "A door plan may not run #{s['tool']}." unless STEP_TOOLS.include?(s['tool']) && s['args'].is_a?(Hash) }
          out[name] = { 'unit' => name, 'steps' => steps, 'title' => listed[name]['vi'] || listed[name]['type'], 'leaves' => listed[name]['leaves'],
                        'notes' => warnings.select { |w| w.to_s.start_with?("#{name}:") }.map { |w| w.to_s.sub("#{name}:", '').strip } }
        end
      end

      # The server knows the units as U1, U2...; the reader knows them by type and size.
      def explain(message, specs_by_name)
        message.to_s.gsub(/\bU\d+(?=:)/) { |name| specs_by_name[name] ? "#{specs_by_name[name]['type']} #{size_text(specs_by_name[name])}" : name }
      end

      # A size the server refused, in the words of the window: what the type can do, what the opening
      # measures and a few types that fit, those of the same material first. Other messages stay as they are.
      def refusal_in_vietnamese(message, types)
        return 'Có thông số ngoài giới hạn. Xem lại các số đã nhập trong phần Thông số.' if message.to_s.include?('"code": "too_')

        SCREEN_REFUSALS.each { |pattern, text| return text if message.to_s.match?(pattern) }
        found = message.to_s.match(/\A.*?: (\w+) (.+?)\. Types that fit ([\d.]+) x ([\d.]+): (.*)\z/m)
        return message unless found

        id, why, width, height, fitting = found.captures
        reason = REFUSALS.filter_map { |pattern, text| (m = why.match(pattern)) && format(text, *m.captures) }.first
        return message unless reason

        names = types.to_h { |t| [t['id'], t] }
        fits = fitting.scan(/(\w+) \(([^)]*)\)/)
        near, far = fits.partition { |other, _| names[other] && names[id] && names[other]['group'] == names[id]['group'] }
        advice = if fits.empty? then 'Không loại nào vừa ô này: chia thành nhiều ô nhỏ hơn.'
                 else "Đổi kích thước ô, hoặc chọn loại vừa ô này: #{(near + far).first(4).map(&:last).join('; ')}#{" và #{fits.size - 4} loại khác" if fits.size > 4}."
                 end
        advice += ' Muốn giữ loại này thì nhập Số cánh.' if why.match?(/in width|needs leaves/) && !SCREEN_GROUPS.include?(names.dig(id, 'group'))
        "#{names.dig(id, 'vi') || id} #{reason}; ô đang là #{width} x #{height}. #{advice}"
      end

      # What the wall refused, in the words of the window. Other messages stay as they are.
      def wall_refusal_in_vietnamese(message)
        WALL_REFUSALS.each { |pattern, text| (m = message.to_s.match(pattern)) && (return format(text, *m.captures)) }
        message
      end

      # What the server remarks, in the words of the window. A note it does not know stays as it is.
      def note_in_vietnamese(note)
        NOTES.reduce(note.to_s) { |text, (pattern, said)| text.sub(pattern) { format(said, *Regexp.last_match.captures) } }
      end

      # The arguments of a step for this file: every tag by the name used here, and the parts named
      # after the code of the unit instead of its name in the plan.
      def localize(value, map, unit, code)
        case value
        when Hash
          value.each_with_object({}) do |(k, v), h|
            h[k] = if k == 'tag' && v.is_a?(String) then map[v] || v
                   elsif %w[name group_name].include?(k) && v.is_a?(String) then v.sub(/\A#{Regexp.escape(unit)}_/, "#{code}_")
                   else localize(v, map, unit, code)
                   end
          end
        when Array then value.map { |v| localize(v, map, unit, code) }
        else value
        end
      end

      def tags(steps)
        found = []
        walk = lambda do |v|
          if v.is_a?(Hash)
            v.each { |k, x| k == 'tag' && x.is_a?(String) ? found << x : walk.call(x) }
          elsif v.is_a?(Array)
            v.each(&walk)
          end
        end
        walk.call(steps)
        found.uniq
      end

      def check_tag_map(map)
        ok = map.is_a?(Hash) && map.size <= 40 && map.all? { |k, v| [k, v].all? { |s| s.is_a?(String) && !s.strip.empty? && s.size <= 128 } }
        raise ArgumentError, 'tag_map must be an object of tag names, such as {"A-DOOR": "Cửa đi"}.' unless ok

        map
      end

      # Tags of this file that look like the ones a unit needs, for the user or the AI to confirm.
      # A tag that is there by its own name, or mapped already, needs no suggestion.
      def suggest_tags(names, map = {})
        TAG_HINTS.each_with_object({}) do |(tag, hint), out|
          next if map.key?(tag) || names.include?(tag)

          found = names.find { |n| n =~ hint }
          out[tag] = found if found
        end
      end

      # What a ray (eye and direction in world mm) meets first: an opening or solid wall. Returns
      # [wall index, opening] for an opening, else nil. walls: { flat:, openings: }.
      def hit(walls, eye, dir)
        found = wall_hit(walls, eye, dir)
        found && found[1] ? found[0, 2] : nil
      end

      # The same with the place on the wall: [wall index, opening or nil, along, up].
      def wall_hit(walls, eye, dir)
        best = nil
        walls.each_with_index do |w, i|
          ax, ay = w[:flat][:along]
          ox, oy, oz = w[:flat][:origin]
          # Middle plane of the wall: its front normal is (ay, -ax).
          mx = ox - ay * w[:flat][:thickness] / 2.0
          my = oy + ax * w[:flat][:thickness] / 2.0
          slope = dir[0] * ay - dir[1] * ax
          next if slope.abs < 1e-9

          t = ((mx - eye[0]) * ay - (my - eye[1]) * ax) / slope
          next if t <= 0 || (best && best[0] <= t)

          u = (eye[0] + dir[0] * t - mx) * ax + (eye[1] + dir[1] * t - my) * ay
          v = eye[2] + dir[2] * t - oz
          next unless u.between?(0, w[:flat][:length]) && v.between?(0, w[:flat][:height])

          best = [t, i, w[:openings].find { |o| u.between?(o[:from], o[:to]) && v.between?(o[:sill], o[:head]) }, u, v]
        end
        best && best[1..]
      end

      # wall: origin [x, y, z], along [x, y] (unit), thickness, all in world mm; the opening in wall
      # coordinates. outward 1: outside is the front of the wall (to the right of along); -1: its back.
      # Returns the corner a unit is placed at and its x axis: left jamb, seen from outside.
      def place(wall, opening, outward)
        ox, oy, oz = wall[:origin]
        ax, ay = wall[:along]
        front = outward.positive?
        u = front ? opening[:from] : opening[:to]
        back = front ? 0.0 : wall[:thickness]
        # The front faces (ay, -ax), so going in to the back is the other way.
        { origin: [ox + ax * u - ay * back, oy + ay * u + ax * back, oz + opening[:sill]], x_axis: front ? [ax, ay] : [-ax, -ay] }
      end

      # Where a unit stands in a wall that is finished already: on the floor that runs through its opening, and as deep as
      # the wall with its tiles. finishes: [{ kind: 'floor' or 'wall', corners: [[x, y, z], ...] }] in world mm.
      # Returns { flat: the wall with its finish, lift: mm the floor lies above the sill }.
      def seat(wall, opening, finishes)
        ox, oy, oz = wall[:origin]
        ax, ay = wall[:along]
        lift = front = back = 0.0
        finishes.each do |f|
          u, d, z = f[:corners].map { |x, y, h| [(x - ox) * ax + (y - oy) * ay, (y - oy) * ax - (x - ox) * ay, h - oz] }.transpose.map(&:minmax)
          if f[:kind] == 'floor'
            next unless opening[:kind] == 'door' && opening[:shape] != 'round' && u[0] < opening[:to] - 20 && u[1] > opening[:from] + 20 && d[0] < wall[:thickness] - 1 && d[1] > 1

            up = z[1] - opening[:sill]
            lift = [lift, up].max if up.between?(0.5, 150) && z[0] <= opening[:sill] + 1
          elsif u[0] < opening[:to] + 30 && u[1] > opening[:from] - 30 && z[0] < opening[:head] - 100 && z[1] > opening[:sill] + 100
            front = [front, -d[0]].max if d[1].abs <= 1 && d[0] > -100
            back = [back, d[1] - wall[:thickness]].max if (d[0] - wall[:thickness]).abs <= 1 && d[1] < wall[:thickness] + 100
          end
        end
        { flat: wall.merge(origin: [ox + ay * front, oy - ax * front, oz], thickness: wall[:thickness] + front + back), lift: lift }
      end

      # Left jamb of a new opening with its middle near u: on whole centimetres from the start of the
      # wall, and clear of both ends. Nil when the wall is too short.
      def jamb_near(wall, u, width, margin = 50)
        last = wall[:length] - width - margin
        last < margin ? nil : (((u - width / 2.0) / 10).round * 10.0).clamp(margin.to_f, last)
      end

      # How far an opening is from what comes next on either side of it, the end of the wall or another opening:
      # { from: [mm, :wall or :opening], to: ... }, from being the side where the wall starts.
      def gaps(wall, openings, opening)
        others = openings.reject { |o| o.equal?(opening) || (opening[:id] && o[:id] == opening[:id]) }
        before = others.map { |o| o[:to] }.select { |u| u <= opening[:from] + 1 }.max
        after = others.map { |o| o[:from] }.select { |u| u >= opening[:to] - 1 }.min
        { from: before ? [opening[:from] - before, :opening] : [opening[:from], :wall], to: after ? [after - opening[:to], :opening] : [wall[:length] - opening[:to], :wall] }
      end

      def hinged?(type) = !type.nil? && !UNHINGED.match?(type)

      # How many leaves a unit gets: as asked, else as the server divides the width. info: its row in the catalogue.
      def leaves(type, info, width, asked = nil)
        return asked if asked
        return 1 unless info && info['leaves'] && info['width_mm']
        return width >= 3000 ? 2 : 1 if type.end_with?('_side')

        widest = info['width_mm'][1].to_f / info['leaves'].last
        info['leaves'].find { |n| width / n <= widest } || info['leaves'].last
      end

      # The leaves of a hinged unit as they open, seen from above, in world mm at the sill:
      # [{ hinge: [x, y, z], closed: the other end of the leaf, arc: [points from closed to open] }]
      # hinge is left or right seen from outside; a pair opens from both jambs.
      def swings(wall, opening, outward, hinge, swing, count)
        ox, oy, oz = wall[:origin]
        ax, ay = wall[:along]
        front = outward.positive?
        # The leaf stands in the face of the wall it opens to.
        to_front = front == (swing == 'out')
        depth, away = to_front ? [0.0, -1] : [wall[:thickness], 1]
        at = ->(u, d) { [ox + ax * u - ay * d, oy + ay * u + ax * d, oz + opening[:sill]] }
        wide = (opening[:to] - opening[:from]) / (count > 1 ? 2.0 : 1)
        ends = count > 1 ? %i[from to] : [(hinge == 'right') == front ? :to : :from]
        ends.map do |jamb|
          dir = jamb == :from ? 1 : -1
          arc = (0..12).map { |i| a = Math::PI / 2 * i / 12; at.call(opening[jamb] + dir * wide * Math.cos(a), depth + away * wide * Math.sin(a)) }
          { hinge: at.call(opening[jamb], depth), closed: arc.first, arc: arc }
        end
      end

      # Which side of a wall is outside: the one that looks away from the middle of its storey.
      def outward(wall, centre)
        ax, ay = wall[:along]
        mx = wall[:origin][0] + ax * wall[:length] / 2.0 - centre[0]
        my = wall[:origin][1] + ay * wall[:length] / 2.0 - centre[1]
        mx * ay - my * ax >= -1.0 ? 1 : -1
      end

      # True when a unit (corner, x axis and width in world mm) stands in this opening.
      def in_opening?(wall, opening, corner, x_axis, width)
        cx = corner[0] + x_axis[0] * width / 2.0 - wall[:origin][0]
        cy = corner[1] + x_axis[1] * width / 2.0 - wall[:origin][1]
        ax, ay = wall[:along]
        u = cx * ax + cy * ay
        depth = -(cx * ay - cy * ax)
        u.between?(opening[:from], opening[:to]) && depth.between?(-NEAR, wall[:thickness] + NEAR) &&
          (corner[2] - wall[:origin][2]).between?(opening[:sill] - NEAR, opening[:head] - NEAR)
      end

      # D1, D2... for doors and W1, W2... for windows; the next number that is free.
      def next_code(tag, taken)
        prefix = tag == 'A-WINDOW' ? 'W' : 'D'
        n = 1
        n += 1 while taken.include?("#{prefix}#{n}")
        "#{prefix}#{n}"
      end

      def size_text(spec)
        return "Ø#{spec['width_mm'].round}" if spec['round']

        "#{spec['width_mm'].round} x #{spec['height_mm'].round}#{" vòm #{spec['arch_rise_mm'].round}" if spec['arch_rise_mm']}"
      end

      private

      def tidy(value, digits = 1)
        raise ArgumentError, 'Door sizes must be numbers in mm.' unless value.is_a?(Numeric) && value.finite? && value.positive?

        r = value.round(digits)
        r == r.to_i ? r.to_i : r
      end

      def sorted(value)
        case value
        when Hash then value.map { |k, v| [k.to_s, sorted(v)] }.sort_by(&:first)
        when Array then value.map { |v| sorted(v) }
        when Float then value == value.to_i ? value.to_i : value
        else value
        end
      end

      def deep_merge(old, new)
        old.merge(new) { |_, a, b| a.is_a?(Hash) && b.is_a?(Hash) ? deep_merge(a, b) : b }
      end
    end
  end
end
