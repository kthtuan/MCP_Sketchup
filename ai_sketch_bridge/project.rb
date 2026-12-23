require 'json'
require 'digest'
require 'fileutils'
require 'time'

# Project record kept inside the .skp: save_project stores a JSON object written by the AI
# (the plugin does not read or check what is in it) together with the reference images the
# user chose; read_project gives it back in a later chat, with any AI client.
module AISketchBridge
  module Project
    DICT = 'ai_sketch_bridge_project' unless defined?(DICT)
    MAX_RECORD_BYTES = 64 * 1024 unless defined?(MAX_RECORD_BYTES)
    MAX_IMAGES = 8 unless defined?(MAX_IMAGES)
    MAX_IMAGE_BYTES = 50 * 1024 * 1024 unless defined?(MAX_IMAGE_BYTES)
    IMAGE_EXTS = %w[.png .jpg .jpeg .webp .pdf].freeze unless defined?(IMAGE_EXTS)
    FOLDER_SUFFIX = '_AI_Sketch_Bridge' unless defined?(FOLDER_SUFFIX)

    class << self
      def read(model)
        raw = model.get_attribute(DICT, 'record')
        return { 'record' => nil, 'revision' => 0, 'saved_at' => nil, 'images' => [] } unless raw.is_a?(String) && !raw.empty?

        record = begin
          JSON.parse(raw)
        rescue JSON::ParserError
          raise 'The project record in this model is damaged and cannot be read.'
        end
        {
          'record' => record,
          'revision' => current_revision(model),
          'saved_at' => model.get_attribute(DICT, 'saved_at'),
          'images' => stored_images(model).map { |img| image_status(img) }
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
        result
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
