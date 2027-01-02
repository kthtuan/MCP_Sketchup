module AISketchBridge
  # A storey of the model as a plan section shows it, for the sheet of the 2D panel: what the cut goes through, and under
  # it every face that looks up with its edges, the lowest first, so that drawing them in this order hides what lies below.
  # Plain Ruby, no SketchUp calls, mm: tests/test_plan_lines.rb. plan_look.rb reads the model for it.
  module PlanLines
    %i[CUT MAX_FACES MAX_IN_ONE DEEP JOIN].each { |c| remove_const(c) if const_defined?(c, false) }
    CUT = 1200.0        # over the floor, when the file has no section plane there
    MAX_FACES = 60_000
    MAX_IN_ONE = 4_000  # a tree or a tap with more faces is shown by its outline box
    DEEP = 600.0        # what lies further under the floor belongs to another drawing
    JOIN = 1.0

    class << self
      # A polygon [[x, y, z, edge is shown]] without what lies over the cut. nil when nothing is left.
      def below(ring, cut)
        return ring if ring.all? { |p| p[2] <= cut + 0.01 }

        out = []
        ring.each_with_index do |a, i|
          b = ring[(i + 1) % ring.size]
          inside = a[2] <= cut
          out << a if inside
          next if inside == (b[2] <= cut)

          t = (cut - a[2]) / (b[2] - a[2])
          # From the cut on the edge runs along the cut line, which is drawn by itself.
          out << [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, cut, inside ? false : a[3]]
        end
        out.size > 2 ? out : nil
      end

      # Where the plane goes through a flat face: [[x1, y1, x2, y2], ...]. rings: its outline and its holes.
      def through(rings, cut)
        hits = rings.flat_map do |ring|
          ring.each_with_index.filter_map do |a, i|
            b = ring[(i + 1) % ring.size]
            next if (a[2] > cut) == (b[2] > cut)

            t = (cut - a[2]) / (b[2] - a[2])
            [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
          end
        end
        return [] if hits.size < 2

        k = (0..1).max_by { |i| hits.map { |p| p[i] }.minmax.then { |a, b| b - a } }
        hits.sort_by { |p| p[k] }.each_slice(2).filter_map { |a, b| [*a, *b] if b && Math.hypot(b[0] - a[0], b[1] - a[1]) > 0.5 }
      end

      # Closed outlines from the pieces of a cut, and the pieces that do not close.
      def rings(segs)
        key = ->(x, y) { [(x / JOIN).round, (y / JOIN).round] }
        near = Hash.new { |h, k| h[k] = [] }
        segs.each_with_index { |s, i| [[s[0], s[1]], [s[2], s[3]]].each { |p| near[key.call(*p)] << i } }
        free = Array.new(segs.size, true)
        beside = lambda do |p|
          x, y = key.call(*p)
          [0, -1, 1].product([0, -1, 1]).each do |dx, dy|
            i = near.fetch([x + dx, y + dy], []).find { |j| free[j] }
            return i if i
          end
          nil
        end
        closed = []
        open = []
        segs.each_index do |i|
          next unless free[i]

          free[i] = false
          used = [i]
          line = [segs[i][0, 2], segs[i][2, 2]]
          while (j = beside.call(line.last))
            free[j] = false
            used << j
            s = segs[j]
            line << (Math.hypot(s[0] - line.last[0], s[1] - line.last[1]) <= Math.hypot(s[2] - line.last[0], s[3] - line.last[1]) ? s[2, 2] : s[0, 2])
            break if Math.hypot(line.last[0] - line[0][0], line.last[1] - line[0][1]) <= JOIN * 2
          end
          if line.size > 3 && Math.hypot(line.last[0] - line[0][0], line.last[1] - line[0][1]) <= JOIN * 2
            closed << line[0..-2].flatten.map(&:round)
          else
            open.concat(used.map { |j| segs[j].map(&:round) })
          end
        end
        [closed, open]
      end

      # What a cut part is made of, for its hatch: concrete, brick or something else. names: its tags, the nearest first.
      def matter(names)
        names.each do |n|
          text = PlanSync.bare(n)
          return 'c' if text.match?(/concrete|be tong|btct|\bbt\b/)
          return 'b' if text.match?(/brick|\bgach\b|block/)
          # Linings have m_ tags of their own.
          return 'o' if text.start_with?('m ') || PlanSync.never?(n) || PlanSync.door?(n)

          sort = PlanSync.named(n)
          return 'o' if sort == false
          return sort == 'wall' ? 'b' : 'c' if sort
        end
        'o'
      end

      # The height to cut at: that of a level section plane of the file in this storey, or the usual one.
      def height(base, top, planes, above = nil)
        found = planes.select { |z| z.between?(base + 600, [top, base + 2200].min) }.min_by { |z| (z - base - CUT).abs } || base + CUT
        # A low storey, such as the foundations, is cut under the slab above it.
        return found unless above && above > base && found >= above

        room = [top, above].min - base
        base + [room - 50, room / 2.0].max
      end
    end
  end
end
