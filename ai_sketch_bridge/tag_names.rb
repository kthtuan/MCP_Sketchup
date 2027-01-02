module AISketchBridge
  # Two ways to write the same tags. The plugin works with the hyphen names of the US National CAD Standard (A-DOOR).
  # Many SketchUp templates write them with a dot (A. DOOR, 3. LEVEL 1, !grid, #proxy). setup_tags with naming turns
  # the tags of a model from one way into the other. Only the names change: parts, scenes, colours and folders stay.
  # The tools ask by the hyphen name and find either: tag_key, tag_layer and tag_layer! at the end of this file.
  module TagNames
    %i[PAIRS BACK READ KEEP KEY SET DEFAULT DOT_NAME COUNTED].each { |c| remove_const(c) if const_defined?(c, false) }
    PAIRS = {
      'ANNO-GRID' => '!grid', 'ANNO-DIMS' => '!dimension', 'ANNO-TEXT' => '!annotation', 'ANNO-LABEL' => '!label', 'ANNO-SYMBOL' => '!symbol', 'ANNO-SPACE' => '!space', 'ANNO-ZONE' => '!zone',
      'ANNO-2D' => '#2d_graphic', 'ANNO-ZONE-SPATIAL' => '!spatial_zone', 'GEOM-PROXY' => '#proxy', 'GEOM-VOID' => '#void', 'GEOM-HIGHPOLY' => '#highpoly', 'GEOM-LOWPOLY' => '#lowpoly', 'GEOM-3D' => '#3d_object', 'A-OPENING' => '#opening',
      'PHASE-EXISTING' => '@EXISTING', 'PHASE-DEMOLISH' => '@DEMOLITION', 'REF-CAD' => 'Reference: CAD', 'REF-IMAGE' => 'Reference: IMAGE',
      'SITE' => '1. SITE', 'SITE-BOUNDARY' => '1. BOUNDARY PROPERTY', 'SITE-SETBACK' => '1. BOUNDARY SETBACK', 'BLDG' => '2. BUILDING',
      'SITE-LANDSCAPE' => 'L. SOFTSCAPE', 'SITE-HARDSCAPE' => 'L. HARDSCAPE', 'CTX-TERRAIN' => 'L. TOPOGRAPHY', 'CTX-WATER' => 'L. WATER FEATURE', 'CTX-VEGETATION' => 'L. TREE', 'CTX-PEOPLE' => 'C. HUMAN', 'CTX-WATERWAY' => 'C. WATER',
      'A-WALL-CURTAIN' => 'A. CURTAIN WALL', 'A-FINISH-FLOOR' => 'A. COVERING FLOOR', 'A-FINISH-WALL' => 'A. COVERING WALL', 'A-FINISH-CEILING' => 'A. COVERING CEILING',
      'A-FINISH-SKIRTING' => 'A. COVERING SKIRTING', 'A-FINISH-ROOF' => 'A. COVERING ROOF', 'A-ELEVATOR' => 'Q. TRANSPORT ELEMENT',
      'I-FURNITURE' => 'Q. FURNITURE', 'I-FURNITURE-ELEMENT' => 'Q. FURNITURE ELEMENT', 'I-SANITARY' => 'Q. SANITARY', 'I-APPLIANCE' => 'Q. ELECTRIC APPLIANCE', 'I-LIGHTING' => 'E. LIGHT FIXTURE',
      'S-REBAR' => 'S. REINFORCING BAR', 'S-REBAR-MESH' => 'S. REINFORCING MESH', 'M-DUCT' => 'M. DUCT SEGMENT', 'M-EQUIPMENT' => 'Q. UNITARY EQUIPMENT',
      'P-PIPE' => 'P. PIPE SEGMENT', 'P-DRAIN' => 'P. WASTE TERMINAL', 'E-CABLE' => 'E. CABLE SEGMENT', 'E-OUTLET' => 'Q. OUTLET', 'F-SPRINKLER' => 'F. FIRE SUPPRESSION'
    }.freeze
    BACK = PAIRS.invert.freeze
    # Further dot names met in templates, read but never written.
    READ = { '2. SITE' => 'SITE', '1. SITE ELEMENT' => 'SITE', '1. BOUNDARY' => 'SITE-BOUNDARY' }.freeze
    # Tags the tools look up by name for their own use.
    KEEP = /\A(?:A-SEAM|A-SECTION.*|I-SYMBOL-2D|I-BODY-3D)\z/.freeze
    KEY = 'hyphen_name'.freeze
    # How a file without tags of its own is written: 'hyphen' or 'dot'.
    DEFAULT = 'hyphen'.freeze
    DOT_NAME = /\A(?:[A-Z]\. |[1-3]\. |[!#@]|Reference: )/.freeze
    # Numbers are no sign of a storey in a company file: only these are read as one. The rest has the note of KEY.
    COUNTED = /\A(?:1\. (?:SITE|BOUNDARY)|2\. (?:SITE|BUILDING)|3\. (?:LEVEL \d|BASEMENT \d))/.freeze
    SET = /\A(?:ANNO|LVL|MAT|CTX|SITE|BLDG|[AISMEPFQL])-[A-Z0-9]/.freeze

    class << self
      def dotted(name)
        return PAIRS[name] if PAIRS[name]
        return name if name.match?(KEEP)

        case name
        when /\ALVL-(\d\d)\z/ then "3. LEVEL #{Regexp.last_match(1).to_i}"
        when /\ALVL-B(\d+)\z/ then "3. BASEMENT #{Regexp.last_match(1)}"
        when /\ALVL-(.+)\z/ then "3. #{Regexp.last_match(1)}"
        when /\ABLDG-(.+)\z/ then "2. BUILDING #{Regexp.last_match(1)}"
        when /\ASITE-(.+)\z/ then "1. #{Regexp.last_match(1).tr('-', ' ')}"
        when /\ACTX-(.+)\z/ then "C. #{Regexp.last_match(1).tr('-', ' ')}"
        when /\APHASE-(.+)\z/ then "@#{Regexp.last_match(1)}"
        when /\A([ACEFILMPQST])-([A-Z].*)\z/ then "#{Regexp.last_match(1)}. #{Regexp.last_match(2).tr('-', ' ')}"
        else name
        end
      end

      def hyphen(name)
        return BACK[name] || READ[name] if BACK[name] || READ[name]

        case name
        when /\A3\. LEVEL (\d+)\z/ then format('LVL-%02d', Regexp.last_match(1).to_i)
        when /\A3\. BASEMENT (\d+)\z/ then "LVL-B#{Regexp.last_match(1)}"
        when /\A3\. (.+)\z/ then "LVL-#{Regexp.last_match(1)}"
        when /\A2\. BUILDING (.+)\z/ then "BLDG-#{Regexp.last_match(1)}"
        when /\A1\. (.+)\z/ then "SITE-#{Regexp.last_match(1).tr(' ', '-')}"
        when /\A@([A-Z][A-Z ]*)\z/ then "PHASE-#{Regexp.last_match(1)}"
        when /\AC\. (.+)\z/ then "CTX-#{Regexp.last_match(1).tr(' ', '-')}"
        when /\A([AEFILMPQST])\. ([A-Z].*)\z/ then "#{Regexp.last_match(1)}-#{Regexp.last_match(2).tr(' ', '-')}"
        else name
        end
      end

      # Tags of the tools keep their hyphen in a file with dot names, so the larger part decides.
      def dotted?(names)
        dots = names.count { |n| n.match?(/\A(?:[A-Z]|[1-3])\. [A-Z]/) }
        dots >= 3 && dots > names.count { |n| n.match?(SET) && dotted(n) != n }
      end

      # How the tags of a model are written, from their names.
      def standard(names)
        return 'none' if names.empty?
        return 'ifc_dot' if dotted?(names)
        return 'ifc_bim' if names.count { |n| n.match?(SET) } >= 3

        names.any? { |n| n.match?(/\A[A-Z]-[A-Z]{3,}/) } ? 'discipline_codes' : 'custom'
      end

      # The hyphen name of a tag, however the file writes it. Names of no set come back as they are.
      def key(layer)
        name = layer.name.to_s
        return name unless name.match?(DOT_NAME)

        first = layer.get_attribute(TAG_DICTIONARY, KEY)
        return first if first && dotted(first) == name

        name.match?(/\A[1-3]/) && !name.match?(COUNTED) ? name : hyphen(name)
      end

      def file_dotted?(layers)
        names = layers.map { |l| l.name.to_s } - %w[Layer0 Untagged]
        dotted?(names) || (DEFAULT == 'dot' && standard(names) == 'none')
      end

      # The tag of this name in either writing. Where a file has both, the one written as the rest of the file.
      def find(layers, name)
        plain = name.match?(DOT_NAME) ? hyphen(name) : name
        found = [name, plain, dotted(plain), *READ.keys.select { |k| READ[k] == plain }].uniq.filter_map { |n| layers[n] }
        return found.first if found.size < 2

        found.find { |l| l.name.match?(DOT_NAME) == file_dotted?(layers) } || found.first
      end

      def find_or_add(layers, name)
        tag = find(layers, name)
        return tag if tag
        return layers.add(name) if dotted(name) == name || !file_dotted?(layers)

        layers.add(dotted(name)).tap { |l| l.set_attribute(TAG_DICTIONARY, KEY, name) }
      end

      def naming(value)
        text = value.to_s.strip.downcase
        raise ArgumentError, 'naming must be "hyphen" (A-DOOR) or "dot" (A. DOOR).' unless %w[hyphen dot].include?(text)

        text
      end

      # Writes the tags of a model the way asked for. A name that is already taken stays as it is and is listed: two tags are never joined.
      def rename(layers, naming)
        report = { 'renamed' => 0, 'kept_name_taken' => [] }
        # A single dot name in a file with hyphens is the file's own: it is noted, so that the way back leaves it alone.
        own = naming == 'dot' && !dotted?(layers.map { |l| l.name.to_s })
        layers.to_a.each do |tag|
          next if tag == layers[0]

          old = tag.name.to_s
          first = tag.get_attribute(TAG_DICTIONARY, KEY)
          new = naming == 'dot' ? dotted(old) : (first && dotted(first) == old ? first : hyphen(old))
          if new == old
            tag.set_attribute(TAG_DICTIONARY, KEY, old) if own && hyphen(old) != old
            next
          end

          if layers[new]
            report['kept_name_taken'] << "#{old} (#{new})"
          else
            tag.set_attribute(TAG_DICTIONARY, KEY, old) if naming == 'dot'
            tag.name = new
            report['renamed'] += 1
          end
        end
        report.reject { |_, v| v == [] }
      end
    end
  end

  def self.tag_key(layer) = layer && TagNames.key(layer)
  def self.tag_layer(model, name) = name && TagNames.find(model.layers, name)
  def self.tag_layer!(model, name) = TagNames.find_or_add(model.layers, name)
end
