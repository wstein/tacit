# frozen_string_literal: true

# Tacit spike: schema-driven, indentation-based, low-punctuation JSON replacement
# (punctuation only where the text would otherwise be ambiguous).
#
#   Variant A: "key value" lines, indentation for nesting, blank line between
#              items of typed arrays of objects/arrays.
#   Variant B: like A, but flat arrays of objects are written as tables
#              (columns separated by 2+ spaces).
#
# The schema decides how a token is read. Where the schema allows several
# types (union) or none (untyped), the *shape* decides:
#   value on the key line  -> scalar (or bracketed Tacit)
#   indented block         -> object, or array if its lines start with "- ",
#                             or a text block if only strings are allowed
#
# The punctuation that remains:
#   null            only where the schema allows null
#   "..."           JSON string, only for strings that cannot be written raw
#   - item          list marker, only where an array can't be told from an object
#   [..] / {..}     bracketed Tacit for rare edge cases
require "json"
require "uri"
require_relative "format_config"
require_relative "generated_syntax"
require_relative "format_comments"
require_relative "display_width"

module Tacit
  class Error < StandardError
    def kind = "syntax"
  end
  class TabError < Error
    attr_reader :column

    def initialize(line, column)
      @column = column
      super("line #{line}: Tab is not allowed here. Use a space. Column #{column}.")
    end
  end

  class ControlError < Error
    attr_reader :column

    def initialize(line, column, codepoint, literal:)
      @column = column
      hex = "%04X" % codepoint
      hint = literal ? "" : %(; use an escape such as "\\u#{hex}" in a quoted string)
      super("line #{line}: control character U+#{hex} is not allowed#{hint}")
    end
  end

  class SchemaError < Error
    attr_reader :schema_pointer
    def kind = "schema"

    def initialize(pointer, detail)
      @schema_pointer = pointer
      super("schema #{pointer}: #{detail}")
    end
  end

  class DataTypeError < Error
    def kind = "type"
  end
  REGISTRY_HINT = "URLs are not fetched. Use --registry or a local path."
  class MissingRegistrySchema < Error
    attr_reader :detail

    def initialize(reference)
      @detail = "Schema #{reference} is absent from the registry"
      super("#{@detail}. #{REGISTRY_HINT}")
    end
  end
  private_constant :MissingRegistrySchema, :REGISTRY_HINT

  PROTECTED_WHITESPACE = GeneratedSyntax::PROTECTED_SPACE
  INDENT = 2
  NUM = /\A-?(0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?\z/
  JSON_STRING_TOKEN = %r{"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4}))*"}
  QUOTED_JSON_STRING = /\A#{JSON_STRING_TOKEN}\z/
  META_LIGHT_PATH = File.join(__dir__, "meta_light.schema.json")

  require_relative "exact_json"
  require_relative "bracketed"
  require_relative "lexer"
  require_relative "parser"
  private_constant :Lexer, :Parser
  require_relative "pattern_properties"

  # draft: assumed draft for schema resources without $schema, e.g. "2020-12" or "draft-07".
  # comments:   write title/description from the schema as comment lines above keys.
  # schema_ref: write a first line "$schema <ref>" naming the document's schema.
  def self.dump(data, schema, tables: nil, markers: nil, compact: nil, format_config: nil, schema_format: false, positional: nil, registry: [], draft: nil, comments: nil, schema_ref: nil, inline_lists: nil, inline_maps: nil, list_width: nil, has_source_comments: false, strict: false)
    Encoder.new(schema, tables: tables, markers: markers, compact: compact, format_config: format_config, schema_format: schema_format, positional: positional, registry: registry, draft: draft, comments: comments,
                        schema_ref: schema_ref, inline_lists: inline_lists, inline_maps: inline_maps, list_width: list_width, has_source_comments: has_source_comments, strict: strict).encode(data)
  end

  def self.load(text, schema = nil, registry: [], draft: nil, exact_numbers: false, strict: false)
    Decoder.new(schema, registry: registry, draft: draft, exact_numbers: exact_numbers, strict: strict).decode(text)
  end

  # Normalize a Tacit document through its data model, retaining its schema header.
  def self.format(text, schema, registry: [], draft: nil, schema_ref: nil, preserve_comments: false, on_comment_fallback: nil, strict: false, **options)
    decoder = Decoder.new(schema, registry: registry, draft: draft, track_layout: preserve_comments, exact_numbers: true, strict: strict)
    data = decoder.decode(text)
    output = dump(data, schema, registry: registry, draft: draft, schema_ref: schema_ref || self.schema_ref(text), has_source_comments: !Array(decoder.comments).empty?, strict: strict, **options)
    return output if decoder.comments.nil? || decoder.comments.empty?

    restored = FormatComments.restore(output, data, decoder, schema, registry: registry, draft: draft, exact_numbers: true)
    return restored if restored

    on_comment_fallback&.call
    text
  end

  def self.meta_light
    @meta_light ||= JSON.parse(File.read(META_LIGHT_PATH, encoding: "UTF-8"))
  end

  # Loads a schema file written as JSON (.json) or in this format (.tacit).
  # .tacit files are read with `meta` (default: meta-schema light).
  def self.load_schema(path, meta: meta_light, registry: [], draft: nil, exact_numbers: false)
    text = File.read(path, encoding: "UTF-8")
    return load(text, meta, registry: registry, draft: draft, exact_numbers: exact_numbers) if path.end_with?(".tacit")

    return parse_json(text) if exact_numbers

    text.scan(/"(?:[^"\\]|\\.)*"/m) { |token| check_json_string_surrogates(token) }
    JSON.parse(text)
  end

  # ------------------------------------------------------- $schema header
  # The first content line "$schema <ref>" (column 0, unquoted key) names the
  # document's schema: a URL or a path relative to the document. It is data
  # only where the root schema itself declares a "$schema" property (as JSON
  # Schema meta-schemas do); there it names the schema all the same.
  SCHEMA_HEADER_PREFIX = /\A\$schema:? /
  META_URL = %r{\Ahttps?://json-schema\.org/(draft-0[3467]|draft/2019-09|draft/2020-12)/schema#?\z}

  def self.line_comment_offset(line) = Lexer.line_comment_offset(line)

  def self.schema_ref(text)
    text.each_line.with_index(1) do |raw, line_number|
      line = raw.sub(/\A +/, "").sub(/[ \r\n]+\z/, "")
      next if line.empty? || line.start_with?("#")
      return nil unless raw.match?(SCHEMA_HEADER_PREFIX)
      raw = raw[0...Tacit.line_comment_offset(raw)]
      v = raw.sub(SCHEMA_HEADER_PREFIX, "").sub(/\A +/, "").sub(/[ \r\n]+\z/, "")
      return v.start_with?('"') ? Tacit.parse_json_string(v) : v
    rescue JSON::ParserError => error
      raise Error, "line #{line_number}: invalid quoted string: #{error.message}"
    end
    nil
  end

  # Reads a .tacit file whose schema is named by its "$schema" line.
  # URLs are never fetched: they must match a registry document's $id
  # (or be a json-schema.org meta-schema, then meta-light stands in).
  def self.load_file(path, registry: [], draft: nil, schema: nil, depth: 0, exact_numbers: false)
    raise Error, "#{path}: $schema chain too deep" if depth > 8
    text = File.read(path, encoding: "UTF-8")
    unless schema
      ref = schema_ref(text) or raise Error, "#{path}: no $schema line, pass a schema"
      schema = find_schema(ref, File.dirname(path), registry, draft, depth, exact_numbers: exact_numbers)
    end
    registry = bind_profile_header(schema_ref(text), File.dirname(path), schema, registry, draft, exact_numbers: exact_numbers)
    load(text, schema, registry: registry, draft: draft, exact_numbers: exact_numbers)
  end

  def self.bind_profile_source(file, schema, registry)
    return registry unless schema.is_a?(Hash) && schema.key?("x-tacit-profile")

    uri = URI::DEFAULT_PARSER.escape(File.expand_path(file))
    [["file://#{uri}", schema], *registry]
  end

  def self.bind_profile_header(reference, dir, schema, registry, draft, exact_numbers: false)
    return registry unless reference

    selected = find_schema(reference, dir, registry, draft, 0, exact_numbers: exact_numbers)
    if [schema, selected].any? { |resource| resource.is_a?(Hash) && resource.key?("x-tacit-profile") }
      local = !reference.match?(/\A[a-z][a-z0-9+.-]*:/i)
      file = "file://#{URI::DEFAULT_PARSER.escape(File.expand_path(reference, dir))}" if local
      same_source = file && registry.any? { |entry| entry.is_a?(Array) && entry[0] == file && entry[1].equal?(schema) }
      selected = schema if same_source || selected == schema
      return registry + [[reference, selected]]
    end
    registry
  rescue Error, SystemCallError, JSON::ParserError
    registry # Missing or conflicting profile selections are diagnosed by the reader.
  end

  def self.find_schema(ref, dir, registry, draft, depth, exact_numbers: false)
    if ref.match?(/\A[a-z][a-z0-9+.-]*:/i) && !ref.start_with?("file:")
      address = ref.sub(/#\z/, "")
      registry.each do |entry|
        if entry.is_a?(Array) && entry.size == 2 && entry[0].is_a?(String)
          if entry[0].sub(/#\z/, "") == address && entry[1].is_a?(String)
            canonical = registry.find { |resource| registry_id(resource) == entry[1].sub(/#\z/, "") }
            return canonical if canonical
          elsif entry[0].sub(/#\z/, "") == address || registry_id(entry[1]) == address
            return entry[1]
          end
        else
          return entry if registry_id(entry) == address
        end
      end
      return meta_light if ref.match?(META_URL)
      raise MissingRegistrySchema, ref
    end
    file = ref.start_with?("file:") ? URI.decode_www_form_component(URI(ref).path) : File.expand_path(ref, dir)
    raise Error, "schema file not found: #{file}" unless File.exist?(file)
    return load_schema(file, exact_numbers: exact_numbers) unless file.end_with?(".tacit")

    text = File.read(file, encoding: "UTF-8")
    if schema_ref(text)
      load_file(file, registry: registry, draft: draft, depth: depth + 1, exact_numbers: exact_numbers)
    else
      load(text, meta_light, exact_numbers: exact_numbers)
    end
  end

  def self.registry_id(schema)
    id = schema.is_a?(Hash) && (schema["$id"] || schema["id"])
    id.sub(/#\z/, "") if id.is_a?(String) && !id.empty?
  end
  private_class_method :registry_id

  def self.bootstrap_self(text, ref, exact_numbers:)
    candidate = load(text, meta_light, exact_numbers: exact_numbers)
    candidate if registry_id(candidate) == ref.sub(/#\z/, "")
  rescue Error
    # The source may require its own meta-schema to decode.
    nil
  end
  private_class_method :bootstrap_self

  # Load standard meta-schemas through the lite schema so an official resource
  # can register itself. Other headers can resolve entries from earlier passes.
  def self.load_registry(dir, exact_numbers: false)
    files = Dir.glob(File.join(dir, "**", "*.{json,tacit}")).select { |file| File.file?(file) }.sort
    registry = []
    ids = {}
    add = lambda do |file, schema|
      id = registry_id(schema)
      if id && (previous = ids[id])
        index, original_file = previous
        unless JSON.generate(registry[index]) == JSON.generate(schema)
          raise Error, "Conflicting registry schema #{id} in #{original_file} and #{file}"
        end
        registry[index] = schema
      else
        ids[id] = [registry.length, file] if id
        registry << schema
      end
    end

    json, tacit = files.partition { |file| file.end_with?(".json") }
    json.each { |file| add.call(file, load_schema(file, exact_numbers: exact_numbers)) }
    pending = tacit.map do |file|
      text = File.read(file, encoding: "UTF-8")
      [file, text, schema_ref(text)]
    end
    until pending.empty?
      missing = []
      deferred = pending.filter_map do |file, text, ref|
        begin
          meta = ref.nil? || ref.match?(META_URL) ? meta_light : find_schema(ref, File.dirname(file), registry, nil, 0, exact_numbers: exact_numbers)
          add.call(file, load(text, meta, registry: registry, exact_numbers: exact_numbers))
          nil
        rescue MissingRegistrySchema => e
          if (candidate = bootstrap_self(text, ref, exact_numbers: exact_numbers))
            add.call(file, candidate)
            next
          end
          missing << "#{file}: #{e.detail}"
          [file, text, ref]
        end
      end
      if deferred.length == pending.length
        raise Error, "Unresolved registry schema headers:\n#{missing.join("\n")}\n#{REGISTRY_HINT}"
      end
      pending = deferred
    end
    registry
  end

  def self.width(str) = DisplayWidth.measure(str)

  require_relative "schema_util"

  require_relative "encoder"

  # --------------------------------------------------------------- decoder
  class Decoder
    include SchemaUtil
    include Parser

    Line = Lexer::Line

    attr_reader :schema_ref, :comments, :layout_anchors, :multiline_values

    def initialize(schema, registry: [], draft: nil, track_layout: false, exact_numbers: false, strict: false)
      init_schema(schema, registry, draft, strict: strict)
      @track_layout = track_layout
      @exact_numbers = exact_numbers
    end

    def decode(src)
      control = Lexer.first_control(src)
      last_line = nil
      examined_through = 0
      @text_block_lines = {}
      if @track_layout
        @comments = {}
        @layout_anchors = {}
        @multiline_values = {}
        @path = []
      end
      s = resolve(@root)
      positional_fields(s)
      @lines = Lexer.scan(src)
      if @track_layout
        @comments = {}
        comment_owners = {}
        @lines.each do |line|
          (1..line.raw.count("\n")).each { |offset| comment_owners[line.no + offset] = line.no }
        end
        Lexer.scan(src, multiline_json: false).each do |line|
          line.comment_owner = comment_owners[line.no]
          @comments[line.no] = line if line.comment
          if line.inline_comment
            @comments[line.no] = Line.new(line.no, line.indent, nil, line.raw[line.inline_comment..], true, line.inline_comment, line.comment_owner)
          end
        end
      end
      header = @lines.find(&:text)
      if header && header.indent.zero? && header.text.match?(SCHEMA_HEADER_PREFIX)
        @schema_ref = Tacit.schema_ref(header.raw)
        assert_profile_selection(@schema_ref)
        @layout_anchors&.[]=(:header, header)
        # header only: drop it from the data (it stays data where the schema declares it)
        @lines[@lines.index(header)] = Line.new(header.no, 0, nil, "", true) unless schema_key_is_data?
      end
      lo = 0
      hi = @lines.size
      hi -= 1 while hi > lo && @lines[hi - 1].text.nil?
      lo += 1 while lo < hi && @lines[lo].text.nil?
      return empty_value(s, nil) if lo == hi

      first = @lines[lo]
      @layout_anchors&.[]=([], first)
      if hi > lo + 1 && container?(s) && first.text.start_with?("[", "{", "(")
        last = @lines[hi - 1]
        body = src.lines[(first.no - 1)...(last.no + last.raw.count("\n"))].join[first.indent..]
        json = Tacit.json_container_at(body)
        if json && body[json[1]..].match?(/\A[ \t\r\n]*\z/)
          examined_through = last.no + last.raw.count("\n")
          raise Error, "line #{first.no}: JSON input is not supported; convert with `tacit encode SCHEMA data.json`"
        end
      end
      if hi > lo + 1 && container?(s) && first.text.start_with?("[", "{", "(") && !Bracketed.boundary(first.text)
        raise Error, "line #{first.no}: invalid or unclosed multiline container"
      end
      return block_value(lo, hi, s, first) if !container?(s) && first.raw.include?("\n")
      if lo + 1 == hi && only?(s, "array") && only?(item_schema(s), "array")
        first_cell = Bracketed.boundary(first.text) || Tacit.json_container_at(first.text)&.[](1)
        return block_value(lo, hi, s, first) if first_cell && first.text[first_cell, 2] == "  "
      end
      if lo + 1 == hi &&
         ((!container?(s) && !first.text.include?("\n")) || first.text.start_with?("[", "{", "(") ||
          json?(first.text) || !boolean_value(first.text, s).nil?)
        return inline_value(first.text, s, first, root: true)
      end
      block_value(lo, hi, s, first)
    rescue StandardError => error
      # Later, unread lines have not been classified as text block content.
      line = error.is_a?(Error) && error.message[/\Aline (\d+):/, 1]
      logical_line = @lines&.find { |candidate| candidate.no == line.to_i } if line
      last_line = line ? [examined_through, line.to_i + (logical_line&.raw&.count("\n") || 0)].max : 0
      raise
    ensure
      Lexer.validate_controls!(src, control, last_line, @text_block_lines)
    end

    private

    def at(key, line)
      return yield unless @layout_anchors

      parent = @path
      @path = parent + [key]
      @layout_anchors[@path] = line
      begin
        yield
      ensure
        @path = parent
      end
    end

    def json?(text)
      JSON.parse(text)
      true
    rescue JSON::ParserError
      false
    end

    # End (exclusive) of the block of lines deeper than `ind`, starting at i.
    # Blank and comment lines never end a block and belong to it only if a
    # deeper content line follows (so a text block never ends with a "#" line).
    def block_end(i, ind)
      last = i
      while i < @lines.size
        l = @lines[i]
        if l.text
          break if l.indent <= ind
          last = i + 1
        end
        i += 1
      end
      last
    end

    def first_content(lo, hi)
      (lo...hi).find { |i| @lines[i].text } || lo
    end

    def schema_type_list(text, line)
      return unless text.include?(" ") && !text.start_with?("[", "{", "(") && !json?(text)
      words = simple_list_tokens(text, line)
      return unless words && words.size > 1
      values = words.map { |word| inline_value(word, { "type" => "string" }, line) }
      values if values.all? { |type| ALL_TYPES.include?(type) }
    end

    def subschema_head(token, schema, line)
      words, named = positional_split(token, line)
      return unless words
      text = words.join(" ")
      type = ALL_TYPES.include?(text) ? text : schema_type_list(text, line)
      return add_assignments({ "type" => type }, named, schema, line) if type
      if words.length == 1 && schema_ref_word?(words.first)
        return add_assignments({ "$ref" => words.first }, named, schema, line)
      end
      if !named.empty? && words.length == 1 && !words.first.start_with?('"')
        raise Error, "line #{line.no}: #{words.first.inspect} is not a JSON Schema type"
      end
      nil
    end

    def member_value(tok, lo, hi, s, l, keyed: false)
      fields = positional_fields(s) if keyed
      if tok
        raise Error, "line #{l.no}: value and indented block" if tok.include?("\n") && !container?(s)
        if keyed && s["x-tacit-schema-syntax"] == "enum" && !tok.start_with?("[", "{", "(")
          words = simple_list_tokens(tok, l)
          raise Error, "line #{l.no}: expected scalar enum values" unless words && !words.empty?
          raise Error, "line #{l.no}: value and indented block" if hi > lo
          return words.map { |word| inline_value(word, {}, l) }
        end
        if keyed && s["x-tacit-schema-syntax"] == "type" && (types = schema_type_list(tok, l))
          raise Error, "line #{l.no}: value and indented block" if hi > lo
          return types
        end
        if keyed && allows?(s, "object")
          pairs = compact?(s) ? assignment_pairs(tok, 1, line: l.no, diagnose_first: true) : assignment_pairs(tok, 2)
          if !pairs && s["x-tacit-schema-syntax"] == "subschema" && tok.start_with?("enum ")
            values = member_value(tok[5..].sub(/\A +/, ""), hi, hi, prop_schema(s, "enum"), l, keyed: true)
            raise Error, "line #{l.no}: expected enum array" unless values.is_a?(Array)
            map = { "enum" => values }
          elsif !pairs && s["x-tacit-schema-syntax"] == "subschema"
            map = subschema_head(tok.delete_prefix("type ").sub(/\A +/, ""), s, l)
          end
          if !map && !pairs && !tok.start_with?("[", "{", "(") && !QUOTED_JSON_STRING.match?(tok)
            prefix = bare_map_key(tok.partition(" ").first)
            if fields && !s["properties"].key?(prefix)
              words, named, comma = positional_split(tok, l, allow_commas: true)
              if comma && words.length > fields.length
                raise Error, "line #{l.no}: expected 1 to #{fields.length} positional values, found #{words.length}; quote a value containing comma-space"
              end
              unless words && !words.empty? && words.length <= fields.length
                raise Error, "line #{l.no}: expected 1 to #{fields.length} positional values before named values"
              end
              pairs = fields.zip(words).take(words.length) + named
            elsif compact?(s) && tok.include?(" ") && !tok.start_with?('"')
              map = decode_simple_map(tok, s, l)
            end
          end
          map = add_assignments({}, pairs, s, l) if pairs
          if map
            start = first_content(lo, hi)
            return start < hi ? decode_object(start, hi, @lines[start].indent, s, map) : map
          end
        end
        raise Error, "line #{l.no}: value and indented block" if (lo...hi).any? { |i| @lines[i].text }
        if keyed && simple_list_schema?(s) && !literal_for?(tok, s) && !tok.start_with?("[", "{", "(")
          item = item_schema(s)
          unless container?(item)
            words = inline_list_tokens(tok, l)
            if words && !words.empty? && (words.length > 1 || !tok.start_with?('"'))
              return words.map do |word|
                if word.start_with?('"') && !QUOTED_JSON_STRING.match?(word)
                  raise Error, "line #{l.no}: invalid quoted list item"
                end
                inline_value(word, item, l)
              end
            end
          end
        end
        return inline_value(tok, s, l)
      end
      # skip blanks and comments that are not deeper than the key line
      lo += 1 while lo < hi && @lines[lo].text.nil? && (!@lines[lo].comment || @lines[lo].indent <= l.indent)
      if hi <= lo || (lo...hi).none? { |i| @lines[i].text || @lines[i].comment }
        if keyed && l.inline_comment && !container?(s)
          hint = allows?(s, "string") ? "value starts a comment; quote it" : "missing value; # starts a comment"
          raise Error, "line #{l.no}: #{hint}"
        end
        return empty_value(s, l)
      end
      block_value(lo, hi, s, l)
    end

    def decode_simple_map(text, schema, line)
      words = simple_list_tokens(text, line, allow_bracketed_containers: true)
      if !words || words.empty? || words.length.odd?
        raise Error, "line #{line.no}: expected key-value pairs in inline map"
      end
      pairs = map_pairs(words, line)
      if schema["x-tacit-schema-syntax"] == "subschema" && pairs.any? { |key, _| !schema.fetch("properties", {}).key?(key) }
        raise Error, "line #{line.no}: unknown keyword in bare subschema pairs; use explicit assignments or a JSON array"
      end
      add_assignments({}, pairs, schema, line)
    end

    def map_pairs(words, line)
      words.each_slice(2).map do |key, token|
        key = bare_map_key(key)
        container = token.start_with?("[", "{", "(") && json?(token)
        unless simple_map_key?(key) && (QUOTED_JSON_STRING.match?(token) || simple_list_word?(token) || container)
          raise Error, "line #{line.no}: invalid inline map pair"
        end
        if key.include?("=") || (!token.start_with?('"') && !container && token.include?("="))
          raise Error, "line #{line.no}: mixed bare and named pairs; use key=value throughout or quote #{token.inspect}"
        end
        [key, token]
      end
    end

    def packed_pairs(line, schema)
      explicit = assignment_pairs(line.text, 1, line: line.no)
      return explicit if explicit
      properties = schema["properties"]
      return unless properties.is_a?(Hash) && !line.text.start_with?('"') && !table_header?(line)
      key = bare_map_key(line.text.partition(" ").first)
      return unless properties.key?(key) && wrap_list?(prop_schema(schema, key))
      words = simple_list_tokens(line.text, line, allow_bracketed_containers: true)
      return unless words && words.length >= 4 && words.length.even? && simple_list_word?(words[1])
      return unless words.each_slice(2).all? { |name, _| properties.key?(bare_map_key(name)) }
      map_pairs(words, line)
    end

    def add_assignments(object, pairs, schema, line)
      pairs.each do |key, token|
        raise Error, "line #{line.no}: duplicate key #{key.inspect}" if object.key?(key)
        property = prop_schema(schema, key)
        object[key] = at(key, line) { schema_shorthand(token, property) || inline_value(token, property, line) }
      end
      object
    end

    # In an assignment value, a subschema can be a bare type name (items=string)
    # or a reference (items=#/$defs/item).
    def schema_shorthand(token, schema)
      return unless schema["x-tacit-schema-syntax"] == "subschema" && !token.start_with?('"', "[", "{", "(")
      return { "type" => token } if ALL_TYPES.include?(token) && !literal_for?(token, schema)
      { "$ref" => token } if schema_ref_word?(token)
    end

    # lo = first non-blank line (may be a comment: content if this is a text block)
    def block_value(lo, hi, s, l)
      fc = first_content(lo, hi)
      first = @lines[fc]
      if !container?(s) && allows?(s, "string")
        return block_string(lo, hi, @lines[lo].indent)
      end
      return empty_value(s, l) unless first.text # only comments
      ind = first.indent
      if allows?(s, "array") && marker?(first.text) then decode_array(fc, hi, ind, s)
      elsif allows?(s, "object") then decode_object(fc, hi, ind, s)
      elsif allows?(s, "array") then decode_array(fc, hi, ind, s)
      else raise Error, "line #{l.no}: indented block not allowed for #{types(s).join('|')}"
      end
    end

    def empty_value(s, l)
      case empty_type(s)
      when "object" then {}
      when "array" then []
      when "string" then ""
      else raise Error, "line #{l&.no}: missing value"
      end
    end

    def decode_object(lo, hi, ind, s, obj = {}, record: false)
      i = lo
      while i < hi
        l = @lines[i]
        if l.text.nil?
          i += 1
          next
        end
        raise Error, "line #{l.no}: expected indent #{ind}, got #{l.indent}" unless l.indent == ind
        raise Error, "line #{l.no}: list item where an object was expected" if marker?(l.text)
        cend = block_end(i + 1, ind)
        if (pairs = packed_pairs(l, s))
          raise Error, "line #{l.no}: value and indented block" if cend > i + 1 && !record
          add_assignments(obj, pairs, s, l)
          if cend > i + 1
            child = first_content(i + 1, cend)
            decode_object(child, cend, @lines[child].indent, s, obj)
          end
        else
          key, tok = split_key(l)
          raise Error, "line #{l.no}: duplicate key #{key.inspect}" if obj.key?(key)
          obj[key] = at(key, l) { member_value(tok, i + 1, cend, prop_schema(s, key), l, keyed: true) }
        end
        i = [cend, i + 1].max
      end
      obj
    end

    # Lines at the block's indent or deeper are content, "#" lines included;
    # shallower comment lines are skipped.
    def block_string(lo, hi, ind)
      (lo...hi).flat_map do |i|
        l = @lines[i]
        next [] if l.comment && l.indent < ind
        @comments&.delete(l.no)
        next [""] if l.raw.empty?
        raise Error, "line #{l.no}: text block dedented" if l.indent < ind
        l.raw.split("\n", -1).map.with_index do |raw, index|
          @text_block_lines[l.no + index] = true
          raw.sub(/[ \r]+\z/, "")[ind..].to_s
        end
      end.join("\n")
    end

    def decode_array(lo, hi, ind, s)
      is = item_schema(s)
      lo = first_content(lo, hi)
      first = @lines[lo]
      if marker?(first.text)
        decode_marked(lo, hi, ind, is)
      elsif only?(is, "object")
        if table_header?(first)
          if (lo + 1...hi).any? { |i| @lines[i].text && @lines[i].indent > ind }
            return decode_extended_table(lo + 1, hi, ind, is, table_keys(first))
          end
          return decode_table(lo, hi, ind, is)
        end
        groups(lo, hi, ind, item_schema: is).map.with_index do |(a, b), index|
          at(index, @lines[a]) { decode_object(a, b, ind, is, record: true) }
        end
      elsif only?(is, "array")
        iis = item_schema(is)
        lines_at(lo, hi, ind, scalar_lines: !container?(iis)).map.with_index do |line, index|
          at(index, line) { cells(line).map { |cell| inline_value(cell, iis, line) } }
        end
      else
        index = 0
        lines_at(lo, hi, ind, scalar_lines: !container?(is)).flat_map do |line|
          words = wrap_list?(is) ? line.text.split(/ +/, -1) : [line.text]
          words = [line.text] unless words.all? { |word| simple_list_word?(word) }
          words.map do |word|
            value = at(index, line) { inline_value(word, is, line) }
            index += 1
            value
          end
        end
      end
    end

    def decode_marked(lo, hi, ind, is)
      out = []
      i = lo
      while i < hi
        l = @lines[i]
        if l.text.nil?
          i += 1
          next
        end
        raise Error, "line #{l.no}: expected indent #{ind}, got #{l.indent}" unless l.indent == ind
        raise Error, "line #{l.no}: expected list item \"- \"" unless marker?(l.text)
        cend = block_end(i + 1, ind)
        rest = l.text == "-" ? nil : l.text[2..].sub(/\A +/, "")
        shorthand = nil
        if rest && is["x-tacit-schema-syntax"] == "subschema" && !literal_for?(rest, is)
          prefix = rest.partition(" ").first
          if simple_list_word?(prefix) && !prefix.end_with?(":") && !assignment_pairs(rest, 1) &&
             (ALL_TYPES.include?(prefix) || schema_ref_word?(prefix))
            shorthand = subschema_head(rest, is, l)
            raise Error, "line #{l.no}: invalid marked subschema shorthand" unless shorthand
          elsif simple_list_word?(rest) && !assignment_pairs(rest, 1) && !is.fetch("properties", {}).key?(bare_map_key(rest))
            raise Error, "line #{l.no}: #{rest.inspect} is not a JSON Schema type, keyword or reference"
          end
        end
        out << at(out.length, l) do
          if shorthand
            child = first_content(i + 1, cend)
            child < cend ? decode_object(child, cend, @lines[child].indent, is, shorthand) : shorthand
          elsif rest && compact?(is) && !literal_for?(rest, is) && !rest.start_with?("[", "{", "(")
            # "- key value": the rest of the line is the first member of an object
            @lines[i] = Line.new(l.no, ind + INDENT, rest, " " * (ind + INDENT) + rest, false, l.inline_comment)
            decode_object(i, cend, ind + INDENT, is)
          else
            member_value(rest, i + 1, cend, is, l)
          end
        end
        i = [cend, i + 1].max
      end
      out
    end

    # Lines of an unmarked list, table or rows. A "- " line here would be ambiguous
    # (item or text?): markers are all-or-none per array.
    def lines_at(lo, hi, ind, scalar_lines: false)
      (lo...hi).flat_map do |i|
        line = @lines[i]
        # Scalar-only blocks still give each physical line its own meaning.
        parts = if scalar_lines && line.raw.include?("\n")
                  Lexer.scan(line.raw, multiline_json: false, number: line.no)
                else
                  [line]
                end
        parts.filter_map do |part|
          next unless part.text
          raise Error, "line #{part.no}: expected indent #{ind}, got #{part.indent}" unless part.indent == ind
          if marker?(part.text)
            raise Error, "line #{part.no}: \"- \" item in a list without markers (use \"- \" for all items, or quote the text)"
          end
          part
        end
      end
    end

    # Splits a block into objects at blank lines that are followed by a line at
    # exactly `ind` (or, leniently, when an object key repeats).
    def groups(lo, hi, ind, item_schema:)
      out = []
      start = nil
      seen = {}
      (lo...hi).each do |i|
        l = @lines[i]
        next unless l.text
        if l.indent == ind
          j = i - 1
          j -= 1 while j > lo && @lines[j].comment # comments don't separate items
          prev_blank = j >= lo && @lines[j].text.nil? && !@lines[j].comment
          keys = packed_pairs(l, item_schema)&.map(&:first) || [split_key(l)[0]]
          if start && (prev_blank || keys.any? { |key| seen[key] })
            out << [start, i]
            start = nil
            seen = {}
          end
          keys.each { |key| seen[key] = true }
        elsif l.indent < ind
          raise Error, "line #{l.no}: expected indent #{ind}, got #{l.indent}"
        end
        start ||= i
      end
      out << [start, hi] if start
      out
    end

    # ---- variant B
    def decode_table(lo, hi, ind, is)
      rows = lines_at(lo, hi, ind)
      header = rows.shift
      keys = table_keys(header)
      raise Error, "line #{header.no}: duplicate table key" unless keys.uniq.size == keys.size
      rows.map.with_index do |l, index|
        vals = cells(l)
        raise Error, "line #{l.no}: #{vals.size} cells, header has #{keys.size}" unless vals.size == keys.size
        at(index, l) { keys.zip(vals).to_h { |k, v| [k, inline_value(v, prop_schema(is, k), l)] } }
      end
    end

    def decode_extended_table(lo, hi, ind, schema, keys)
      raise Error, "line #{@lines[lo - 1].no}: duplicate table key" unless keys.uniq.size == keys.size
      rows = []
      i = lo
      while i < hi
        line = @lines[i]
        i += 1
        next unless line.text
        raise Error, "line #{line.no}: expected indent #{ind}, got #{line.indent}" unless line.indent == ind
        tokens = simple_list_tokens(line.text, line)
        raise Error, "line #{line.no}: invalid table row" if marker?(line.text) || !tokens || tokens.size > keys.size

        finish = block_end(i, ind)
        rows << at(rows.length, line) do
          record = keys.take(tokens.size).zip(tokens).to_h do |key, token|
            [key, inline_value(token, prop_schema(schema, key), line)]
          end
          if finish > i
            child = first_content(i, finish)
            decode_object(child, finish, @lines[child].indent, schema, record)
          end
          record
        end
        i = finish
      end
      rows
    end

    # ---- scalars
    def inline_value(tok, s, l, root: false, exact_numbers: @exact_numbers)
      return Tacit.parse_json_string(tok) if tok.start_with?('"')
      if tok.start_with?("[", "{", "(") && container?(s)
        normalized = tok.tr("\n", " ")
        value = Bracketed.new(normalized, l&.no, tok).parse
        @multiline_values[l.no] = true if @multiline_values && tok != normalized
        return check_container(type_bracketed(value, s, l, "", root), s, l&.no, root: root)
      end
      raise Error, "line #{l.no}: value and indented block" if tok.include?("\n")
      return nil if tok == "null" && allows?(s, "null")
      boolean = boolean_value(tok, s)
      return boolean unless boolean.nil?
      if tok.match?(NUM) && allows?(s, "integer")
        exact = JsonNumber.from_token(tok)
        if allows?(s, "number") || exact.is_a?(Integer) || exact.integral?
          return exact if exact_numbers || exact.is_a?(Integer)
          return JSON.parse(tok)
        end
      end
      return tok if allows?(s, "string")
      raise DataTypeError, "line #{l&.no}: #{tok.inspect} is not a valid #{types(s).join('|')}"
    rescue JSON::ParserError => e
      raise Error, "line #{l&.no}: bad quoted string: #{e.message[0, 60]}"
    end

    def type_bracketed(value, schema, line, path, root)
      case value
      when Bracketed::Arguments
        fields = positional_fields(schema)
        position = 0
        entries = {}
        value.entries.each do |key, child|
          if key.nil?
            key = fields&.[](position)
            position += 1
          end
          if key.nil?
            detail = fields ? "too many positional arguments" : "positional arguments require x-tacit-positional"
            raise Error, "line #{line.no}: #{detail}"
          end
          raise Error, "line #{line.no}: duplicate argument #{JSON.generate(key)}" if entries.key?(key)
          entries[key] = child
        end
        type_bracketed(entries, schema, line, path, root)
      when Hash
        value.to_h do |key, child|
          pointer = key.gsub("~", "~0").gsub("/", "~1")
          [key, type_bracketed(child, prop_schema(schema, key), line, "#{path}/#{pointer}", root)]
        end
      when Array
        item = item_schema(schema)
        value.map.with_index { |child, index| type_bracketed(child, item, line, "#{path}/#{index}", root) }
      else
        begin
          inline_value(value.text, schema, line, exact_numbers: true)
        rescue DataTypeError
          raise if value.text.start_with?('"')
          location = path.empty? ? "" : " at #{path}"
          context = " (JSON pointer relative to this container)" unless root || path.empty?
          hint = "; use `, ` between entries" if value.text.include?(",") && allows?(schema, "integer")
          raise DataTypeError, "line #{line&.no}: #{JSON.generate(value.text)}#{location} is not a valid #{types(schema).join('|')}#{context}#{hint}"
        end
      end
    end

    def check_container(value, schema, line, root:)
      if (mismatch = type_mismatch(value, schema))
        child, effective, path = mismatch
        location = path.empty? ? "" : " at #{path}"
        context = " (JSON pointer relative to this container)" unless root || path.empty?
        raise DataTypeError, "line #{line}: #{JSON.generate(child)}#{location} is not a valid #{types(effective).join('|')}#{context}"
      end
      @exact_numbers ? value : native_numbers(value)
    end

    def native_numbers(value)
      case value
      when JsonNumber then JSON.parse(value.source)
      when Array then value.map { |child| native_numbers(child) }
      when Hash then value.transform_values { |child| native_numbers(child) }
      else value
      end
    end
  end
end
