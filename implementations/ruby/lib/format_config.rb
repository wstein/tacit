module Tacit
  class FormatConfig
    LAYOUTS = %w[auto inline block groups table nested-table markers rows positional named].freeze

    attr_reader :profile, :assignment_separator, :key_colon, :empty_collections, :packing, :line_width, :schema_keyword_packing, :inline_containers, :inline_map_separator, :list_separator, :boolean_style, :positional, :positional_separator, :tables, :comments, :inline_lists, :inline_maps, :markers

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
      settings = local_positional_object(value, field, %w[positional positionalSeparator defaults])
      if settings.key?("defaults")
        raise Error, "format config: nested x-tacit-format must use either direct settings or defaults" if settings.size > 1

        settings = local_positional_object(settings["defaults"], "#{field} defaults", %w[positional positionalSeparator])
      end
      result = {}
      if settings.key?("positional")
        positional = settings["positional"]
        raise Error, "format config: positional must be a boolean" unless positional == true || positional == false

        result["positionalOutput"] = positional
      end
      if settings.key?("positionalSeparator")
        separator = settings["positionalSeparator"]
        raise Error, "format config: positionalSeparator must be one of auto, space, comma" unless %w[auto space comma].include?(separator)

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
      @profile = choice(config, "profile", %w[default compact], "default")
      defaults = object(config.fetch("defaults", {}), "defaults", %w[assignmentSeparator keyColon emptyCollections packing lineWidth schemaKeywordPacking inlineContainers inlineMapSeparator listSeparator booleanStyle positional positionalSeparator tables comments inlineLists inlineMaps markers])
      @assignment_separator = choice(defaults, "assignmentSeparator", %w[auto equals], "auto")
      @key_colon = choice(defaults, "keyColon", %w[omit prefer maps], "omit")
      @inline_containers = choice(defaults, "inlineContainers", %w[block bracketed], "block")
      @boolean_style = choice(defaults, "booleanStyle", %w[true-false yes-no on-off], "true-false")
      @positional = boolean_option(defaults, "positional") || false
      @tables = boolean_option(defaults, "tables") || false
      @comments = boolean_option(defaults, "comments") || false
      @inline_lists = boolean_option(defaults, "inlineLists")
      @inline_maps = boolean_option(defaults, "inlineMaps")
      @markers = boolean_option(defaults, "markers") || false
      @positional_separator = choice(defaults, "positionalSeparator", %w[auto space comma], "space")
      @list_separator = choice(defaults, "listSeparator", %w[auto space comma], "auto")
      @inline_map_separator = choice(defaults, "inlineMapSeparator", %w[space equals], "equals")
      @schema_keyword_packing = choice(defaults, "schemaKeywordPacking", %w[block inline], "block")
      @packing = choice(defaults, "packing", %w[all records], "all")
      if defaults.key?("lineWidth")
        @line_width = defaults["lineWidth"]
        if !@line_width.is_a?(Integer) || !@line_width.between?(1, 9_007_199_254_740_991)
          raise Error, "format config: lineWidth must be a positive integer"
        end
      end
      @empty_collections = choice(defaults, "emptyCollections", %w[explicit implicit-when-safe], "explicit")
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
