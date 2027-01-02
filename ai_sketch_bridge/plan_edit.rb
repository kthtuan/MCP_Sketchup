require 'json'

module AISketchBridge
  # Changes to the drawing of the 2D plan panel that come from outside of it: from an AI client (edit_plan2d) and
  # from a file of element types that a company shares. Plain Ruby on the list of parts: tests/test_plan_edit.rb.
  module PlanEdit
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[KEYS PART_KEYS STOREY_KEYS GRID_KEYS UNDER_KEYS READ_KEYS KINDS BOX FORMAT MAX_TYPES].each { |c| remove_const(c) if const_defined?(c, false) }
    KEYS = %w[storeys grids underlays add change remove].freeze
    PART_KEYS = %w[id type storey x_from x_to y_from y_to in base_mm height_mm top_mm points_mm holes_mm as_is top_points_mm].freeze
    STOREY_KEYS = %w[storey name base_mm top_mm].freeze
    GRID_KEYS = %w[id axis at].freeze
    UNDER_KEYS = %w[storey path page origin_mm region_mm scaled_by print_scale read layer_roles].freeze
    READ_KEYS = %w[door_height_mm window_height_mm window_sill_mm layer_roles].freeze
    # The sizes a type of each kind has, and how it is called when it has to be made.
    KINDS = {
      'wall' => [%w[thick], 'Tường %s'], 'column' => [%w[wide deep], 'Cột %sx%s'], 'beam' => [%w[wide height], 'Dầm %sx%s'],
      'slab' => [%w[thick], 'Sàn %s'], 'door' => [%w[wide height], 'Cửa %sx%s'], 'window' => [%w[wide height sill], 'Sổ %sx%s']
    }.freeze
    BOX = %w[x_from x_to y_from y_to].freeze
    FORMAT = 'ai-sketch-plan-types'
    MAX_TYPES = 200

    class << self
      # Returns the drawing with the changes in it and which ids were added, changed and removed. doc itself stays as it is.
      def merge(doc, ops)
        doc = doc ? JSON.parse(JSON.generate(doc)) : { 'version' => 1, 'storeys' => [], 'types' => {}, 'grids' => [], 'parts' => [] }
        %w[storeys grids parts].each { |k| doc[k] ||= [] }
        doc['types'] ||= {}
        raise ArgumentError, "Give at least one of #{KEYS.join(', ')}." if KEYS.all? { |k| Array(ops[k]).empty? }

        KEYS.each { |k| raise ArgumentError, "#{k} must be a list." unless ops[k].nil? || ops[k].is_a?(Array) }
        storeys(doc, ops['storeys'] || [])
        removed = remove(doc, ops['remove'] || [])
        grids(doc, ops['grids'] || [])
        under = (ops['underlays'] || []).map { |u| underlay(doc, u) }
        used = (doc['parts'] + doc['grids']).to_h { |p| [p['id'], true] }
        added = (ops['add'] || []).map { |p| add(doc, p, used) }
        changed = (ops['change'] || []).map { |p| change(doc, p) }
        raise ArgumentError, 'The drawing has no storeys yet: send storeys with base_mm and top_mm.' if doc['storeys'].empty?

        walls = doc['parts'].select { |p| p['type'] == 'wall' }.to_h { |w| [w['id'], w] }
        openings(doc, walls)
        fresh = (added + changed).to_h { |id| [id, true] }
        doc['parts'].each { |p| p['kind'] = kind(doc, p, walls) if fresh[p['id']] || !p['kind'] }
        did = { 'added' => added, 'changed' => changed - added, 'removed' => removed }
        [doc, under.any? ? did.merge('underlays' => under) : did]
      end

      # The changes of a proposal without those to parts the user has removed since.
      def still_there(doc, ops)
        here = (doc['parts'] + doc['grids'] + Array(ops['add'])).to_h { |p| [p['id'], true] }
        ops.transform_values(&:dup).tap do |out|
          out['change']&.select! { |p| here[p['id']] }
          out['remove']&.select! { |id| here[id] }
        end
      end

      # The types of a file into those of a drawing. A name that is there with other sizes keeps the sizes of the drawing.
      def add_types(types, more)
        out = JSON.parse(JSON.generate(types || {}))
        new = 0
        kept = []
        more.each do |kind, list|
          here = (out[kind] ||= [])
          list.each do |t|
            old = here.find { |q| q['id'] == t['id'] || q['name'] == t['name'] }
            if old.nil?
              here << t
              new += 1
            elsif KINDS[kind][0].any? { |k| (old[k].to_f - t[k].to_f).abs > 0.01 }
              kept << t['name']
            end
          end
        end
        [out, new, kept]
      end

      def types_file(types)
        JSON.pretty_generate('format' => FORMAT, 'version' => 1, 'types' => KINDS.to_h { |kind, (keys, _)| [kind, ((types || {})[kind] || []).map { |t| t.slice('id', 'name', *keys) }] })
      end

      def read_types(text)
        data = JSON.parse(text.delete_prefix("\uFEFF"))
        raise ArgumentError, 'File này không phải bộ loại cấu kiện.' unless data.is_a?(Hash) && data['format'] == FORMAT && data['types'].is_a?(Hash)

        data['types'].slice(*KINDS.keys).to_h do |kind, list|
          raise ArgumentError, "Bộ loại hỏng ở phần #{kind}." unless list.is_a?(Array) && list.size <= MAX_TYPES

          keys = KINDS[kind][0]
          [kind, list.map do |t|
            good = t.is_a?(Hash) && t['name'].is_a?(String) && t['name'].size.between?(1, 64) &&
                   keys.all? { |k| t[k].is_a?(Numeric) && t[k].between?(k == 'sill' ? 0 : 20, 20_000) }
            raise ArgumentError, "Bộ loại hỏng ở phần #{kind}: mỗi loại cần tên và kích thước từ 20 mm." unless good

            t.slice('name', *keys).merge('id' => t['id'].is_a?(String) && !t['id'].empty? ? t['id'] : t['name'])
          end]
        end
      rescue JSON::ParserError
        raise ArgumentError, 'File này không phải bộ loại cấu kiện.'
      end

      # The type with the sizes of the part; made when there is none. A part that has a type and got other sizes stays of its
      # sort: "Tường gạch 220" made thinner becomes "Tường gạch 150", not any other wall of 150.
      def kind(doc, p, walls)
        short = [p['x_to'] - p['x_from'], p['y_to'] - p['y_from']].min
        sizes = case p['type']
                when 'wall' then [short]
                when 'column' then [p['x_to'] - p['x_from'], p['y_to'] - p['y_from']]
                when 'beam' then [short, p['height_mm']]
                when 'slab' then [p['height_mm']]
                else
                  lo, hi = along(walls[p['in']])
                  [p[hi] - p[lo], p['height_mm'], p['base_mm']].first(KINDS[p['type']][0].size)
                end
        sizes = sizes.map { |v| (v % 1).zero? ? v.to_i : v.round(1) }
        keys, name = KINDS[p['type']]
        list = (doc['types'][p['type']] ||= [])
        old = list.find { |t| t['id'] == p['kind'] }
        same = list.select { |t| keys.zip(sizes).all? { |k, v| (t[k].to_f - v).abs <= 0.5 } }
        return old['id'] if same.include?(old)

        same = same.select { |t| sort_of(t) == sort_of(old) } if old
        return same.first['id'] if same.any?

        text = old ? renamed(old, keys, sizes) : format(name, *sizes)
        id = list.any? { |t| t['id'] == text } ? "#{text} (#{list.size + 1})" : text
        list << (old || {}).merge('id' => id, 'name' => id).merge(keys.zip(sizes).to_h)
        id
      end

      private

      def number?(v)
        v.is_a?(Numeric) && v.finite? && v.abs <= 1_000_000
      end

      # A site plan lies kilometres from zero: that far a file may be, the building may not.
      def in_file?(v)
        v.is_a?(Numeric) && v.finite? && v.abs <= 1_000_000_000
      end

      def known(item, keys, what)
        raise ArgumentError, "Each of #{what} must be an object." unless item.is_a?(Hash)

        extra = item.keys - keys
        raise ArgumentError, "Unknown key in #{what}: #{extra.first}" if extra.any?
      end

      def storeys(doc, list)
        list.each do |s|
          known(s, STOREY_KEYS, 'storeys')
          raise ArgumentError, 'storey must be 1 to 60.' unless s['storey'].is_a?(Integer) && s['storey'].between?(1, 60)

          old = doc['storeys'].find { |q| q['storey'] == s['storey'] }
          doc['storeys'] << (old = { 'storey' => s['storey'], 'name' => "Tầng #{s['storey']}" }) unless old
          old.merge!(s)
          raise ArgumentError, "Storey #{s['storey']} needs base_mm and top_mm." unless number?(old['base_mm']) && number?(old['top_mm'])
        end
        doc['storeys'].sort_by! { |s| s['base_mm'] }
      end

      def grids(doc, list)
        list.each do |q|
          known(q, GRID_KEYS, 'grids')
          raise ArgumentError, 'A grid line needs id, axis "x" (a line at that x) or "y", and at in mm.' unless id?(q['id']) && %w[x y].include?(q['axis']) && number?(q['at'])
          raise ArgumentError, "#{q['id']} is the id of a part." if doc['parts'].any? { |p| p['id'] == q['id'] }

          doc['grids'].reject! { |g| g['id'] == q['id'] }
          doc['grids'] << q
        end
      end

      # The drawing under a storey, one for each. x and y are where the zero of the file lies on the panel.
      def underlay(doc, u)
        known(u, UNDER_KEYS, 'underlays')
        raise ArgumentError, "underlays: storey #{u['storey']} is not in the drawing. Send it in storeys." unless doc['storeys'].any? { |s| s['storey'] == u['storey'] }
        raise ArgumentError, 'underlays: give path, the full path of a .dxf, .dwg, .pdf, .png or .jpg file.' unless u['path'].is_a?(String) && u['path'].match?(/\A[^\x00-\x1f]{1,1024}\.(dxf|dwg|pdf|png|jpe?g)\z/i)

        ox, oy = u['origin_mm'] || [0, 0]
        page, by, print = [u['page'] || 1, u['scaled_by'] || 1, u['print_scale']]
        raise ArgumentError, 'underlays: origin_mm must be [x, y] in mm.' unless in_file?(ox) && in_file?(oy)
        raise ArgumentError, 'underlays: page is a whole number, scaled_by and print_scale are above 0.' unless page.is_a?(Integer) && page.positive? && [by, print || 1].all? { |v| number?(v) && v.positive? }

        path = u['path'].tr('\\', '/')
        out = { 'storey' => u['storey'], 'path' => path, 'name' => File.basename(path), 'page' => page, 'x' => -ox, 'y' => -oy, 'mm' => by }
        out['print'] = print if print
        if (region = u['region_mm'])
          clip = region.is_a?(Hash) ? region.values_at('min_mm', 'max_mm').flatten : []
          raise ArgumentError, 'underlays: region_mm needs min_mm [x, y] and max_mm [x, y].' unless clip.size == 4 && clip.all? { |v| in_file?(v) } && clip[0] < clip[2] && clip[1] < clip[3]

          out['clip'] = clip
        end
        reading(u) if u['read']
        # Kept, so that the button that reads the walls again takes the same layers.
        roles = u['layer_roles'] || u.dig('read', 'layer_roles')
        out['roles'] = roles if roles
        doc['under'] = (doc['under'] || []).reject { |q| q['storey'] == u['storey'] } << out
        u['storey']
      end

      # A plan shows no heights, and they are not guessed.
      def reading(u)
        known(u['read'], READ_KEYS, 'read')
        raise ArgumentError, 'underlays: read works on a .dxf or .dwg file.' unless u['path'].match?(/\.(dxf|dwg)\z/i)

        heights = u['read'].values_at(*READ_KEYS.first(3))
        raise ArgumentError, 'underlays: read needs door_height_mm, window_height_mm and window_sill_mm. Ask the user.' unless heights.all? { |v| number?(v) } && heights.first(2).all?(&:positive?) && heights[2] >= 0
      end

      def id?(id)
        id.is_a?(String) && id.size.between?(1, 64)
      end

      def remove(doc, ids)
        ids.flat_map do |id|
          gone = doc['parts'].select { |p| p['id'] == id || p['in'] == id } + doc['grids'].select { |g| g['id'] == id }
          raise ArgumentError, "Nothing to remove with id #{id}. Call read_plan2d." if gone.empty?

          %w[parts grids].each { |k| doc[k].reject! { |p| gone.include?(p) } }
          gone.map { |p| p['id'] }
        end
      end

      def add(doc, part, used)
        known(part, PART_KEYS, 'add')
        raise ArgumentError, 'A new part needs an id of 1 to 64 characters.' unless id?(part['id'])
        raise ArgumentError, "#{part['id']} is already in the drawing: use change, or another id." if used[part['id']]
        raise ArgumentError, "#{part['id']}: type must be #{KINDS.keys.join(', ')}." unless KINDS.key?(part['type'])

        doc['parts'] << checked({ 'storey' => 1 }.merge(part))
        used[part['id']] = true
        part['id']
      end

      def change(doc, part)
        known(part, PART_KEYS, 'change')
        old = doc['parts'].find { |p| p['id'] == part['id'] }
        raise ArgumentError, "No part with id #{part['id']}. Call read_plan2d." unless old
        raise ArgumentError, "#{part['id']}: the type cannot change. Remove it and add another part." if part['type'] && part['type'] != old['type']

        part.each { |k, v| v.nil? ? old.delete(k) : old[k] = v }
        checked(old)
        part['id']
      end

      def checked(p)
        if p['type'] == 'slab' && p['points_mm'].is_a?(Array) && p['points_mm'].all? { |q| q.is_a?(Array) && q.size == 2 && q.all? { |v| number?(v) } } && p['points_mm'].any?
          xs, ys = p['points_mm'].transpose
          p.merge!('x_from' => xs.min, 'x_to' => xs.max, 'y_from' => ys.min, 'y_to' => ys.max)
        end
        # An opening may leave out the sides it shares with its wall.
        unless KINDS[p['type']][0].include?('sill') || p['type'] == 'door' || (BOX.all? { |k| number?(p[k]) } && p['x_to'] > p['x_from'] && p['y_to'] > p['y_from'])
          raise ArgumentError, "#{p['id']}: needs x_from < x_to and y_from < y_to in mm."
        end
        need = { 'beam' => %w[height_mm], 'slab' => %w[height_mm], 'door' => %w[height_mm in], 'window' => %w[base_mm height_mm in] }[p['type']] || []
        lacks = need.reject { |k| p[k] }
        raise ArgumentError, "#{p['id']}: needs #{lacks.join(' and ')}. Ask the user, do not guess." if lacks.any?
        p
      end

      def along(p)
        p['x_to'] - p['x_from'] >= p['y_to'] - p['y_from'] ? %w[x_from x_to y_from y_to] : %w[y_from y_to x_from x_to]
      end

      # Doors and windows go right through their wall, also after the wall moved.
      def openings(doc, walls)
        doc['parts'].each do |p|
          next unless %w[door window].include?(p['type'])

          wall = walls[p['in']]
          raise ArgumentError, "#{p['id']}: \"in\" must name a wall of the drawing." unless wall

          lo, hi, low, high = along(wall)
          raise ArgumentError, "#{p['id']}: needs #{lo} < #{hi}, measured along wall #{wall['id']}." unless number?(p[lo]) && number?(p[hi]) && p[hi] > p[lo]
          raise ArgumentError, "#{p['id']}: does not lie in wall #{wall['id']} (#{lo} #{wall[lo]} to #{wall[hi]})." if p[lo] < wall[lo] || p[hi] > wall[hi]

          p.merge!('storey' => wall['storey'], low => wall[low], high => wall[high])
        end
      end

      def sort_of(type)
        type['name'].to_s.gsub(/\s*\([^)]*\)\z/, '').gsub(/\d+(?:[.,]\d+)?(?:\s*[x×]\s*\d+(?:[.,]\d+)?)*/, '').strip.downcase
      end

      def renamed(old, keys, sizes)
        text = ->(list) { list.first(2).map { |v| (v.to_f % 1).zero? ? v.to_i : v.to_f.round(1) }.join('x') }
        was, now = text.call(old.values_at(*keys)), text.call(sizes)
        name = old['name'].to_s
        name.match?(/(?<!\d)#{Regexp.escape(was)}(?!\d)/) ? name.sub(/(?<!\d)#{Regexp.escape(was)}(?!\d)/, now) : "#{name.sub(/\s*\([^)]*\)\z/, '')} (#{now})"
      end
    end
  end
end
