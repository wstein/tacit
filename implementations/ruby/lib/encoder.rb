# frozen_string_literal: true

module Tacit
  class Encoder
    include SchemaUtil
    include Parser

    def initialize(schema, tables: nil, markers: nil, compact: nil, format_config: nil, schema_format: false, positional: nil, registry: [], draft: nil, comments: nil, schema_ref: nil, inline_lists: nil, inline_maps: nil, list_width: nil, has_source_comments: false, strict: false)
      @schema_format = schema_format
      init_schema(schema, registry, draft, strict: strict)
      @format_config = schema_format ? FormatConfig.from_schema(schema, format_config) : format_config
      @markers = markers.nil? ? @format_config&.markers : markers
      @tables = tables.nil? ? @format_config&.tables : tables
      @positional = positional
      @compact = compact.nil? ? @format_config&.profile == "compact" : compact
      @inline_lists = inline_lists.nil? ? @format_config&.inline_lists : inline_lists
      @inline_maps = inline_maps.nil? ? @format_config&.inline_maps : inline_maps
      if !list_width.nil? && (!list_width.is_a?(Integer) || list_width < 1)
        raise Error, "list width must be a positive integer"
      end
      @list_width = list_width
      @line_width = @format_config&.line_width
      @comments = comments.nil? ? @format_config&.comments : comments
      @has_source_comments = has_source_comments
      @schema_ref = schema_ref
      @ann = true # false inside the 2nd+ item of an array: annotate the first one only
    end

    def encode(data)
      @layouts = @format_config&.layouts_for(data)
      s = resolve(@root)
      check_local_format(data, s, "") if @schema_format
      kind, x = value(data, s, 0)
      lines =
        if data.is_a?(String) && (data.match?(SCHEMA_HEADER_PREFIX) ||
                                  ((@schema_ref.nil? || schema_key_is_data?) && json?(data)))
          [JSON.generate(data)] # a root string can otherwise look like a JSON document or a schema header
        elsif kind == :inline
          # A raw string at the root could be mistaken for a key line.
          data.is_a?(String) && (container?(s) || x.start_with?("#")) && !x.start_with?('"') ? [JSON.generate(data)] : [x]
        elsif data.is_a?(String) && x.any? { |l| l.start_with?("#") }
          [JSON.generate(data)] # a root text block can't start or end with a "#" line
        elsif x.size == 1 && container?(s) &&
              (x[0].start_with?("[", "{", "(") || json?(x[0]) || !boolean_value(x[0], s).nil?)
          [checked_bracketed(data, s)]
        else
          x
        end
      head = []
      if @schema_ref && !schema_key_is_data?
        ref = @schema_ref.to_s
        key = @format_config&.key_colon == "prefer" ? "$schema:" : "$schema"
        token = ref.empty? || PROTECTED_WHITESPACE.match?(ref) || ref.match?(GeneratedSyntax::CONTROLS) || ref.start_with?('"', '#') ? JSON.generate(ref) : ref
        head << "#{key} #{token}"
      end
      preamble = head + notes(s, 0)
      body = lines.join("\n")
      if data.is_a?(Array) || data.is_a?(Hash)
        # Unmarked items or rows can together look like a different JSON value,
        # including when a Tacit header or generated notes precede the container.
        start = body.index(/[^ \t\r\n]/)
        json = Tacit.json_container_at(body, start) if start
        if json && body[json[1]..].match?(/\A[ \t\r\n]*\z/) && JSON.generate(json[0]) != JSON.generate(data)
          body = checked_bracketed(data, s)
        end
      end
      first_item = data.first if data.is_a?(Array)
      if first_item.is_a?(String) && first_item.start_with?("[", "{", "(") &&
         (body == first_item || body.start_with?(first_item + "\n"))
        body = JSON.generate(first_item) + body[first_item.length..]
      end
      ((preamble + [body]).join("\n") + "\n").gsub(/[\x00-\x08\x0b-\x1f\x7f]/) { |char| "\\u%04x" % char.ord }
    end

    private

    def pad(ind) = " " * ind

    def json?(text)
      Tacit.parse_json(text)
      true
    rescue JSON::ParserError
      false
    end

    # => [:inline, token] or [:block, lines indented at ind]
    def value(v, s, ind, pack: false, prefix_width: ind)
      positional_fields(s)
      case v
      when Hash
        raise Error, "object does not match schema type #{types(s).join('|')}" unless allows?(s, "object")
        return empty(v, s) if v.empty?
        bracketed = bracketed_value(v, s, prefix_width)
        return [:inline, bracketed] if bracketed
        [:block, object_lines(v, s, ind, pack: pack)]
      when Array
        raise Error, "array does not match schema type #{types(s).join('|')}" unless allows?(s, "array")
        return empty(v, s) if v.empty?
        bracketed = bracketed_value(v, s, prefix_width)
        return [:inline, bracketed] if bracketed
        lines = (!allows?(s, "object") && plain_array_lines(v, s, ind)) || marker_lines(v, s, ind)
        [:block, lines]
      when String
        if allows?(s, "string") && !container?(s) && block_string?(v)
          [:block, v.split("\n", -1).map { |l| l.empty? ? "" : pad(ind) + l }]
        else
          [:inline, scalar(v, s)]
        end
      else
        [:inline, scalar(v, s)]
      end
    end

    def check_local_format(value, schema, path)
      if (error = schema["localFormatError"])
        raise Error, "#{error} at data JSON Pointer #{JSON.generate(path)}"
      end
      case value
      when Hash
        value.each do |key, child|
          segment = key.to_s.gsub("~", "~0").gsub("/", "~1")
          check_local_format(child, prop_schema(schema, key), "#{path}/#{segment}")
        end
      when Array
        return if value.empty?

        item = item_schema(schema)
        value.each_with_index { |child, index| check_local_format(child, item, "#{path}/#{index}") }
      end
    end

    def bracketed(value)
      Bracketed.dump(value, @format_config&.list_separator == "comma")
    end

    def checked_bracketed(value, schema)
      if (mismatch = type_mismatch(value, schema))
        child, effective, path = mismatch
        raise Error, "value #{JSON.generate(child)} at #{path} does not match schema type #{types(effective).join('|')}"
      end
      bracketed(value)
    end

    def bracketed_value(value, schema, indent)
      return unless @format_config&.inline_containers == "bracketed" && !@comments && !@has_source_comments
      text = bracketed(value)
      text if text.length + indent <= (@format_config.line_width || 100) && can_bracket?(value, schema) && !type_mismatch(value, schema)
    end

    def layout_for(value)
      layout = @layouts&.[](value)
      %w[positional named].include?(layout) ? "block" : layout
    end

    def can_bracket?(value, schema, keyed: false)
      return true unless value.is_a?(Hash) || value.is_a?(Array)
      layout = layout_for(value)
      return false if layout && !%w[auto inline].include?(layout)

      if value.is_a?(Hash)
        if keyed && @schema_format && (schema.key?("positionalOutput") || schema.key?("positionalSeparator")) &&
           positional_enabled?(value, schema) && positional_fields(schema)
          return false
        end
        value.all? { |key, child| can_bracket?(child, prop_schema(schema, key.to_s), keyed: true) }
      else
        item = item_schema(schema)
        value.all? { |child| can_bracket?(child, item) }
      end
    end

    def empty(v, s)
      t = v.is_a?(Hash) ? "object" : "array"
      explicit = @format_config ? @format_config.empty_collections == "explicit" : @compact
      !explicit && empty_type(s) == t ? [:block, []] : [:inline, JSON.generate(v)]
    end

    # ---- annotations (comments: true)
    def notes(s, ind)
      return [] unless @comments && @ann
      text = [s["title"], s["description"]].compact.map { |t| t.gsub(/\r\n?/, "\n").strip }.reject(&:empty?)
      text.flat_map { |t| t.split("\n") }.map { |l| l.rstrip.empty? ? pad(ind) + "#" : "#{pad(ind)}# #{l.rstrip}" }
    end

    def column_notes(keys, is, ind)
      return [] unless @comments && @ann
      keys.filter_map do |k|
        ps = prop_schema(is, k.to_s)
        text = [ps["title"], ps["description"]].compact.map { |t| t.gsub(/\s+/, " ").strip }.reject(&:empty?)
        "#{pad(ind)}# #{k}: #{text.join(' - ')}" unless text.empty?
      end
    end

    def quietly(off)
      old = @ann
      @ann &&= !off
      yield
    ensure
      @ann = old
    end

    def enum_words(value)
      return unless value.is_a?(Array) && !value.empty? && value.all? { |item| scalar?(item) } && layout_for(value) != "block"
      value.map do |item|
        item.is_a?(String) && !simple_list_word?(item) ? JSON.generate(item) : scalar(item, {})
      end.join(" ")
    end

    def schema_type_words(value)
      return unless value.is_a?(Array) && value.size > 1 && value.all? { |type| ALL_TYPES.include?(type) }
      value.map { |type| type == "null" ? JSON.generate(type) : type }.join(" ")
    end

    def fits?(line)
      !@line_width || line.length <= @line_width
    end

    def object_lines(obj, s, ind, pack: false, skip: 0)
      output = []
      pending = []
      flush = lambda do
        if pending.length == 1
          output << pending.first.last
        elsif pending.length > 1
          output << pad(ind) + pending.map(&:first).join(" ")
        end
        pending.clear
      end
      obj.each_with_index do |(k, v), i|
        next if i < skip
        ps = prop_schema(s, k.to_s)
        note = notes(ps, ind)
        tok = key_token(k)
        # a data key "$schema" in column 0 would read as the header line
        tok = JSON.generate(k.to_s) if ind.zero? && k.to_s == "$schema" && !schema_key_is_data?
        # a first key could end up after "- ": keep it from reading as a value
        tok = JSON.generate(k.to_s) if i == skip && literal_for?(tok, s)
        colon = case @format_config&.key_colon
                when "prefer" then k.to_s == "$schema" ? "" : ":"
                when "maps" then map_key?(s, k.to_s) ? ":" : ""
                else ""
                end
        head = pad(ind) + tok + colon
        if @compact && layout_for(v) != "block"
          case ps["x-tacit-schema-syntax"]
          when "subschema"
            if v.is_a?(Hash) && v.keys.first == "type"
              type = v["type"]
              words = schema_type_words(type) unless layout_for(type) == "block"
              suffix = ALL_TYPES.include?(type) ? type : words
              if suffix && fits?("#{head} #{suffix}")
                flush.call
                named = schema_assignments(v, ps) if @format_config&.schema_keyword_packing == "inline"
                line = "#{head} #{suffix}"
                output.concat(note)
                if named && !named.empty? && (!@line_width || "#{line} #{named}".length <= @line_width)
                  output << "#{line} #{named}"
                else
                  output << line
                  output.concat(object_lines(v, ps, ind + INDENT, skip: 1))
                end
                next
              end
            end
            if v.is_a?(Hash) && v.keys.first == "enum" && (words = enum_words(v["enum"])) && fits?("#{head} enum #{words}")
              flush.call
              output.concat(note) << "#{head} enum #{words}"
              output.concat(object_lines(v, ps, ind + INDENT, skip: 1))
              next
            end
          when "enum"
            if (words = enum_words(v)) && fits?("#{head} #{words}")
              flush.call
              output.concat(note) << "#{head} #{words}"
              next
            end
          when "type"
            if (words = schema_type_words(v)) && fits?("#{head} #{words}")
              flush.call
              output.concat(note) << "#{head} #{words}"
              next
            end
          end
        end
        if v.is_a?(Hash) && (positional = positional_lines(v, ps, head, ind))
          flush.call
          output.concat(note).concat(positional)
          next
        end
        compact_value = simple_list(v, ps, head) || simple_map(v, ps, head)
        kind, x = compact_value ? [:inline, compact_value] : value(v, ps, ind + INDENT, prefix_width: head.length + 1)
        lines = if kind == :inline
                  token = v.is_a?(String) && x == v && open_json_token?(v) ? JSON.generate(v) : x
                  ["#{head} #{token}"]
                elsif v.is_a?(Hash) && layout_for(v) != "block"
                  object_member_lines(head, x, ind)
                else
                  [head, *x]
                end
        can_pack = layout_for(obj) != "block" && (@format_config&.packing != "records" || pack) &&
                   (@compact || (pack && @inline_maps)) && kind == :inline && note.empty? &&
                   k.is_a?(String) && bare_assignment_key?(k) && !(ind.zero? && k == "$schema")
        assignment = can_pack ? map_token(v, ps) : nil
        if assignment
          pair = "#{k}=#{assignment}"
          flush.call if @line_width && !pending.empty? && !fits?(pad(ind) + (pending.map(&:first) + [pair]).join(" "))
          pending << [pair, lines.first]
        else
          flush.call
          output.concat(note).concat(lines)
        end
      end
      flush.call
      output
    end

    # A key that the schema does not declare under "properties": a name taken
    # from patternProperties or additionalProperties, or from an untyped map.
    def map_key?(schema, key)
      !(schema["properties"].is_a?(Hash) && schema["properties"].key?(key)) && !(key == "$schema")
    end

    def schema_assignments(value, schema)
      value.drop(1).map do |key, child|
        property = prop_schema(schema, key)
        return unless bare_assignment_key?(key) && notes(property, 0).empty?
        token = map_token(child, property)
        return unless token
        "#{key}=#{token}"
      end.join(" ")
    end

    def positional_enabled?(value, schema)
      layout = @layouts&.[](value)
      return false if %w[named block].include?(layout)
      return @positional unless @positional.nil?
      return true if layout == "positional"
      return schema["positionalOutput"] if @schema_format && schema.key?("positionalOutput")
      @format_config&.positional
    end

    def positional_lines(value, schema, head, indent)
      return unless positional_enabled?(value, schema)
      fields = positional_fields(schema)
      return unless fields && value.keys.take(fields.length) == fields
      values = fields.map { |key| value[key] }
      tokens = []
      comma_tokens = []
      fields.each_with_index do |key, index|
        property = prop_schema(schema, key)
        child = values[index]
        return unless scalar?(child) && notes(property, 0).empty?
        token = scalar(child, property)
        quote_space = !simple_list_word?(token) || token.include?("=") || token.end_with?(",") || open_json_token?(token) ||
          (index.zero? && schema["properties"].key?(bare_map_key(token)))
        quote_comma = !comma_list_word?(token) || token.include?("=") || open_json_token?(token) ||
          (index.zero? && schema["properties"].key?(bare_map_key((token + ",").partition(" ").first)))
        tokens << (child.is_a?(String) && quote_space ? JSON.generate(child) : token)
        comma_tokens << (child.is_a?(String) && quote_comma ? JSON.generate(child) : token)
      end
      local_separator = schema["positionalSeparator"] if @schema_format
      separator = local_separator || @format_config&.positional_separator || "space"
      auto_comma = separator == "auto" && values.each_with_index.any? do |child, index|
        child.is_a?(String) && child.include?(" ") && comma_tokens[index] == child && tokens[index] != child
      end
      auto_comma &&= values.none? { |child| child.is_a?(String) && child.include?(", ") }
      comma_prefix = comma_tokens.join(", ")
      comma_header = head + " " + comma_prefix
      use_comma = fields.length > 1 && (separator == "comma" || auto_comma) &&
        !schema["properties"].key?(bare_map_key(comma_prefix.partition(" ").first)) && fits?(comma_header)
      prefix = use_comma ? comma_prefix : tokens.join(" ")
      header = head + " " + prefix
      return if schema["properties"].key?(bare_map_key(prefix.partition(" ").first)) ||
                QUOTED_JSON_STRING.match?(prefix) || !fits?(header)
      [header, *object_lines(value, schema, indent + INDENT, skip: fields.length)]
    end

    def object_member_lines(head, block, indent)
      if @compact && @inline_maps != false && block.length > 1
        first = block.first[(indent + INDENT)..]
        return ["#{head} #{first}", *block.drop(1)] if first && assignment_pairs(first, 2) && fits?("#{head} #{first}")
      end
      [head, *block]
    end

    def simple_list(value, schema, head)
      return unless value.is_a?(Array) && simple_list_schema?(schema) &&
                    !value.empty? && value.all? { |item| scalar?(item) }
      layout = layout_for(value)
      return if layout == "block" || !(layout == "inline" || (@inline_lists.nil? ? @compact : @inline_lists))
      item = item_schema(schema)
      return if container?(item)
      tokens = value.map { |child| scalar(child, item) }
      separator = @format_config&.list_separator || "auto"
      saves_quotes = value.each_with_index.any? do |child, index|
        child.is_a?(String) && child.include?(" ") && tokens[index] == child && comma_list_word?(child) && !open_json_token?(child)
      end
      use_comma = tokens.size > 1 && (separator == "comma" || (separator == "auto" &&
        saves_quotes && value.none? { |child| child.is_a?(String) && child.include?(", ") }))
      fits = ->(text) { fits?("#{head} #{text}") && (!@list_width || Tacit.width("#{head} #{text}") <= @list_width) }
      if use_comma
        comma = tokens.each_with_index.map do |token, index|
          child = value[index]
          child.is_a?(String) && (!comma_list_word?(token) || open_json_token?(token)) ? JSON.generate(child) : token
        end.join(", ")
        return comma if fits.call(comma)
      end
      words = tokens.each_with_index.map do |token, index|
        child = value[index]
        child.is_a?(String) && (!simple_list_word?(token) || token.start_with?(",") || token.end_with?(",") || open_json_token?(token)) ? JSON.generate(child) : token
      end
      text = words.join(" ")
      return unless fits.call(text)
      text if (words.length > 1 || !text.start_with?('"')) && !literal_for?(text, schema)
    end

    def simple_map(value, schema, head)
      return unless value.is_a?(Hash) && allows?(schema, "object") && !value.empty?
      layout = layout_for(value)
      return if layout == "block" || !(layout == "inline" || (@inline_maps.nil? ? @compact : @inline_maps))
      return if @format_config&.packing == "records" && layout != "inline" && !@inline_maps
      return unless value.keys.all?(String)
      separator = @format_config&.assignment_separator
      positional_overlap = positional_fields(schema) && !schema["properties"].key?(value.keys.first)
      explicit = separator == "equals" || (separator.nil? && @compact) || positional_overlap || !compact?(schema) ||
                 value.keys.any? do |key|
                   !bare_assignment_key?(key) || (schema["x-tacit-schema-syntax"] == "subschema" && !schema.fetch("properties", {}).key?(key))
                 end
      return if !compact?(schema) && value.size < 2
      words = []
      value.each do |key, child|
        property = prop_schema(schema, key)
        return unless notes(property, 0).empty?
        token = map_token(child, property)
        return unless token
        name = bare_assignment_key?(key) ? key : JSON.generate(key)
        token = JSON.generate(child) if !explicit && child.is_a?(String) && token.include?("=") && !token.start_with?('"')
        words << (explicit ? "#{name}=#{token}" : "#{name} #{token}")
      end
      text = words.join(" ")
      text if fits?("#{head} #{text}")
    end

    def map_token(child, property)
      return unless scalar?(child)
      token = scalar(child, property)
      child.is_a?(String) && (!simple_list_word?(token) || open_json_token?(token)) ? JSON.generate(child) : token
    end

    def marker_lines(arr, s, ind)
      is = item_schema(s)
      arr.each_with_index.flat_map do |v, i|
        next ["#{pad(ind)}- {}"] if v.is_a?(Hash) && v.empty?

        if @compact && is["x-tacit-schema-syntax"] == "subschema" && v.is_a?(Hash) && v.size == 1 && layout_for(v) != "block"
          ref = v["$ref"]
          if ref.is_a?(String) && !ref.start_with?("#") && simple_list_word?(ref) && schema_ref_word?(ref) && !ref.end_with?(":") &&
             !assignment_pairs(ref, 1) && quietly(i.positive?) { notes(prop_schema(is, "$ref"), ind + INDENT).empty? }
            next ["#{pad(ind)}- #{ref}"]
          end
        end
        kind, x = quietly(i.positive?) { value(v, is, ind + INDENT, pack: true) }
        if kind == :inline
          ["#{pad(ind)}- #{x}"]
        elsif v.is_a?(Hash) && !v.empty? && compact?(is)
          # first member moves onto the marker line: "- key value" (comments stay above it)
          j = x.index { |l| !l.lstrip.start_with?("#") }
          [*x[0...j], pad(ind) + "- " + x[j][(ind + INDENT)..], *x[(j + 1)..]]
        else
          ["#{pad(ind)}-", *x]
        end
      end
    end

    # Unmarked arrays, used when the item schema has a single clear shape.
    # Returns nil if that isn't possible (caller falls back to markers).
    def plain_array_lines(arr, s, ind)
      is = item_schema(s)
      if only?(is, "object")
        return nil unless arr.all? { |o| o.is_a?(Hash) && !o.empty? }
        layout = layout_for(arr)
        use_table = (%w[table nested-table].include?(layout) || (!%w[groups markers block].include?(layout) && @tables)) &&
          arr.none? { |row| %w[named positional].include?(@layouts&.[](row)) }
        if use_table
          if layout != "nested-table" && tableable?(arr, ind)
            table = table_lines(arr, is, ind)
            return table if table.all? { |line| fits?(line) }
          end
          unless [nil, "auto"].include?(layout) && @markers
            nested = nested_table_lines(arr, is, ind)
            return nested if nested&.all? { |line| fits?(line) }
          end
        end
        return nil if layout == "markers" || (!%w[groups table nested-table block].include?(layout) && @markers)
        groups = arr.each_with_index.map do |o, i|
          lines = quietly(i.positive?) { object_lines(o, is, ind, pack: true) }
          if lines.length > 1 && assignment_pairs(lines.first[ind..], 1)
            continued = [lines.first, *lines.drop(1).map { |line| line.empty? ? line : pad(INDENT) + line }]
            continued.all? { |line| fits?(line) } ? continued : lines
          else
            lines
          end
        end
        separated(groups)
      elsif only?(is, "array")
        # Arrays of scalar arrays: one row per inner array (cells as in tables).
        # Deeper nesting uses "- " markers for the outer levels, rows innermost.
        iis = item_schema(is)
        return nil if container?(iis)
        return nil unless arr.all? { |a| a.is_a?(Array) && !a.empty? && a.all? { |v| scalar?(v) } }
        cells = arr.map { |a| a.map { |v| scalar(v, iis, cell: true) } }
        if ind.zero? && cells.first.join("  ").match?(SCHEMA_HEADER_PREFIX)
          cells.first[0] = JSON.generate(arr.first.first)
        end
        rows = row_lines(cells, ind)
        rows if rows.all? { |line| fits?(line) }
      elsif arr.all? { |v| scalar?(v) }
        words = arr.map { |v| scalar(v, is, line_start: true) }
        words[0] = JSON.generate(arr.first) if ind.zero? && words.first.match?(SCHEMA_HEADER_PREFIX)
        return wrapped_list(words, ind) if @list_width && wrap_list?(is) && words.all? { |word| simple_list_word?(word) }
        words.map { |word| pad(ind) + word }
      end
    end

    def wrapped_list(words, ind)
      lines = []
      line = +""
      used = ind
      words.each do |word|
        size = Tacit.width(word)
        if !line.empty? && used + 1 + size > @list_width
          lines << pad(ind) + line
          line = +""
          used = ind
        end
        unless line.empty?
          line << " "
          used += 1
        end
        line << word
        used += size
      end
      lines << pad(ind) + line unless line.empty?
      lines
    end

    def separated(groups) = groups.each_with_index.flat_map { |g, i| (i.zero? ? [] : [""]) + g }

    # ---- variant B: tables
    def tableable?(arr, ind)
      keys = arr.first.keys
      keys.size >= 2 &&
        keys.all? { |k| key_token(k) == k.to_s } &&
        !(ind.zero? && keys.include?("$schema") && !schema_key_is_data?) &&
        arr.all? { |o| o.keys == keys && o.values.all? { |v| scalar?(v) } }
    end

    def table_lines(arr, is, ind)
      keys = arr.first.keys
      rows = arr.map { |o| keys.map { |k| scalar(o[k], prop_schema(is, k.to_s), cell: true) } }
      column_notes(keys, is, ind) + row_lines([keys.map(&:to_s), *rows], ind)
    end

    def nested_table_lines(arr, schema, ind)
      prefixes = arr.map do |row|
        row.take_while do |key, value|
          scalar?(value) && key_token(key) == key &&
            !(ind.zero? && key == "$schema" && !schema_key_is_data?)
        end.map(&:first)
      end
      keys = prefixes.max_by(&:length)
      return unless keys.size >= 2 && !assignment_pairs(keys.join("  "), 2)
      return unless prefixes.all? { |prefix| !prefix.empty? && prefix == keys.take(prefix.size) }
      return unless arr.each_with_index.any? { |row, i| row.size > prefixes[i].size }

      tokens = arr.each_with_index.map do |row, i|
        prefixes[i].map do |key|
          value = row[key]
          if value.is_a?(String) && !simple_list_word?(value)
            JSON.generate(value)
          else
            scalar(value, prop_schema(schema, key), cell: true)
          end
        end
      end
      header, *rows = row_lines([keys, *tokens], ind)
      groups = arr.each_with_index.map do |row, i|
        [rows[i], *quietly(i.positive?) { object_lines(row, schema, ind + INDENT, skip: prefixes[i].size) }]
      end
      column_notes(keys, schema, ind) + [header] + separated(groups)
    end

    # Cells separated by 2+ spaces, columns aligned by display width.
    def row_lines(rows, ind)
      widths = Array.new(rows.map(&:size).max) { |c| rows.map { |r| Tacit.width(r[c].to_s) }.max }
      rows.map do |r|
        pad(ind) + r.each_with_index.map { |c, i| c + " " * (widths[i] - Tacit.width(c)) }.join("  ").rstrip
      end
    end

    # ---- scalars
    def scalar(v, s, cell: false, line_start: cell)
      unless v.is_a?(String) || scalar_allowed?(v, s)
        raise Error, "value #{v.inspect} does not match schema type #{types(s).join('|')}"
      end

      case v
      when nil then "null"
      when true, false
        unless allows?(s, "string")
          return v ? "yes" : "no" if @format_config&.boolean_style == "yes-no"
          return v ? "on" : "off" if @format_config&.boolean_style == "on-off"
        end
        v.to_s
      when Numeric then JSON.generate(v)
      when String then needs_quote?(v, s, cell, line_start) ? JSON.generate(v) : v
      else raise Error, "unsupported value #{v.inspect}"
      end
    end

    def scalar_allowed?(v, s)
      case v
      when nil then allows?(s, "null")
      when true, false then allows?(s, "boolean")
      when Integer then allows?(s, "integer")
      when JsonNumber then allows?(s, "number") || (allows?(s, "integer") && v.integral?)
      when Float then allows?(s, "number") || (allows?(s, "integer") && v.finite? && v == v.to_i)
      end
    end

    def open_json_token?(text)
      text.scan(/(?:\A|[ =])([\[{(])/) do
        start = Regexp.last_match.begin(1)
        boundary = text[start] == "(" ? Bracketed.boundary(text, start) : Tacit.json_container_at(text, start)
        return true unless boundary
      end
      false
    end

    def needs_quote?(str, s, cell, line_start = cell)
      return true unless allows?(s, "string")
      return true if str.empty? || edge_whitespace?(str) || str.start_with?('"', "=") || marker?(str)
      return true if str.match?(GeneratedSyntax::CONTROLS) # newlines, tabs, control chars
      return true if cell && (str.include?(@compact ? " " : "  ") || str.match?(/(?:\A|[ =])[\[{(]/))
      return true if str.start_with?("#") || str.include?(" #")
      return true if str == "null" && allows?(s, "null")
      return true unless boolean_value(str, s).nil?
      return true if str.match?(NUM) && allows?(s, "integer")
      return true if str.start_with?("[", "{", "(") && container?(s)
      return true if allows?(s, "object") && assignment_pairs(str, 2)
      false
    end

    # Multi-line strings become an indented text block when that round-trips safely.
    def block_string?(str)
      str.include?("\n") && !edge_whitespace?(str) && !str.include?("\r") &&
        !str.lines.last.start_with?("#") && # a trailing "#" line would read as a comment
        str.split("\n").none? { |l| l.match?(/[ \t]\z/) || l.match?(/[\x00-\x08\x0b-\x1f\x7f]/) }
    end

    def key_token(k)
      k = k.to_s
      quote = k.empty? || (PROTECTED_WHITESPACE.match?(k) || k.match?(GeneratedSyntax::CONTROLS)) || k.start_with?('"', "#", "[", "{", "(") || k == "-" ||
              k.include?("=") || (k.length > 1 && k.end_with?(":")) # "a:" would read as key "a" with the optional colon
      quote ? JSON.generate(k) : k
    end
  end
end
