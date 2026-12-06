module Tacit
  class FormatConfig
    # BEGIN GENERATED OPTIONS TYPES
    LAYOUTS = %w[auto inline block groups table nested-table markers rows positional named].freeze
    LOCAL_SETTINGS = %w[positional positionalSeparator].freeze
    POSITIONAL_SEPARATORS = %w[auto space comma].freeze

    attr_reader :profile, :assignment_separator, :packing, :line_width, :boolean_style, :inline_lists, :inline_maps, :list_separator, :markers, :tables, :comments, :positional, :positional_separator, :inline_containers, :inline_map_separator, :schema_keyword_packing, :key_colon, :empty_collections
    # END GENERATED OPTIONS TYPES
    def self.from_schema(schema, override)
      return override unless schema.is_a?(Hash) && schema.key?("x-tacit-format")
      base = new(schema["x-tacit-format"])
      return base unless override
      merged = base.to_h.merge(override.to_h)
      %w[defaults paths].each do |section|
        if base.to_h.key?(section) && override.to_h.key?(section)
          merged[section] = base.to_h[section].merge(override.to_h[section])
        end
      end
      new(merged)
    end

    def self.local_positional(value)
      field = "nested x-tacit-format"
      settings = local_positional_object(value, field, (LOCAL_SETTINGS + ["defaults"]))
      if settings.key?("defaults")
        raise Error, "format config: nested x-tacit-format must use either direct settings or defaults" if settings.size > 1

        settings = local_positional_object(settings["defaults"], "#{field} defaults", LOCAL_SETTINGS)
      end
      result = {}
      if settings.key?("positional")
        positional = settings["positional"]
        raise Error, "format config: positional must be a boolean" unless positional == true || positional == false

        result["positionalOutput"] = positional
      end
      if settings.key?("positionalSeparator")
        separator = settings["positionalSeparator"]
        raise Error, "format config: positionalSeparator must be one of #{POSITIONAL_SEPARATORS.join(', ')}" unless POSITIONAL_SEPARATORS.include?(separator)

        result["positionalSeparator"] = separator
      end
      result
    rescue Error => error
      # Report errors after the encoder knows which data value uses the schema.
      {"localFormatError" => error.message}
    end

    def self.local_positional_object(value, field, keys)
      raise Error, "format config: #{field} must be an object" unless value.is_a?(Hash)
      if (key = value.keys.find { |name| !keys.include?(name) })
        raise Error, "format config: unknown #{field} key #{key.inspect}"
      end

      value
    end
    private_class_method :local_positional_object

    def initialize(value)
      config = object(value, "root", %w[profile defaults paths])
      @config = config
      # BEGIN GENERATED OPTION READERS
      @profile = choice(config, "profile", %w[default compact], "default")
      defaults = object(config.fetch("defaults", {}), "defaults", %w[assignmentSeparator packing lineWidth booleanStyle inlineLists inlineMaps listSeparator markers tables comments positional positionalSeparator inlineContainers inlineMapSeparator schemaKeywordPacking keyColon emptyCollections])
      @assignment_separator = choice(defaults, "assignmentSeparator", %w[auto equals], "auto")
      @packing = choice(defaults, "packing", %w[all records], "all")
      if defaults.key?("lineWidth")
        @line_width = defaults["lineWidth"]
        unless @line_width.is_a?(Integer) && @line_width.between?(1, 9007199254740991)
          raise Error, "format config: lineWidth must be a positive integer"
        end
      end
      @boolean_style = choice(defaults, "booleanStyle", %w[true-false yes-no on-off], "true-false")
      @inline_lists = boolean_option(defaults, "inlineLists")
      @inline_maps = boolean_option(defaults, "inlineMaps")
      @list_separator = choice(defaults, "listSeparator", %w[auto space comma], "auto")
      @markers = boolean_option(defaults, "markers")
      @markers = false if @markers.nil?
      @tables = boolean_option(defaults, "tables")
      @tables = false if @tables.nil?
      @comments = boolean_option(defaults, "comments")
      @comments = false if @comments.nil?
      @positional = boolean_option(defaults, "positional")
      @positional = false if @positional.nil?
      @positional_separator = choice(defaults, "positionalSeparator", %w[auto space comma], "space")
      @inline_containers = choice(defaults, "inlineContainers", %w[block bracketed], "block")
      @inline_map_separator = choice(defaults, "inlineMapSeparator", %w[equals space], "equals")
      @schema_keyword_packing = choice(defaults, "schemaKeywordPacking", %w[block inline], "block")
      @key_colon = choice(defaults, "keyColon", %w[omit prefer maps], "omit")
      @empty_collections = choice(defaults, "emptyCollections", %w[explicit implicit-when-safe], "explicit")
      # END GENERATED OPTION READERS
      @paths = object(config.fetch("paths", {}), "paths").map do |pointer, layout|
        unless pointer.is_a?(String) && (pointer.empty? || pointer.start_with?("/")) && !pointer.match?(/~(?![01])/)
          raise Error, "format config: invalid JSON Pointer #{pointer.inspect}"
        end
        raise Error, "format config: invalid layout at #{pointer.inspect}" unless LAYOUTS.include?(layout)
        segments = pointer.split("/", -1).drop(1).map { |part| part.gsub("~1", "/").gsub("~0", "~") }
        [segments, layout]
      end
    end

    def layouts_for(value)
      @paths.each_with_object({}.compare_by_identity) do |(segments, layout), result|
        node = segments.reduce(value) do |parent, segment|
          if parent.is_a?(Hash)
            parent[segment]
          elsif parent.is_a?(Array) && segment.match?(/\A(?:0|[1-9][0-9]*)\z/)
            parent[segment.to_i]
          end
        end
        result[node] = layout if node.is_a?(Hash) || (node.is_a?(Array) && !%w[positional named].include?(layout))
      end
    end

    def to_h = @config

    private

    def boolean_option(defaults, key)
      return unless defaults.key?(key)
      setting = defaults[key]
      raise Error, "format config: #{key} must be a boolean" unless setting == true || setting == false
      setting
    end

    def object(value, field, keys = nil)
      raise Error, "format config: #{field} must be an object" unless value.is_a?(Hash)
      if keys && (key = value.keys.find { |name| !keys.include?(name) })
        raise Error, "format config: unknown #{field} key #{key.inspect}"
      end
      value
    end

    def choice(record, key, choices, fallback)
      value = record.fetch(key, fallback)
      raise Error, "format config: #{key} must be one of #{choices.join(', ')}" unless choices.include?(value)
      value
    end
  end
end
