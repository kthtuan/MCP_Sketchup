# Reads what stands in a door file: how many doors, and for each its size, leaves, glass and colour,
# and from that the type of the library that comes closest. It proposes, the user decides. Plain
# Ruby on a list of faces, so nothing leaves the computer: tests/test_door_reader.rb.
#
# A face: { loops: [[[x, y, z], ...], ...] (mm, the outline first, then its holes), glass: true/false,
#           look: name of its material or nil, rgb: [r, g, b] or nil }
module AISketchBridge
  module DoorReader
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[GAP TOUCH LEAF BAR TIER MAX_PIECES MAX_LOOK SCANS WORDS].each { |c| remove_const(c) if const_defined?(c, false) }
    # Doors of one file stand at least this far apart.
    GAP = 40.0
    # Parts of one door that are groups of their own lie closer than this.
    TOUCH = 15.0
    # A bar between two panes; anything wider is the stile of a leaf or a rail.
    BAR = 60.0
    # Rows of doors one above the other are each at least this high; anything lower belongs to the door below.
    TIER = 1200.0
    MAX_PIECES = 40
    # The narrowest leaf of a door.
    LEAF = 330.0
    # How many faces of a door are looked at, the largest ones. The picture shows them all.
    MAX_LOOK = 15_000
    SCANS = 24
    # What names say, of files and of materials; without accents and in lower case.
    WORDS = {
      wood: /\bgo\b|wood|oak|walnut|veneer|\bpine\b|teak|soi\b|xoan|oc cho/,
      alu: /nhom|\balu|xingfa|nhua|pvc|\binox|\bmetal/,
      steel: /\bfire\b|chong chay|pccc|\bthep\b|\bsteel\b/,
      roller: /cuon\b|roller|roll up|garage/,
      sliding: /\blua\b|truot|slid/,
      folding: /\bxep\b|\bgap\b|fold/,
      awning: /\bhat\b|awning/,
      hinged: /\bmo\b|swing|casement|hinged/,
      gate: /\bgates?\b|\A\s*cong\b|vrata|hang rao|fence/,
      fixed: /\bvach\b|\bfix(ed)?\b|\bchet\b|co dinh|partition/
    }.freeze

    class << self
      # The doors of a file, from left to right. rel: its name, a hint. types: the catalogue, or [].
      # run: the file was drawn along a path. What is long in it is a row of any length, which gives the
      # look of a door and not its size; single doors in it keep theirs. The block gets every row with
      # its faces as seen from the front, for a picture. single: these faces are known to be one door.
      def read(faces, rel, types = [], run = false, single: false)
        found = (single ? [standing(faces)] : split(faces)).filter_map { |part| describe(part, rel, types, run) }
        # Signs and labels next to the doors.
        high = found.map { |d| d['height_mm'] }.max
        found = found.reject { |d| d['height_mm'] < high * 0.5 || d['depth_mm'] < 8 }.then { |rest| rest.empty? ? found : rest }
        found = found.first(MAX_PIECES)
        found.each do |d|
          front = d.delete('front')
          yield(d, *front) if block_given?
        end
      end

      # A door as seen from the front: [width, height, rows of RGB values], the nearest face on top. What
      # lies further back or leans is darker, so panels and mouldings show in one colour as well.
      def picture(faces, width, height, tall = 320)
        scale = [tall / height, tall * 2 / width].min
        w, h = [width, height].map { |v| [(v * scale).round, 1].max }
        rows = Array.new(h) { Array.new(w, 0xffffff) }
        list = faces.filter_map do |f|
          lean = slope(f[:loops][0])
          [f[:loops][0].sum { |p| p[2] } / f[:loops][0].size, lean, f] if lean > 0.02
        end
        near, far = list.map(&:first).minmax
        list.sort_by { |d, _, _| -d }.each do |depth, lean, f|
          light = (0.55 + 0.45 * lean) * (1 - 0.35 * (depth - near) / [far - near, 1].max)
          color = shade(f[:glass] ? [176, 208, 220] : f[:rgb] || [226, 222, 212], light)
          edge = shade(f[:glass] ? [176, 208, 220] : f[:rgb] || [226, 222, 212], light * 0.7)
          low, high = f[:loops][0].map { |p| p[1] }.minmax
          left, right = f[:loops][0].map { |p| p[0] }.minmax
          # Finely modelled carving: a dot is all there is to see of such a face.
          if (high - low) * scale < 1.5 && (right - left) * scale < 1.5
            x, y = ((left + right) / 2 * scale).floor, ((height - (low + high) / 2) * scale).floor
            rows[y][x] = color if x.between?(0, w - 1) && y.between?(0, h - 1)
            next
          end
          from = ((height - high) * scale - 0.5).ceil.clamp(0, h)
          to = ((height - low) * scale - 0.5).floor.clamp(-1, h - 1)
          (from..to).each do |y|
            crossings(f[:loops], 1, height - (y + 0.5) / scale).sort.each_slice(2) do |a, b|
              next unless b

              a = (a * scale).round.clamp(0, w)
              b = (b * scale).round.clamp(0, w)
              next if b <= a

              ends = y == from || y == to
              rows[y].fill(ends && to - from > 2 ? edge : color, a, b - a)
              rows[y][a] = rows[y][b - 1] = edge if b - a > 3
            end
          end
        end
        [w, h, rows.map { |r| r.flat_map { |c| [c >> 16, c >> 8 & 255, c & 255] } }]
      end

      # Faces that belong together: cut wherever an empty strip goes through all of them. Lines and
      # shadows on the floor may lie under several doors, so they decide nothing.
      def split(faces)
        standing, lying = faces.partition { |f| spread(f, 2) >= 1 }
        found = cut(standing)
        found.each do |part|
          box = box_of(part)
          part.concat(lying.select { |f| within?(box_of([f]), box) })
        end
      end

      # The groups of a file when each of them is a door of its own, however close they stand: the nodes of
      # every door, what belongs to none, and the lumps that lie over several. nodes: { loops: [[low, high]],
      # node:, face: true for a single face }. The block opens a node, or gives the same one back. Nil when the groups do not tell the doors.
      def stands(nodes)
        along = (0..1).max_by { |i| nodes.flat_map { |n| n[:loops][0].map { |p| p[i] } }.minmax.then { |a, b| b - a } }
        sized = nil
        6.times do
          sized, rest = nodes.partition { |n| door_size?(n, along) }
          # A group over several doors holds something of each.
          over = nodes.select { |n| sized.count { |d| !d.equal?(n) && over?(n, d) && spread(n, along) > spread(d, along) * 1.8 } > 1 }
          break if over.empty?

          opened = over.flat_map { |n| yield(n) }
          break if opened.zip(over).all? { |a, b| a.equal?(b) }

          nodes = nodes.reject { |n| over.any? { |o| o.equal?(n) } } + opened
        end
        sized, rest = nodes.partition { |n| door_size?(n, along) }
        doors = join(sized) { |a, b| over?(a, b) }
        return if doors.size < 3

        # A group over several doors that cannot be opened any further is none itself, and tells nothing.
        lumps, rest = rest.partition { |n| !n[:face] && doors.count { |d| one_box(d).then { |box| over?(n, box) && shared(n, box, 2) > spread(box, 2) * 0.5 } } > 1 }
        # A head or a sill that goes on over the next one: these are the leaves of one door.
        rest.select { |n| spread(n, 2) >= 10 }.each do |n|
          held = doors.select { |d| d.any? { |k| shared(n, k, along) > spread(k, along) * 0.5 && reach(n, k, 2) <= GAP } }
          next if held.size < 2

          # What lies between two rows belongs to one of them.
          held = held.group_by { |d| (d.map { |k| k[:loops][0][0][2] }.min / 300).round }.values.max_by(&:size)
          doors = (doors - held) << held.flatten(1) if held.size > 1
        end
        return if doors.size < 3

        close = doors.select { |d| doors.any? { |o| !o.equal?(d) && beside(d, o, along)&.<=(GAP) } }
        return if close.size * 2 > doors.size

        # Two alike with a joint between them are the leaves of one door.
        doors = join(doors) { |a, b| beside(a, b, along)&.<=(TOUCH) && alike?(a, b, along) }.map { |list| list.flatten(1) }
        left = rest.reject do |n|
          near = doors.min_by { |d| away(n, d) }
          away(n, near) <= TOUCH && spread(n, along) - shared(n, one_box(near), along) <= 200 && near << n
        end
        [doors, left, lumps]
      end

      # The faces of one door, without what reaches past it on the floor.
      def standing(faces)
        upright, lying = faces.partition { |f| spread(f, 2) >= 1 }
        return [] if upright.empty?

        box = box_of(upright)
        upright + lying.select { |f| within?(box_of([f]), box) }
      end

      # The box of one door in the file and what was read from it. Nil for what cannot be a door.
      def describe(part, rel, types = [], run = false)
        return if part.empty?

        outlines = part.map { |f| f[:loops][0] }
        box = CompanyDoors.frame(outlines) || box_of(part).merge(whole: true)
        face = CompanyDoors.facing(box)
        width, height = face[:width], face[:height]
        return unless width.between?(300, 12_000) && height.between?(300, 6000) && face[:depth] <= [width, 1500].max

        flat = turned(part, box, face[:turned])
        all = flat
        flat = flat.max_by(MAX_LOOK) { |f| spread(f, 0) + spread(f, 1) } if flat.size > MAX_LOOK
        kind = CompanyDoors.guess_kind(rel, height)
        seen = look(flat, width, height)
        # No leaf of a door is this narrow: what was counted are bars.
        seen[:leaves] = 1 if kind == 'door' && width / seen[:leaves] < LEAF
        ornate = seen[:tiny] > 400 && seen[:strewn] > 0.15 || seen[:marks] > [5 * seen[:leaves], 8].max
        # In a lattice every bar looks like a joint and the joint like a bar: the width tells more.
        seen[:leaves] = ornate_leaves(width, seen[:leaves]) if ornate
        name = CompanyDoors.plain(rel)
        row = { 'front' => [all, width, height], 'width_mm' => width.round, 'height_mm' => height.round, 'depth_mm' => face[:depth].round, 'kind' => kind, 'leaves' => seen[:leaves], 'glass' => seen[:glass].round(2),
                'opening_shape' => seen[:shape], 'measured' => box[:whole] ? 'whole' : 'frame', 'odd' => CompanyDoors.odd(box),
                'piece_mm' => box_of(part).then { |b| [*b[:min].first(2), *b[:max].first(2), b[:min][2], b[:max][2]].map { |v| v.round(1) } } }.compact
        # As long as this it is a row of doors, not one.
        run = width > 3000 if run
        run ||= width > 4000 && row['leaves'] > 3 && !name.match?(WORDS[:sliding]) && !name.match?(WORDS[:folding])
        row['ornate'] = true if ornate
        row = row.merge('style_only' => true, 'leaves' => [row['leaves'], 2].min) if run
        row.merge(suggest(seen, name, row, types))
      end

      private

      def spread(face, axis) = face[:loops][0].map { |p| p[axis] }.minmax.then { |a, b| b - a }

      def box_of(faces)
        points = faces.flat_map { |f| f[:loops][0] }
        low, high = (0..2).map { |i| points.map { |p| p[i] }.minmax }.transpose
        { min: low, max: high }
      end

      def within?(box, other) = (0..2).all? { |i| box[:min][i] >= other[:min][i] - 1 && box[:max][i] <= other[:max][i] + 1 }

      def door_size?(node, along) = spread(node, along).between?(300, 4000) && spread(node, 2).between?(TIER, 4500) && spread(node, 1 - along) <= 1500

      # How far one is from the other along an axis; below 0 they overlap.
      def reach(a, b, axis)
        (al, ah), (bl, bh) = [a, b].map { |n| n[:loops][0].map { |p| p[axis] }.minmax }
        [bl - ah, al - bh].max
      end

      def over?(a, b) = (0..2).all? { |i| reach(a, b, i) < -1 }
      def shared(a, b, axis) = [-reach(a, b, axis), 0].max

      # The gap between two doors of the same row. Nil when they are not next to each other.
      def beside(a, b, along)
        a, b = [a, b].map { |d| one_box(d) }
        reach(a, b, along) if shared(a, b, 2) > [spread(a, 2), spread(b, 2)].min * 0.5 && reach(a, b, 1 - along) < GAP
      end

      def alike?(a, b, along)
        a, b = [a, b].map { |d| one_box(d) }
        (spread(a, along) - spread(b, along)).abs <= spread(a, along) * 0.03 && (0..1).all? { |i| (a[:loops][0][i][2] - b[:loops][0][i][2]).abs <= 5 }
      end

      def away(node, door) = one_box(door).then { |box| (0..2).map { |i| reach(node, box, i) }.max }
      def one_box(nodes) = { loops: [box_of(nodes).values_at(:min, :max)] }

      # Puts together what belongs together, two by two.
      def join(list)
        list.each_with_object([]) do |n, out|
          same, other = out.partition { |g| g.any? { |k| yield(k, n) } }
          out.replace(other << [*same.flatten(1), n])
        end
      end

      # Cuts along x, y and up, until nothing comes apart any more.
      def cut(faces, tried = 0, axis = 0)
        return [faces].reject(&:empty?) if tried == 3

        groups = []
        reach = nil
        faces.map { |f| [f[:loops][0].map { |p| p[axis] }.minmax, f] }.sort_by { |(a, _), _| a }.each do |(a, b), f|
          groups << [] if reach.nil? || a > reach + GAP
          groups.last << f
          reach = [reach || b, b].max
        end
        # The jambs of a frame without a head are not doors of their own.
        groups = [faces] if groups.none? { |g| (0..1).map { |i| extent(g, i) }.max >= 300 }
        # One above the other: only whole doors, a light over a door stays with it.
        groups = [faces] if axis == 2 && groups.size > 1 && groups.any? { |g| extent(g, 2) < TIER }
        onward = (axis + 1) % 3
        groups.size == 1 ? cut(faces, tried + 1, onward) : groups.flat_map { |g| cut(g, 1, onward) }
      end

      def extent(faces, axis) = faces.flat_map { |f| f[:loops][0].map { |p| p[axis] } }.minmax.then { |a, b| b - a }

      # The faces seen from the front: [along the wall, height, depth] from the lower left corner.
      def turned(part, box, along_y)
        part.map do |f|
          loops = f[:loops].map do |loop|
            loop.map { |x, y, z| along_y ? [y - box[:min][1], z - box[:min][2], x] : [x - box[:min][0], z - box[:min][2], y] }
          end
          f.merge(loops: loops)
        end
      end

      def look(faces, width, height)
        front = faces.select { |f| spread(f, 2) < 3 && spread(f, 0) > 3 && spread(f, 1) > 3 }
        rows = (0...SCANS).map { |i| scan(front, 1, height * (i + 0.5) / SCANS, width) }
        glass = rows.sum { |r| total(r[:glass]) } / (SCANS * width)
        solid = rows.sum { |r| total(r[:solid]) } / (SCANS * width)
        # The line most others look like: a handle in front of the glass is met by a few only.
        cuts = rows.map { |r| r[:glass].select { |a, b| b - a > 40 } }
        usual = cuts.map(&:size).reject(&:zero?).tally.max_by { |size, count| [count, size] }&.first
        line = cuts.each_index.select { |i| cuts[i].size == usual }.max_by { |i| total(cuts[i]) } || 0
        panes = cuts[line]
        shifted = shifted?(front, panes, height * (line + 0.5) / SCANS)
        # Leaves that stand open show their glass from the side.
        aslant = faces.select { |f| f[:glass] && spread(f, 1) > 200 && spread(f, 2) >= 3 && Math.hypot(spread(f, 0), spread(f, 2)) * spread(f, 1) > width * height * 0.05 }.size
        aslant = glass < 0.05 ? (aslant / 2.0).ceil : 0
        glass = 0.5 if aslant.positive?
        meet = meetings(faces, width, height)
        between = panes.each_cons(2).map { |a, b| b[0] - a[1] }
        stiles = between.count { |gap| gap > BAR }
        # Every leaf has as many panes as the next: else some of these are wide bars, and leaves meet at the widest.
        stiles = between.count { |gap| gap > between.max * 0.8 } if stiles.positive? && panes.size % (stiles + 1) != 0
        pane = panes.max_by { |a, b| b - a }
        column = pane ? scan(front, 0, (pane[0] + pane[1]) / 2, height)[:glass].select { |a, b| b - a > 40 } : []
        fields = front.reject { |f| f[:glass] || spread(f, 0) < 120 || spread(f, 1) < 120 || spread(f, 1) > height * 0.8 }
        painted = front.select { |f| !f[:glass] && f[:rgb] }.group_by { |f| [f[:look], f[:rgb]] }.max_by { |_, list| list.sum { |f| spread(f, 0) * spread(f, 1) } }
        # Lattices and carvings: no type of the library has them, so the drawing is worth keeping.
        marks = rows.sum { |r| r[:solid].size } / SCANS.to_f
        tiny = front.select { |f| spread(f, 0) < 60 && spread(f, 1) < 60 }
        # A finely modelled handle has as many small faces, all in one place, and a rounded frame has them
        # around the leaves: only those over the middle of the door count.
        strewn = tiny.map { |f| [f[:loops][0][0][0] * 10 / width, f[:loops][0][0][1] * 20 / height].map(&:floor) }.uniq.count { |x, y| x.between?(1, 8) && y.between?(1, 18) } / 144.0
        { marks: marks, tiny: tiny.size, strewn: strewn, glass: glass, solid: solid, leaves: shifted ? panes.size : [meet + 1, stiles + 1, aslant].max, even: panes.map { |a, b| b - a }.then { |w| w.empty? || w.min > w.max * 0.8 }, shifted: shifted, edge: panes[0] && panes[0][0],
          panes: panes.size, pane: pane && pane[1] - pane[0],
          bars: panes.each_cons(2).any? { |a, b| b[0] - a[1] <= BAR } || column.each_cons(2).any? { |a, b| b[0] - a[1] <= BAR },
          rail: column.each_cons(2).any? { |a, b| b[0] - a[1] > BAR }, foot: column.empty? ? 0 : column[0][0], fields: fields.map { |f| spread(f, 0) },
          slats: slats(faces, height), color: painted && painted[0][1], look: painted && painted[0][0].to_s }.merge(head(rows, width, height))
      end

      def ornate_leaves(width, read)
        most = [(width / 450).floor, 1].max
        read == 1 && width.between?(1200, 2400) ? 2 : read.clamp(1, most)
      end

      # What a straight line across the front meets: axis 1 at a height, axis 0 at a place along the wall.
      def scan(front, axis, at, size)
        found = { glass: [], solid: [] }
        front.each do |f|
          crossings(f[:loops], axis, at).sort.each_slice(2) { |a, b| found[f[:glass] ? :glass : :solid] << [a.clamp(0, size), b.clamp(0, size)] if b }
        end
        solid = union(found[:solid])
        { solid: solid, glass: without(union(found[:glass]), solid) }
      end

      # Where the outlines of a face cross a line.
      def crossings(loops, axis, at)
        loops.flat_map do |loop|
          loop.each_with_index.filter_map do |a, i|
            b = loop[i - 1]
            a[1 - axis] + (at - a[axis]) * (b[1 - axis] - a[1 - axis]) / (b[axis] - a[axis]) if (a[axis] < at) != (b[axis] < at)
          end
        end
      end

      # How much a face looks to the front: 1 flat on, 0 from the side.
      def slope(loop)
        n = [0.0, 0.0, 0.0]
        loop.each_with_index do |(ax, ay, az), i|
          bx, by, bz = loop[i - 1]
          n[0] += (by - ay) * (az + bz)
          n[1] += (bz - az) * (ax + bx)
          n[2] += (bx - ax) * (ay + by)
        end
        size = Math.sqrt(n.sum { |v| v * v })
        size.zero? ? 0 : (n[2] / size).abs
      end

      def shade(rgb, light) = rgb.map { |c| (c * light).round.clamp(0, 255) }.then { |r, g, b| r << 16 | g << 8 | b }

      def union(list)
        list.reject { |a, b| b - a < 1 }.sort.each_with_object([]) { |(a, b), out| out.any? && a <= out.last[1] + 1 ? out.last[1] = [out.last[1], b].max : out << [a, b] }
      end

      # What is left of some stretches once others lie over them.
      def without(list, over)
        over.reduce(list) { |rest, (c, d)| rest.flat_map { |a, b| d <= a || c >= b ? [[a, b]] : [[a, c], [d, b]].select { |x, y| y - x > 1 } } }
      end

      def total(list) = list.sum { |a, b| b - a }

      # Where two leaves meet, two high edges stand close together, away from the frame.
      def meetings(faces, width, height)
        edges = faces.select { |f| spread(f, 0) < 3 && spread(f, 1) >= height * 0.55 }.map { |f| f[:loops][0][0][0] }.select { |u| u.between?(200, width - 200) }.sort
        # Grooves lie side by side in numbers, leaves meet once.
        edges = edges.slice_when { |a, b| b - a > 40 }.reject { |g| g.size > 6 }.flatten
        pairs = edges.each_cons(2).select { |a, b| (b - a).between?(0.5, 15) }.map(&:first)
        pairs.each_with_object([]) { |u, out| out << u if out.empty? || u - out.last > 300 }.size
      end

      # Panes that lie one behind the other belong to sliding leaves.
      def shifted?(front, panes, at)
        depths = panes.map do |a, b|
          middle = (a + b) / 2
          front.select { |f| f[:glass] && f[:loops][0].map { |p| p[0] }.minmax.then { |u, v| u < middle && v > middle } && f[:loops][0].map { |p| p[1] }.minmax.then { |u, v| u < at && v > at } }.map { |f| f[:loops][0][0][2] }.min
        end
        depths.size > 1 && depths.each_cons(2).any? { |a, b| a && b && (a - b).abs > 15 }
      end

      # Slats of a louvre: many low faces of the same kind, one above the other, that lean.
      def slats(faces, height)
        leaning = faces.select { |f| spread(f, 1).between?(3, 120) && spread(f, 2).between?(3, 120) && spread(f, 0) > 150 }
        at = leaning.map { |f| (f[:loops][0].map { |p| p[1] }.minmax.sum / 20).round * 10 }.uniq.sort
        run = at.slice_when { |a, b| b - a > 130 }.max_by(&:size).to_a
        return unless run.size >= 10

        # A roller curtain goes from guide to guide, the slats of a louvre from stile to stile.
        wide = leaning.map { |f| spread(f, 0) }.sort
        { share: (run.last - run.first) / height, wide: wide[wide.size / 2], rows: run.size }
      end

      # The head of the opening: an arch gets narrower towards the top, a circle also towards the foot.
      def head(rows, width, height)
        wide = rows.map { |r| (r[:glass] + r[:solid]).flatten.minmax.then { |a, b| a ? b - a : 0 } }
        return { shape: 'rectangular' } if wide[-1] > width * 0.85 || wide[SCANS / 2] < width * 0.9
        return { shape: 'round' } if wide[0] < width * 0.85 && (width - height).abs < width * 0.05

        rise = wide.reverse.take_while { |w| w < width * 0.985 }.size * height / SCANS
        { shape: rise > width * 0.35 ? 'half_round' : 'low_arch' }
      end

      def suggest(seen, name, row, types)
        said = ->(word) { name.match?(WORDS[word]) }
        of = CompanyDoors.plain(seen[:look].to_s)
        wood = if said.(:wood) then true
               elsif said.(:alu) then false
               elsif of.match?(WORDS[:wood]) then true
               elsif of.match?(WORDS[:alu]) then false
               else brown?(seen[:color]) || seen[:glass] < 0.3
               end
        row['leaves'] = seen[:panes] if said.(:sliding) && seen[:panes] > 1 && !row['style_only']
        id = said.(:gate) ? nil : row['kind'] == 'window' ? window_type(seen, said, wood, row) : door_type(seen, said, wood, row)
        type = types.find { |t| t['id'] == id }
        id = nil if types.any? && !type
        row['leaves'] = leaves_for(type, row, seen) if type && !row['style_only']
        options = {}
        options['leaves'] = row['leaves'].clamp(1, 8) if !row['style_only'] && (type.nil? || type['leaves'].to_a.size > 1)
        if (c = seen[:color]) && id != 'steel_fire' && !(seen[:solid] < 0.03)
          paint = { 'name' => format('Mau_%02X%02X%02X', *c), 'rgb' => c }
          options['materials'] = { 'frame' => paint, 'leaf' => paint }
          options['materials']['casing'] = paint if wood
        end
        { 'type' => id, 'type_name' => type && type['vi'], 'options' => options }.compact
      end

      # Leaves that stand open, or have no joint to be seen, are counted by what the type can be.
      def leaves_for(type, row, seen)
        few, most = type['leaf_mm']
        return seen[:panes].clamp(1, 6) if type['id'] == 'alu_fixed' && seen[:pane].to_f >= 300
        return row['leaves'] unless few && type['leaves'].to_a.any?

        # One leaf with its frame and trims is wider than the leaf itself.
        return 1 if row['leaves'] == 1 && row['width_mm'] <= most + 220 && type['leaves'].include?(1)

        fits = type['leaves'].select { |n| (row['width_mm'] / n).between?(few, most) }
        fits.empty? || fits.include?(row['leaves']) ? row['leaves'] : fits.min_by { |n| (n - row['leaves']).abs }
      end

      def brown?(rgb)
        return false unless rgb

        r, g, b = rgb
        r > g && g >= b && r - b > 25
      end

      # Slats as wide as the opening, without room for the stiles of a leaf. When the curtain is drawn as
      # a plain sheet they show only where it is rolled up; the mouldings of a door have fewer rows.
      def curtain?(seen, width)
        share, wide, rows = seen[:slats].values_at(:share, :wide, :rows)
        return wide > width * (width > 1100 ? 0.75 : 0.88) || width > 2200 if share > 0.6

        rows >= 15 && wide > width * 0.85 && seen[:glass] < 0.05
      end

      def door_type(seen, said, wood, row)
        arched = %w[half_round low_arch].include?(row['opening_shape'])
        leaf = row['width_mm'] / [row['leaves'], (row['width_mm'] / 1200.0).ceil].max
        return 'roller' if said.(:roller) || (seen[:slats] && curtain?(seen, row['width_mm']))
        return (if !wood then 'alu_arch' elsif seen[:glass] > 0.15 then 'wood_arch_glass' else 'wood_arch' end) if arched
        return wood ? 'wood_folding' : 'alu_folding' if said.(:folding) || (row['leaves'] > 2 && seen[:even] && !said.(:sliding) && !said.(:hinged) && !seen[:shifted] && leaf < 900)
        return 'alu_sliding' if said.(:sliding) || seen[:shifted] || (row['leaves'] > 2 && seen[:even] && !wood && !said.(:hinged))

        if seen[:glass] < 0.05
          return 'steel_fire' if said.(:steel)
          return 'wood_louvre' if seen[:slats]

          # A panel leaves room for the stiles; strips between grooves go from edge to edge.
          return seen[:fields].count { |w| w < leaf * 0.8 } >= 2 ? 'wood_panel' : 'wood_flat'
        end
        return 'glass_door' if !wood && seen[:edge] && (seen[:solid] < 0.06 || seen[:edge] < 40)

        # Glass right behind a frame, without a leaf around it.
        return 'alu_fixed' if !wood && seen[:edge] && seen[:edge] < 65 && !said.(:hinged)

        foot = seen[:foot] > 350
        if wood
          return 'wood_glazed' if seen[:foot] > row['height_mm'] * 0.4

          seen[:bars] ? (foot ? 'wood_glass_kick' : 'wood_glass_bars') : 'wood_glass'
        elsif foot then 'alu_door_kick'
        elsif seen[:bars] then 'alu_door_bars'
        else seen[:rail] ? 'alu_door_mid' : 'alu_door'
        end
      end

      def window_type(seen, said, wood, row)
        return wood ? 'round_cross' : 'round_fixed' if row['opening_shape'] == 'round'
        return wood ? 'wood_window_arch' : 'alu_window_arch' if row['opening_shape'] != 'rectangular'
        return brown?(seen[:color]) || said.(:wood) ? 'wood_window_louvre' : 'alu_louvre' if seen[:slats]
        return 'alu_fixed' if said.(:fixed)
        return 'alu_window_sliding' if said.(:sliding) || seen[:shifted]
        # Glass that starts right behind the frame has no leaf around it.
        return 'alu_fixed' if !wood && seen[:edge] && seen[:edge] < 65
        return 'alu_window_awning' if said.(:awning) || (!wood && row['width_mm'] / row['leaves'] >= row['height_mm'])

        "#{wood ? 'wood' : 'alu'}_window#{'_bars' if seen[:bars]}"
      end
    end
  end
end
