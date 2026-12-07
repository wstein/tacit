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

  require_relative "decoder"
end
