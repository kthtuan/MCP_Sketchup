# Points at doors of the library through any number of groups: one click selects a door and shows its
# settings in the window, Shift+click adds or takes away. Nothing in the model changes.
module AISketchBridge
  class DoorPicker
    def activate
      AISketchBridge.ensure_root_editing_context(Sketchup.active_model)
      @over = nil
      DoorDialog.picking(true)
      tell
      Sketchup.active_model.active_view.invalidate
    end

    def deactivate(view)
      DoorDialog.picking(false)
      view.invalidate
    end

    def resume(view)
      tell
      view.invalidate
    end

    def onCancel(_reason, _view)
      Sketchup.active_model.select_tool(nil)
    end

    def onMouseMove(_flags, x, y, view)
      found = at(x, y, view)
      return if (found && found[:entity]) == (@over && @over[:entity]) && (found && found[:parent_tr].to_a) == (@over && @over[:parent_tr].to_a)

      @over = found
      tell
      view.invalidate
    end

    def onLButtonUp(flags, x, y, view)
      found = at(x, y, view)
      add = (flags & CONSTRAIN_MODIFIER_MASK) != 0
      return if found.nil? && add
      return DoorDialog.say('Chỗ này không có cửa của thư viện. Muốn dựng cửa mới: chọn một loại rồi bấm "Bấm vào mô hình".', false) unless found

      DoorDialog.pick_door(found, add)
      view.invalidate
    end

    def draw(view)
      DoorDialog.picked.each { |p| outline(view, p, 4, Sketchup::Color.new(199, 134, 31)) }
      return unless @over && @over[:entity].valid?

      outline(view, @over, 2, Sketchup::Color.new(60, 140, 200))
      view.tooltip = label(@over)
    end

    def getExtents
      box = Geom::BoundingBox.new
      (DoorDialog.picked + [@over].compact).each { |p| box.add(corners(p)) if p[:entity].valid? }
      box
    end

    private

    # The door the cursor is on, or nil: { entity:, parent_tr: }. Only what is in front counts.
    def at(x, y, view)
      helper = view.pick_helper
      helper.do_pick(x, y)
      eye, dir = view.pickray(x, y)
      hits = (0...helper.count).filter_map do |i|
        path = helper.path_at(i)
        next unless path && path.last

        t = depth(path.last, helper.transformation_at(i), eye, dir)
        [path.last.is_a?(Sketchup::Face) ? 0 : 1, t, path] if t
      end
      # A face is exactly under the cursor, an edge only near it.
      path = hits.min_by { |kind, t, _| [kind, t] }&.last
      path && DoorPicker.door_in(path)
    end

    # How far along the ray, measured in the space of the entity: the same number as in the model.
    def depth(leaf, tr, eye, dir)
      inverse = tr.inverse
      e = eye.transform(inverse)
      d = dir.transform(inverse)
      if leaf.is_a?(Sketchup::Face)
        a, b, c, w = leaf.plane
        slope = a * d.x + b * d.y + c * d.z
        slope.abs < 1e-9 ? nil : -(a * e.x + b * e.y + c * e.z + w) / slope
      elsif leaf.respond_to?(:bounds) # the axes of the model are picked too, and have none
        p = leaf.is_a?(Sketchup::Edge) ? Geom.closest_points([e, d], leaf.line).first : leaf.bounds.center
        ((p.x - e.x) * d.x + (p.y - e.y) * d.y + (p.z - e.z) * d.z) / (d.x * d.x + d.y * d.y + d.z * d.z)
      end
    end

    # The outermost door along a pick path, with everything above it multiplied.
    def self.door_in(path)
      tr = IDENTITY
      path.each do |e|
        next unless e.respond_to?(:definition)
        return { entity: e, parent_tr: tr } if AISketchBridge.door_record(e.definition)

        tr *= e.transformation
      end
      nil
    end

    def corners(picked)
      tr = picked[:parent_tr] * picked[:entity].transformation
      box = picked[:entity].definition.bounds
      (0..7).map { |i| box.corner(i).transform(tr) }
    end

    def outline(view, picked, width, color)
      return unless picked[:entity].valid?

      c = corners(picked)
      view.line_width = width
      view.drawing_color = color
      view.draw(GL_LINES, [0, 1, 1, 3, 3, 2, 2, 0, 4, 5, 5, 7, 7, 6, 6, 4, 0, 4, 1, 5, 2, 6, 3, 7].map { |i| c[i] })
    end

    def label(picked)
      record = AISketchBridge.door_record(picked[:entity].definition)
      record ? "#{record['code']} #{DoorLibrary.size_text(record['spec'])}" : ''
    end

    def tell
      Sketchup.status_text = @over ? "#{label(@over)}: bấm để chọn, Shift+bấm để chọn thêm." : 'Đưa chuột vào một cửa đã dựng, trong group nào cũng được. Esc để thoát.'
    end
  end
end
