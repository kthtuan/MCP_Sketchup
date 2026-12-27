module AISketchBridge
  # Columns, beams, slabs and walls of one list made to meet without overlapping, before anything is drawn:
  # a column runs up to the slab, a beam stops at the faces of columns and of deeper beams, a slab lies on
  # the beams, a wall is cut at columns and ends under the beam or slab above it.
  # Works on the parts WallPlan.read has checked. Plain Ruby: tests/test_structure_fit.rb.
  module StructureFit
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[TOL JAMB IN_COLUMN MIN_HEIGHT].each { |c| remove_const(c) if const_defined?(c, false) }
    TOL = 1.0
    # The wall a door needs beside a column: nearly all of it inside the column, less than any check calls a clash.
    JAMB = 1.02
    IN_COLUMN = 0.98
    MIN_HEIGHT = 50.0

    class << self
      # Returns the solids and openings to build, which parts were split, and what to look at. Beams and slabs
      # carry their heights as z ([bottom, top]); a wall gets top_points_mm, a column height_mm.
      def apply(solids, openings, floors, problems)
        kinds = solids.group_by { |p| p['type'] }
        kinds.default = []
        notes = []
        split = {}
        slabs = kinds['slab'].map { |s| slab(s, floors) }
        beams = kinds['beam'].flat_map { |b| beam(b, slabs, floors, notes, problems) }
        columns = kinds['column'].flat_map { |c| column(c, slabs, beams, floors, split) }
        cut = cut_beams(beams, columns, floors, split, notes)
        walls, held = cut_walls(kinds['wall'], columns, openings, split, notes, problems)
        walls = walls.map { |w| wall_top(w, slabs + beams, floors, notes) }
        { solids: walls + columns + cut + slabs, openings: held, split: split, notes: notes }
      end

      # Outline of a slab in plan; a slab given by its box is a rectangle.
      def ring(part)
        part['points_mm'] || [[part['x_from'], part['y_from']], [part['x_to'], part['y_from']], [part['x_to'], part['y_to']], [part['x_from'], part['y_to']]]
      end

      private

      def slab(s, floors)
        top = floors[s['storey']][:base] + (s['top_mm'] || 0)
        s.merge('z' => [top - s['height_mm'], top])
      end

      # height_mm of a beam is the depth written on drawings: from the top of the slab to the underside of the beam.
      # Returns one stretch per height: slabs at two levels, or the edge of a stair hole, change the top of a beam.
      def beam(b, slabs, floors, notes, problems)
        top = floors[b['storey']][:base] + (b['top_mm'] || 0)
        bottom = top - b['height_mm']
        lo, hi, low, high = axis(b)
        lines = [b[low] + TOL, (b[low] + b[high]) / 2.0, b[high] - TOL]
        near = slabs.select { |s| s['z'][0] < top && s['z'][1] > bottom && overlap?(s, b) }
        marks = near.flat_map { |s| lines.flat_map { |l| crossings(s, lo, l) } }.select { |m| m > b[lo] && m < b[hi] }
        stops = [b[lo], *marks.sort, b[hi]].map(&:to_f)
        part = []
        runs = stops.each_cons(2).reject { |from, to| to - from < 0.01 }.map do |from, to|
          mid = (from + to) / 2.0
          over = near.map { |s| [s, lines.count { |l| on?(s, lo == 'x_from' ? [mid, l] : [l, mid]) }] }.reject { |_, n| n.zero? }
          part.concat(over.map(&:first)) if over.sum(&:last) < lines.size && over.any?
          [from, to, [top, *over.map { |s, _| s['z'][0] }].min]
        end
        part.uniq.each { |s| notes << "#{b['id']}: slab #{s['id']} covers only part of its width." }
        runs = level_runs(runs)
        thin = runs.map(&:last).min - bottom
        if thin < MIN_HEIGHT
          problems << "#{b['id']}: only #{thin.round} mm of it is left under the slab. height_mm of a beam counts from the top of the slab."
          return []
        end
        runs.map { |from, to, z| b.merge(lo => from, hi => to, 'z' => [bottom, z]) }
      end

      # Joins stretches of one height; one too short to build takes the lower height of its neighbours.
      def level_runs(runs)
        out = []
        runs.each do |from, to, z|
          last = out.last
          if last && ((last[2] - z).abs < 0.01 || to - from < MIN_HEIGHT || last[1] - last[0] < MIN_HEIGHT)
            last[1] = to
            last[2] = [last[2], z].min
          else
            out << [from, to, z]
          end
        end
        out
      end

      def column(c, slabs, beams, floors, split)
        return [c] if c['height_mm']

        floor = floors[c['storey']]
        base = floor[:base] + (c['base_mm'] || 0)
        middle = [(c['x_from'] + c['x_to']) / 2.0, (c['y_from'] + c['y_to']) / 2.0]
        # A column that starts at its footing goes on above the slab of its own floor.
        above = [base, floor[:base]].max + MIN_HEIGHT
        # In a stair hole the next slab over it is that of a storey further up: not for this column.
        reach = above..(floor[:top] + MIN_HEIGHT)
        under = slabs.select { |s| s['z'][0] > above && reach.cover?(s['z'][0]) && on?(s, middle) }.map { |s| s['z'][0] }
        # No slab over it: up to the top of the beams it carries.
        under = beams.select { |b| b['z'][0] > above && reach.cover?(b['z'][0]) && overlap?(b, c) }.map { |b| b['z'][1] } if under.empty?
        top = under.min || floor[:top]
        lower = []
        at = base
        slabs.select { |s| s['z'][0] <= above && s['z'][1] > base + TOL && on?(s, middle) }.sort_by { |s| s['z'][0] }.each do |s|
          lower << [at, s['z'][0]] if s['z'][0] - at >= MIN_HEIGHT
          at = [at, s['z'][1]].max
        end
        return [c.merge('height_mm' => top - base)] if at == base

        # The part above the slab keeps the name, the neck under it is the next piece.
        made = [[at, top], *lower].each_with_index.map do |(from, to), i|
          c.merge('id' => i.zero? ? c['id'] : "#{c['id']}.#{i + 1}", 'base_mm' => from - floor[:base], 'height_mm' => to - from)
        end
        split[c['id']] = made.map { |p| p['id'] } if made.size > 1
        made
      end

      # Deeper beams run through, then longer ones; the others stop at their faces.
      def cut_beams(beams, columns, floors, split, notes)
        done = []
        beams.group_by { |b| b['id'] }.values.sort_by { |runs| [-runs[0]['height_mm'], -runs.sum { |b| length(b) }, runs[0]['id']] }.each do |runs|
          made = runs.flat_map do |b|
            posts = columns.select do |c|
              base = floors[c['storey']][:base] + (c['base_mm'] || 0)
              base < b['z'][1] - TOL && base + c['height_mm'] > b['z'][0] + TOL
            end
            others = done.select { |d| d['z'][0] < b['z'][1] - TOL && d['z'][1] > b['z'][0] + TOL }
            pieces(b, posts + others, notes)
          end
          id = runs[0]['id']
          made = made.each_with_index.map { |p, i| p.merge('id' => i.zero? ? id : "#{id}.#{i + 1}") }
          split[id] = made.map { |p| p['id'] } unless made.size == 1
          done.concat(made)
        end
        notes.uniq!
        done
      end

      def cut_walls(walls, columns, openings, split, notes, problems)
        held = openings.group_by { |o| o['in'] }
        out = []
        doors = []
        walls.each do |w|
          mine = held[w['id']] || []
          if w['top_points_mm'] && columns.any? { |c| c['storey'] == w['storey'] && overlap?(c, w) }
            notes << "#{w['id']}: has its own top_points_mm, so it was not cut at the columns it meets."
            out << w
            doors.concat(mine)
            next
          end
          lo, hi = axis(w)
          parts = pieces(w, columns.select { |c| c['storey'] == w['storey'] }, notes)
          split[w['id']] = parts.map { |p| p['id'] } unless parts.size == 1
          faces = parts.to_h { |p| [p['id'], [p[lo], p[hi]]] }
          mine.each do |o|
            home = parts.find { |p| o[lo] >= p[lo] - TOL && o[hi] <= p[hi] + TOL }
            next problems << "#{o['id']}: runs into a column. Move it or the column." unless home

            # A door right beside a column needs a sliver of wall as its jamb: it goes inside the column.
            o = o.merge('in' => home['id'])
            if home[lo] > w[lo] && o[lo] - faces[home['id']][0] < JAMB
              o[lo] = faces[home['id']][0] + JAMB - IN_COLUMN
              home[lo] = o[lo] - JAMB
            end
            if home[hi] < w[hi] && faces[home['id']][1] - o[hi] < JAMB
              o[hi] = faces[home['id']][1] - JAMB + IN_COLUMN
              home[hi] = o[hi] + JAMB
            end
            doors << o
          end
          out.concat(parts)
        end
        [out, doors]
      end

      # What is left of a wall or beam between the parts that cross its whole width.
      def pieces(part, cutters, notes)
        lo, hi, low, high = axis(part)
        gaps = cutters.select { |c| overlap?(c, part) }.map do |c|
          if c[low] > part[low] + TOL || c[high] < part[high] - TOL
            notes << "#{part['id']} and #{c['id']} overlap: #{c['id']} does not cross its whole width."
            next
          end
          [c[lo], c[hi]]
        end.compact.sort
        left = []
        at = part[lo]
        gaps.each do |a, b|
          left << [at, a] if a - at > TOL
          at = [at, b].max
        end
        left << [at, part[hi]] if part[hi] - at > TOL
        left.each_with_index.map { |(a, b), i| part.merge('id' => i.zero? ? part['id'] : "#{part['id']}.#{i + 1}", lo => a, hi => b) }
      end

      # The top of a wall follows the lowest beam or slab over each stretch of it.
      def wall_top(w, above, floors, notes)
        return w if w['height_mm'] || w['top_points_mm']

        floor = floors[w['storey']]
        base = floor[:base] + (w['base_mm'] || 0)
        lo, hi, low, high = axis(w)
        # Nothing above its own storey: through a stair hole the slab of a later storey would be found.
        over = above.select { |a| a['z'][0] > [base, floor[:base]].max + MIN_HEIGHT && a['z'][0] <= floor[:top] + MIN_HEIGHT && overlap?(a, w) }
        above.each do |a|
          next unless a['type'] == 'slab' && a['z'][0] <= [base, floor[:base]].max + MIN_HEIGHT && a['z'][1] > base + TOL && a['z'][0] < floor[:top] && overlap?(a, w)

          notes << "#{w['id']}: starts below slab #{a['id']} and runs through it. Start it on the slab, or give the part below as a wall of its own."
        end
        over.each do |a|
          next unless a['type'] == 'beam' && axis(a) == axis(w) && (a[low] > w[low] + TOL || a[high] < w[high] - TOL)

          notes << "#{w['id']}: beam #{a['id']} covers only part of its thickness, the whole wall ends under it."
        end
        middle = (w[low] + w[high]) / 2.0
        marks = over.flat_map { |a| a['type'] == 'slab' ? crossings(a, lo, middle) : [a[lo], a[hi]] }
        stops = [w[lo], *marks.select { |m| m > w[lo] + TOL && m < w[hi] - TOL }.sort, w[hi]]
        stops = stops.each_with_object([]) { |m, all| all << m if all.empty? || m - all.last > TOL }
        stops[-1] = w[hi]
        heights = stops.each_cons(2).map do |a, b|
          mid = (a + b) / 2.0
          at = lo == 'x_from' ? [mid, middle] : [middle, mid]
          under = over.select { |s| s['type'] == 'slab' ? on?(s, at) : mid.between?(s[lo], s[hi]) }.map { |s| s['z'][0] }
          (under.min || floor[:top]) - base
        end
        return w.merge('height_mm' => heights[0]) if heights.uniq.size == 1

        steps = stops.each_cons(2).zip(heights).flat_map { |(a, b), h| [[a - w[lo], h], [b - w[lo], h]] }
        w.merge('top_points_mm' => steps.each_with_index.reject { |(_, h), i| i.positive? && i < steps.size - 1 && steps[i - 1][1] == h && steps[i + 1][1] == h }.map(&:first))
      end

      def axis(p)
        p['x_to'] - p['x_from'] >= p['y_to'] - p['y_from'] ? %w[x_from x_to y_from y_to] : %w[y_from y_to x_from x_to]
      end

      def length(p)
        lo, hi = axis(p)
        p[hi] - p[lo]
      end

      def overlap?(a, b)
        [%w[x_from x_to], %w[y_from y_to]].all? { |lo, hi| [a[hi], b[hi]].min - [a[lo], b[lo]].max > TOL }
      end

      # Points on the middle line of a beam, away from its ends.
      def spots(b)
        lo, hi, low, high = axis(b)
        (0..8).map do |i|
          along = b[lo] + (b[hi] - b[lo]) * (i + 0.5) / 9
          across = (b[low] + b[high]) / 2.0
          lo == 'x_from' ? [along, across] : [across, along]
        end
      end

      def on?(slab, point)
        inside?(ring(slab), point) && (slab['holes_mm'] || []).none? { |h| inside?(h, point) }
      end

      def inside?(ring, (x, y))
        ring.each_index.count do |i|
          a = ring[i - 1]
          b = ring[i]
          (a[1] > y) != (b[1] > y) && x < a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]).to_f
        end.odd?
      end

      # Where the outline and holes of a slab cross the middle line of a wall.
      def crossings(slab, lo, middle)
        k = lo == 'x_from' ? 0 : 1
        [ring(slab), *(slab['holes_mm'] || [])].flat_map do |r|
          r.each_index.map do |i|
            a = r[i - 1]
            b = r[i]
            next if (a[1 - k] > middle) == (b[1 - k] > middle)

            a[k] + (b[k] - a[k]) * (middle - a[1 - k]) / (b[1 - k] - a[1 - k]).to_f
          end.compact
        end
      end
    end
  end
end
