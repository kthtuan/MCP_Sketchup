require 'json'
require 'digest'
require 'fileutils'
require 'time'

# Project record kept inside the .skp: save_project stores a JSON object written by the AI
# (the plugin does not read or check what is in it) together with the reference images the
# user chose; read_project gives it back in a later chat, with any AI client.
module AISketchBridge
  module Project
    # Reloading this file (Reload bridge, a new version over a running one) must use the new values.
    %i[DICT MAX_RECORD_BYTES MAX_IMAGES MAX_IMAGE_BYTES IMAGE_EXTS FOLDER_SUFFIX MAX_LOCKED_SIZES LOCKED_KEYS MAX_WALK].each { |c| remove_const(c) if const_defined?(c, false) }
    DICT = 'ai_sketch_bridge_project'
    MAX_RECORD_BYTES = 64 * 1024
    MAX_IMAGES = 8
    MAX_IMAGE_BYTES = 50 * 1024 * 1024
    IMAGE_EXTS = %w[.png .jpg .jpeg .webp .pdf].freeze
    FOLDER_SUFFIX = '_AI_Sketch_Bridge'
    MAX_LOCKED_SIZES = 64
    LOCKED_KEYS = %w[target axis value_mm tolerance_mm source].freeze
    MAX_WALK = 20_000

    class << self
      def read(model)
        raw = model.get_attribute(DICT, 'record')
        unless raw.is_a?(String) && !raw.empty?
          return { 'record' => nil, 'revision' => 0, 'saved_at' => nil, 'images' => [], 'locked_sizes' => [], 'size_checks' => [], 'plan_check' => PlanCheck.check(model) }
        end

        record = begin
          JSON.parse(raw)
        rescue JSON::ParserError
          raise 'The project record in this model is damaged and cannot be read.'
        end
        {
          'record' => record,
          'revision' => current_revision(model),
          'saved_at' => model.get_attribute(DICT, 'saved_at'),
          'images' => stored_images(model).map { |img| image_status(img) },
          'locked_sizes' => stored_locked_sizes(model),
          'size_checks' => size_checks(model),
          'plan_check' => PlanCheck.check(model)
        }
      end

      def save(model, request)
        record = request['record']
        raise ArgumentError, 'record must be a JSON object.' unless record.is_a?(Hash)

        json = JSON.generate(record)
        if json.bytesize > MAX_RECORD_BYTES
          raise ArgumentError, "record is #{json.bytesize} bytes; the limit is #{MAX_RECORD_BYTES} bytes. Keep only what later steps need."
        end

        current = current_revision(model)
        base = request['base_revision']
        unless base.nil? || (base.is_a?(Integer) && base >= 0)
          raise ArgumentError, 'base_revision must be a whole number of 0 or more.'
        end
        if current.positive?
          if base.nil?
            raise ArgumentError, "This model already has a project record (revision #{current}). Call read_project and send base_revision #{current}."
          end
          if base != current
            raise ArgumentError, "base_revision #{base} is not the current revision #{current}: the record changed since you read it. Call read_project again and merge your changes."
          end
        elsif base && base != 0
          raise ArgumentError, "This model has no project record yet: send base_revision 0 or leave it out."
        end

        locked = request.key?('locked_sizes') ? validate_locked_sizes(request['locked_sizes']) : nil
        sources = validate_image_paths(request['image_paths'])
        previous = stored_images(model)
        hashed = sources.map { |path| [path, Digest::SHA256.file(path).hexdigest] }
        new_hashes = hashed.map(&:last)
        kept = previous.reject { |img| new_hashes.include?(img['sha256']) }
        hashed = hashed.uniq(&:last)
        if kept.size + hashed.size > MAX_IMAGES
          raise ArgumentError, "A project keeps at most #{MAX_IMAGES} images; it has #{kept.size} and you sent #{hashed.size} new ones."
        end

        model_name = model.title.to_s.empty? ? 'this model' : model.title
        summary = "Save the project record (revision #{current + 1}, #{json.bytesize} bytes)"
        summary += " and #{hashed.size} image(s)" unless hashed.empty?
        summary += ", #{locked.size} approved size(s)" if locked
        raise 'User declined in SketchUp.' unless AISketchBridge.confirm_edit("#{summary} in #{model_name}?")

        folder = image_folder(model)
        note = nil
        added = hashed.map do |path, sha|
          entry = { 'name' => File.basename(path), 'original_path' => path, 'sha256' => sha, 'bytes' => File.size(path) }
          if folder
            entry['path'] = copy_into(folder, path, sha)
          else
            entry['path'] = path
          end
          entry
        end
        if !hashed.empty? && folder.nil?
          note = 'The model has not been saved yet, so the images stay where they are (only their paths are kept). Save the .skp and call save_project again with the same image_paths to copy them next to it.'
        end
        images = kept + added
        revision = current + 1
        saved_at = Time.now.utc.iso8601

        model.start_operation('AI Sketch Bridge: save project record', true)
        begin
          model.set_attribute(DICT, 'record', json)
          model.set_attribute(DICT, 'revision', revision)
          model.set_attribute(DICT, 'saved_at', saved_at)
          model.set_attribute(DICT, 'images', JSON.generate(images))
          model.set_attribute(DICT, 'locked_sizes', JSON.generate(locked)) if locked
          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end

        result = {
          'revision' => revision,
          'saved_at' => saved_at,
          'record_bytes' => json.bytesize,
          'images' => images.map { |img| image_status(img) }
        }
        result['images_folder'] = folder if folder && !hashed.empty?
        result['note'] = note if note
        result['locked_sizes'] = locked.size if locked
        result
      end

      # Approved sizes: the AI records them with save_project; read_project and check_model
      # measure each one again. Pure checks first, the SketchUp lookup after.
      def validate_locked_sizes(list)
        unless list.is_a?(Array) && list.size <= MAX_LOCKED_SIZES
          raise ArgumentError, "locked_sizes must be a list of at most #{MAX_LOCKED_SIZES} sizes."
        end

        seen = {}
        list.map do |t|
          raise ArgumentError, 'Each locked size must be an object.' unless t.is_a?(Hash)

          extra = t.keys.map(&:to_s) - LOCKED_KEYS
          raise ArgumentError, "Unknown locked size field: #{extra.first}" unless extra.empty?

          target = t['target']
          unless target.is_a?(String) && !target.strip.empty? && target.length <= 128 && target !~ /[\x00-\x1f]/
            raise ArgumentError, 'target must be a part name or persistent id of up to 128 characters.'
          end
          raise ArgumentError, 'axis must be x, y or z.' unless %w[x y z].include?(t['axis'])

          value = t['value_mm']
          unless value.is_a?(Numeric) && value.finite? && value.positive? && value <= 1_000_000
            raise ArgumentError, 'value_mm must be a size above 0 and up to 1000000 mm.'
          end
          tol = t['tolerance_mm']
          unless tol.is_a?(Numeric) && tol.finite? && tol >= 0 && tol <= 1000
            raise ArgumentError, 'tolerance_mm must be from 0 to 1000 mm.'
          end
          source = t['source']
          unless source.is_a?(String) && !source.strip.empty? && source.length <= 300
            raise ArgumentError, 'source must say where the size came from (up to 300 characters).'
          end
          key = "#{target.strip}:#{t['axis']}"
          raise ArgumentError, "#{key} is listed twice." if seen[key]

          seen[key] = true
          { 'target' => target.strip, 'axis' => t['axis'], 'value_mm' => value, 'tolerance_mm' => tol, 'source' => source.strip }
        end
      end

      # pass / fail for one measured size (pure).
      def judge_size(spec, measured_mm)
        diff = (measured_mm - spec['value_mm'].to_f).round(2)
        status = diff.abs <= spec['tolerance_mm'].to_f + 0.01 ? 'pass' : 'fail'
        spec.merge('status' => status, 'measured_mm' => measured_mm.round(2), 'difference_mm' => diff)
      end

      def unverified(spec, why)
        spec.merge('status' => 'unverified', 'measured_mm' => nil, 'reason' => why)
      end

      def stored_locked_sizes(model)
        raw = model.get_attribute(DICT, 'locked_sizes')
        list = raw.is_a?(String) && !raw.empty? ? JSON.parse(raw) : []
        list.is_a?(Array) ? list.select { |t| t.is_a?(Hash) && t['target'].is_a?(String) } : []
      rescue JSON::ParserError
        []
      end

      # Measures each approved size again: the part is found by persistent id or by a name only
      # one part has; the size is its extent along its own x, y or z axis, with the scale of the
      # groups it sits in. Read-only.
      def size_checks(model, specs = stored_locked_sizes(model))
        return [] if specs.empty?

        by_name = Hash.new { |h, k| h[k] = [] }
        by_id = {}
        walked = walk_parts(model.entities, Geom::Transformation.new, 0, by_name, by_id, [0])
        specs.map do |spec|
          target = spec['target']
          found = by_id[target] if target =~ /\A\d+\z/
          if found.nil?
            list = by_name[target]
            if list.size > 1
              next unverified(spec, "#{list.size} parts are named '#{target}'. Lock it by persistent id instead.")
            end

            found = list.first
          end
          unless found
            why = walked ? "No group or component named or with id '#{target}' was found." : 'The model is too large to search fully; lock the part by persistent id.'
            next unverified(spec, why)
          end
          entity, transform = found
          judge_size(spec, extent_mm(entity, transform, spec['axis']))
        end
      end

      def walk_parts(entities, parent, depth, by_name, by_id, count)
        entities.each do |e|
          next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)

          count[0] += 1
          return false if count[0] > MAX_WALK

          world = parent * e.transformation
          by_id[e.persistent_id.to_s] = [e, world]
          name = e.name.to_s
          name = e.definition.name.to_s if name.empty? && e.is_a?(Sketchup::ComponentInstance)
          by_name[name] << [e, world] unless name.empty?
          next if depth >= 8

          return false unless walk_parts(e.definition.entities, world, depth + 1, by_name, by_id, count)
        end
        true
      end

      def extent_mm(entity, world, axis)
        box = entity.definition.bounds
        return 0.0 if box.empty?

        lo = box.min
        hi = case axis
             when 'x' then Geom::Point3d.new(box.max.x, lo.y, lo.z)
             when 'y' then Geom::Point3d.new(lo.x, box.max.y, lo.z)
             else Geom::Point3d.new(lo.x, lo.y, box.max.z)
             end
        lo.transform(world).distance(hi.transform(world)).to_mm
      end

      def current_revision(model)
        rev = model.get_attribute(DICT, 'revision')
        rev.is_a?(Integer) && rev.positive? ? rev : 0
      end

      def stored_images(model)
        raw = model.get_attribute(DICT, 'images')
        list = raw.is_a?(String) && !raw.empty? ? JSON.parse(raw) : []
        list.is_a?(Array) ? list.select { |img| img.is_a?(Hash) && img['sha256'].is_a?(String) } : []
      rescue JSON::ParserError
        []
      end

      def image_status(img)
        path = img['path'].to_s
        exists = !path.empty? && File.file?(path)
        matches = exists && File.size(path) <= MAX_IMAGE_BYTES && Digest::SHA256.file(path).hexdigest == img['sha256']
        {
          'name' => img['name'], 'path' => path, 'sha256' => img['sha256'],
          'exists' => exists, 'hash_matches' => matches ? true : false
        }
      end

      def validate_image_paths(paths)
        return [] if paths.nil?
        raise ArgumentError, "image_paths must be a list of 1–#{MAX_IMAGES} file paths." unless paths.is_a?(Array) && (1..MAX_IMAGES).cover?(paths.size)

        paths.map do |p|
          raise ArgumentError, 'Each image path must be text.' unless p.is_a?(String) && !p.strip.empty?
          raise ArgumentError, 'An image path is too long.' if p.length > 1024
          raise ArgumentError, 'An image path contains control characters.' if p.match?(/[\x00-\x1f]/)

          full = File.expand_path(p.strip)
          raise ArgumentError, "Only #{IMAGE_EXTS.join(', ')} files can be kept: #{File.basename(full)}" unless IMAGE_EXTS.include?(File.extname(full).downcase)
          raise ArgumentError, "File not found: #{full}" unless File.file?(full)
          raise ArgumentError, "Links are not accepted: #{full}" if File.symlink?(full)
          raise ArgumentError, "#{File.basename(full)} is larger than #{MAX_IMAGE_BYTES / 1024 / 1024} MB." if File.size(full) > MAX_IMAGE_BYTES

          full
        end.uniq
      end

      # Folder next to the saved .skp, or nil when the model has never been saved.
      def image_folder(model)
        skp = model.path.to_s
        return nil if skp.empty?

        File.join(File.dirname(skp), "#{File.basename(skp, '.*')}#{FOLDER_SUFFIX}")
      end

      # Copies into folder and returns the destination. A file of the same name with other
      # contents is never overwritten: the copy gets " (2)", " (3)"... instead.
      def copy_into(folder, source, sha)
        FileUtils.mkdir_p(folder)
        ext = File.extname(source)
        stem = File.basename(source, ext)
        (1..99).each do |n|
          dest = File.join(folder, n == 1 ? "#{stem}#{ext}" : "#{stem} (#{n})#{ext}")
          if File.exist?(dest)
            next if File.symlink?(dest) || !File.file?(dest)
            return dest if File.size(dest) == File.size(source) && Digest::SHA256.file(dest).hexdigest == sha

            next
          end
          FileUtils.cp(source, dest)
          return dest
        end
        raise "Could not find a free file name for #{File.basename(source)} in #{folder}."
      end
    end
  end
end
