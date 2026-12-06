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

  def self.line_comment_offset(line)
    line.scan(/(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|^ *#|(?<= )#(?= )/) do
      token = Regexp.last_match
      return token.end(0) - 1 unless token[0].start_with?('"')
    end
    nil
  end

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

  # ---------------------------------------------------------------- schema
  #
  # The codec only needs an *effective* schema per value: its possible types,
  # and the schemas of properties / items. `resolve` computes that lazily:
  #   $ref (+ siblings) and allOf   -> merged (types intersected)
  #   anyOf / oneOf                 -> types united; container keywords taken
  #                                    from the single branch that allows them
  #   enum / const                  -> types of their values
  #   $dynamicRef                   -> outermost $dynamicAnchor (root first)
  # Anything unknown or unresolvable degrades to {} (= any type), which can
  # represent every value, so round-trips stay lossless.
  module SchemaUtil
    SKIP_WALK = %w[enum const default examples].freeze
    ALL_TYPES = GeneratedSyntax::SCHEMA_TYPES

    def init_schema(schema, registry = [], draft = nil, strict: false)
      @checked_annotations = strict ? {}.compare_by_identity : nil
      ([schema] + registry).each { |document| check_annotations(document, []) } if strict
      @root = schema
      @profile = schema.is_a?(Hash) && schema.key?("x-tacit-profile")
      @overlays = {}.compare_by_identity
      @eff = {}.compare_by_identity
      @base = {}.compare_by_identity
      @draft = {}.compare_by_identity
      @schema_paths = {}.compare_by_identity
      @docs = {}
      @anchors = {}
      @dynamic = {}
      default = draft && detect_draft(draft.to_s)
      raise Error, "unknown draft #{draft.inspect}" if draft && !default
      retrieval = registry.find do |entry|
        entry.is_a?(Array) && entry.size == 2 && entry[0].is_a?(String) && entry[1].equal?(schema)
      end
      base = retrieval ? retrieval[0] : ""
      @docs[base] = schema unless base.empty?
      index(schema, base, default)
      @root_base = @base[schema] || base
      @dynamic_root_base = @root_base
      registry.each do |entry|
        if entry.is_a?(Array) && entry.size == 2 && entry[0].is_a?(String)
          url, doc = entry
          next if doc.is_a?(String)

          address = join_uri(@root_base, url).sub(/#.*\z/, "")
          check_annotations(doc, []) if strict
          index(doc, address, default) unless @base.key?(doc)
          register_schema(address, @docs.fetch(@base[doc], doc))
        else
          index(entry, "", default)
        end
      end
      registry.each do |entry|
        next unless entry.is_a?(Array) && entry.size == 2 && entry.all?(String)

        name, target = entry.map { |ref| join_uri(@root_base, ref).sub(/#.*\z/, "") }
        register_schema(name, @docs[target]) if @docs.key?(target)
      end
      install_profile(schema) if @profile
      if strict
        visited = {}.compare_by_identity
        check_references(schema, [], visited)
        registry.each do |entry|
          check_references(entry.is_a?(Array) ? entry[1] : entry, [], visited)
        end
      end
    end

    SCHEMA_MAPS = %w[properties patternProperties $defs definitions dependentSchemas dependencies].freeze
    SCHEMA_CHILDREN = %w[additionalProperties items prefixItems allOf anyOf oneOf not if then else contains
                         propertyNames unevaluatedItems unevaluatedProperties additionalItems contentSchema].freeze

    def assert_profile_selection(reference)
      address, fragment = join_uri(@root_base, reference).split("#", 2)
      selected = @docs[address] if fragment.to_s.empty?
      selected_profile = selected.is_a?(Hash) && selected.key?("x-tacit-profile")
      if (@profile || selected_profile) && !@root.equal?(selected)
        raise SchemaError.new("/$schema", "header and supplied schema must select the same reading profile")
      end
    end

    def register_schema(address, node)
      if @profile && @docs.key?(address) && @docs[address] != node
        raise SchemaError.new("/allOf/0/$ref", "duplicate schema resource ID #{address}")
      end
      @docs[address] ||= node
    end

    def install_profile(schema)
      annotation = schema["x-tacit-profile"]
      allowed = %w[$schema $id id $comment title description allOf x-tacit-profile x-tacit-format]
      if (key = (schema.keys - allowed).first)
        raise SchemaError.new(schema_pointer([key]), "a reading profile cannot add schema assertions")
      end
      reading = annotation["reading"] if annotation.is_a?(Hash)
      unless reading.is_a?(Hash) && annotation.size == 1
        raise SchemaError.new("/x-tacit-profile", "expected a reading overlay map")
      end
      branches = schema["allOf"]
      branch = branches.first if branches.is_a?(Array) && branches.size == 1
      reference = branch["$ref"] if branch.is_a?(Hash) && branch.size == 1
      unless reference.is_a?(String) && !reference.empty? && reference.split("#", 2)[1].to_s.empty?
        raise SchemaError.new("/allOf", "expected one reference to a schema resource root")
      end
      address = join_uri(@root_base, reference).split("#", 2).first
      imported = @docs[address]
      unless imported.is_a?(Hash)
        raise SchemaError.new("/allOf/0/$ref", "imported schema resource is missing")
      end
      if imported.key?("x-tacit-profile")
        raise SchemaError.new("/allOf/0/$ref", "cannot import a reading profile")
      end
      if @draft[schema] != @draft[imported]
        raise SchemaError.new("/allOf/0/$ref", "profile and imported schema must use the same draft")
      end
      @dynamic_root_base = @base.fetch(imported)
      targets = {}
      profile_targets(imported, [], targets, imported)
      reading.each do |path, overlay|
        location = schema_pointer(["x-tacit-profile", "reading", path])
        target = targets[path]
        raise SchemaError.new(location, "overlay pointer must select a schema object") unless target
        unless overlay.is_a?(Hash) && overlay.keys == ["x-tacit-positional"]
          raise SchemaError.new(location, "expected only x-tacit-positional")
        end
        fields = overlay["x-tacit-positional"]
        if target.key?("x-tacit-positional") && target["x-tacit-positional"] != fields
          declaration = schema_pointer(@schema_paths[target] + ["x-tacit-positional"])
          raise SchemaError.new(location, "conflicting positional declaration at #{declaration}")
        end
        @overlays[target] = [fields, location + "/x-tacit-positional"]
      end
      reading.each_key { |path| positional_fields(resolve(targets[path])) }
    end

    def profile_targets(node, path, targets, imported)
      return unless node.is_a?(Hash)

      location = schema_pointer(path)
      return if targets.key?(location)

      targets[location] = node
      each_schema_child(node) { |child, segments| profile_targets(child, path + segments, targets, imported) }
      %w[$ref $dynamicRef].each do |keyword|
        reference = node[keyword]
        next unless reference.is_a?(String)

        target, relative = profile_reference(node, imported, reference)
        profile_targets(target, relative, targets, imported) if target
      end
    end

    def profile_reference(source, imported, reference)
      address, fragment = join_uri(@base.fetch(source), reference).split("#", 2)
      document = @docs[address]
      fragment = decode_uri_fragment(fragment.to_s)
      return unless fragment&.start_with?("/") && document.is_a?(Hash)

      segments = pointer_segments(fragment)
      imported_path = @schema_paths.fetch(imported)
      path = @schema_paths.fetch(document) + segments
      return unless path.take(imported_path.length) == imported_path

      relative = path.drop(imported_path.length)
      context = document
      target = segments.reduce(document) do |node, key|
        child = pointer_child(node, key)
        context = child if @base.key?(child)
        child
      end
      return unless target.is_a?(Hash) && target.equal?(relative.reduce(imported) { |node, key| pointer_child(node, key) })

      index(target, @base.fetch(context), @draft[context], path) unless @base.key?(target)
      [target, relative]
    end

    def each_schema_child(node)
      node.each do |key, value|
        if SCHEMA_MAPS.include?(key) && value.is_a?(Hash)
          value.each { |name, child| yield child, [key, name] }
        elsif SCHEMA_CHILDREN.include?(key)
          if value.is_a?(Array)
            value.each_with_index { |child, index| yield child, [key, index.to_s] }
          else
            yield value, [key]
          end
        end
      end
    end

    def check_annotations(node, path)
      return unless node.is_a?(Hash) && !@checked_annotations.key?(node)

      @checked_annotations[node] = true
      node.each do |key, value|
        child_path = path + [key]
        if key.start_with?("x-tacit-") && !GeneratedSyntax::SCHEMA_ANNOTATIONS.include?(key)
          raise SchemaError.new(schema_pointer(child_path), "unknown Tacit annotation")
        end
        if key == "x-tacit-schema-syntax" && !GeneratedSyntax::SCHEMA_FORMS.include?(value)
          raise SchemaError.new(schema_pointer(child_path), "expected a recognized Tacit schema shorthand")
        end
        if SCHEMA_MAPS.include?(key) && value.is_a?(Hash)
          value.each { |name, child| check_annotations(child, child_path + [name]) }
        elsif SCHEMA_CHILDREN.include?(key)
          if value.is_a?(Array)
            value.each_with_index { |child, index| check_annotations(child, child_path + [index.to_s]) }
          else
            check_annotations(value, child_path)
          end
        end
      end
    rescue SchemaError
      @checked_annotations.delete(node)
      raise
    end

    def schema_pointer(path)
      path.map { |key| "/" + key.gsub("~", "~0").gsub("/", "~1") }.join
    end

    def decode_uri_fragment(fragment)
      decoded = URI.decode_www_form_component(fragment.gsub("+", "%2B"))
      decoded if decoded.valid_encoding?
    rescue ArgumentError
      nil
    end

    def pointer_segments(fragment)
      fragment.split("/", -1).drop(1).map { |key| key.gsub("~1", "/").gsub("~0", "~") }
    end

    def pointer_child(node, key)
      if node.is_a?(Hash) then node[key]
      elsif node.is_a?(Array) && key.match?(/\A\d+\z/) then node[key.to_i]
      end
    end

    # Draft number from a $schema URI (or a name like "draft-07" / "2020-12"):
    # 3, 4, 6, 7 = legacy ($ref replaces its siblings), 2019, 2020 = modern.
    def detect_draft(uri)
      case uri
      when /draft-0?3\b/ then 3
      when /draft-0?4\b/ then 4
      when /draft-0?6\b/ then 6
      when /draft-0?7\b/ then 7
      when /2019-09/ then 2019
      when /2020-12/ then 2020
      end
    end

    def legacy?(node) = (d = @draft[node]) && d <= 7

    def index(node, base, draft, path = [])
      case node
      when Hash
        draft = detect_draft(node["$schema"]) || draft if node["$schema"].is_a?(String)
        @draft[node] = draft
        @schema_paths[node] = path
        # legacy drafts ignore everything next to $ref, $id included
        unless legacy?(node) && node.key?("$ref")
          id_kw = draft && draft <= 4 ? "id" : "$id" # unknown draft: "$id" only
          id = node[id_kw]
          if id.is_a?(String) && id.start_with?("#") && legacy?(node)
            @anchors["#{base}#{id}"] ||= node # draft-06/07 plain-name fragment
          elsif id.is_a?(String)
            base = join_uri(base, id).sub(/#.*\z/, "")
            register_schema(base, node)
          end
          @anchors["#{base}##{node['$anchor']}"] ||= node if node["$anchor"].is_a?(String)
          if node["$dynamicAnchor"].is_a?(String)
            @anchors["#{base}##{node['$dynamicAnchor']}"] ||= node
            @dynamic["#{base}##{node['$dynamicAnchor']}"] ||= node
          end
        end
        @base[node] = base
        if @profile
          each_schema_child(node) { |child, segments| index(child, base, draft, path + segments) }
        else
          node.each { |k, v| index(v, base, draft, path + [k]) unless SKIP_WALK.include?(k) }
        end
      when Array
        node.each_with_index { |v, i| index(v, base, draft, path + [i.to_s]) }
      end
    end

    def join_uri(base, ref)
      return ref if base.empty?
      URI.join(base, ref).to_s
    rescue URI::Error
      ref
    end

    def check_references(node, path, visited)
      return unless node.is_a?(Hash) && !visited.key?(node)

      visited[node] = true
      %w[$ref $dynamicRef].each do |keyword|
        ref = node[keyword]
        next unless ref.is_a?(String)

        target = lookup_reference(ref, node)
        if ref.start_with?("#") && !target.is_a?(Hash) && target != true && target != false
          raise SchemaError.new(schema_pointer(path + [keyword]), "unresolved local schema reference #{JSON.generate(ref)}")
        end
        check_references(target, @schema_paths.fetch(target, []), visited)
      end
      each_schema_child(node) { |child, segments| check_references(child, path + segments, visited) }
    end

    def deref(ref, from)
      # $ref next to $id changes the base in 2019-09+, but not in older drafts.
      # Draft unknown: don't guess, any type is always lossless.
      return {} if @draft[from].nil? && from.key?("$id") && from.key?("$ref") && !ref.start_with?("#/")
      lookup_reference(ref, from)
    end

    def lookup_reference(ref, from)
      uri = join_uri(@base[from] || "", ref)
      doc_uri, frag = uri.split("#", 2)
      doc = doc_uri.to_s.empty? ? @root : @docs[doc_uri]
      return unless doc
      return doc if frag.nil? || frag.empty?
      frag = decode_uri_fragment(frag)
      return unless frag
      return @anchors["#{doc_uri}##{frag}"] unless frag.start_with?("/")
      segments = pointer_segments(frag)
      target = segments.reduce(doc) { |node, key| pointer_child(node, key) }
      if @checked_annotations && target.is_a?(Hash)
        path = @schema_paths.fetch(doc, []) + segments
        @schema_paths[target] ||= path
        @base[target] ||= doc_uri.to_s
        check_annotations(target, path)
      end
      target
    end

    def resolve(s)
      return {} unless s.is_a?(Hash)
      return @eff[s] if @eff.key?(s)
      @eff[s] = {} # recursion guard: a schema that contains itself is "any"
      @eff[s] = effective(s)
    end

    def effective(s)
      # legacy drafts: $ref replaces the whole schema object
      if legacy?(s) && s["$ref"].is_a?(String)
        inherited = resolve(deref(s["$ref"], s))
        return inherited unless @overlays.key?(s)

        return intersect([inherited, {"x-tacit-positional" => @overlays[s]}])
      end

      parts = [own_part(s)]
      parts << resolve(deref(s["$ref"], s)) if s["$ref"].is_a?(String)
      if s["$dynamicRef"].is_a?(String)
        # Dynamic only with a "bookend" (static target declares the same
        # $dynamicAnchor); then approximate the dynamic scope by the root resource.
        name = decode_uri_fragment(s["$dynamicRef"].split("#", 2)[1].to_s)
        target = deref(s["$dynamicRef"], s)
        outer = @dynamic["#{@dynamic_root_base}##{name}"]
        target = outer if outer && target.is_a?(Hash) && target["$dynamicAnchor"] == name
        parts << resolve(target)
      end
      parts.concat(s["allOf"].map { |b| resolve(b) }) if s["allOf"].is_a?(Array)
      intersect(parts)
    end

    # The schema's own keywords, with anyOf/oneOf folded in.
    def own_part(s)
      part = s.slice("properties", "patternProperties", "additionalProperties", "items", "prefixItems")
      %w[title description].each { |k| part[k] = s[k] if s[k].is_a?(String) }
      syntax = s["x-tacit-schema-syntax"]
      part["x-tacit-schema-syntax"] = syntax if GeneratedSyntax::SCHEMA_FORMS.include?(syntax)
      if s.key?("x-tacit-positional")
        path = @schema_paths.fetch(s, []) + ["x-tacit-positional"]
        pointer = schema_pointer(path)
        part["x-tacit-positional"] = [s["x-tacit-positional"], pointer]
      end
      part["x-tacit-positional"] = @overlays[s] if @overlays.key?(s)
      if @schema_format && !s.equal?(@root) && s.key?("x-tacit-format")
        part.merge!(FormatConfig.local_positional(s["x-tacit-format"]))
      end
      t = declared_types(s)
      part["type"] = t if t
      %w[anyOf oneOf].each do |kw|
        next unless s[kw].is_a?(Array) && !s[kw].empty?
        union(s[kw].map { |b| resolve(b) }).each do |k, v|
          k == "type" ? part["type"] = meet(part["type"], v) : part[k] ||= v
        end
      end
      part
    end

    def declared_types(s)
      t = s["type"]
      t = [t] if t.is_a?(String)
      return t if t.is_a?(Array) && t.all?(String) && !t.empty? && !t.include?("any")
      vals = s.key?("const") ? [s["const"]] : (s["enum"] if s["enum"].is_a?(Array) && !s["enum"].empty?)
      vals&.map { |v| json_type(v) }&.uniq
    end

    def json_type(v)
      case v
      when nil then "null"
      when true, false then "boolean"
      when Hash then "object"
      when Array then "array"
      when Integer then "integer"
      when JsonNumber then v.integral? ? "integer" : "number"
      when Float then v.finite? && v == v.to_i ? "integer" : "number"
      else "string"
      end
    end

    # Intersection of type sets (nil = unrestricted). integer is a subset of number.
    def meet(a, b)
      return a || b if a.nil? || b.nil?
      ex = ->(t) { t.include?("number") ? t | ["integer"] : t }
      r = ex[a] & ex[b]
      r -= ["integer"] if r.include?("number") && !(a.include?("integer") && b.include?("integer"))
      r.empty? ? nil : r # contradiction: give up on types, stay lossless
    end

    def check_profile_positions(parts)
      positions = parts.filter_map { |part| part["x-tacit-positional"] }
      first = positions.first
      conflict = positions.find { |value, _| value != first[0] }
      if conflict
        raise SchemaError.new(conflict[1], "conflicting positional declaration at #{first[1]}")
      end
      first
    end

    def intersect(parts)
      check_profile_positions(parts) if @profile
      out = {}
      parts.each do |p|
        out["type"] = meet(out["type"], p["type"]) if p["type"]
        %w[properties patternProperties].each do |kw|
          next unless p[kw].is_a?(Hash)
          out[kw] = (out[kw] || {}).merge(p[kw]) { |_, a, b| { "allOf" => [a, b] } }
        end
        %w[additionalProperties items].each do |kw|
          next unless p[kw].is_a?(Hash)
          out[kw] = out[kw] ? { "allOf" => [out[kw], p[kw]] } : p[kw]
        end
        out["prefixItems"] = true if p.key?("prefixItems")
        %w[title description x-tacit-positional x-tacit-schema-syntax positionalOutput positionalSeparator localFormatError].each do |key|
          out[key] = p[key] if !out.key?(key) && p.key?(key) # own first, then references, then allOf
        end
      end
      out.delete("type") if out["type"].nil?
      out
    end

    # anyOf/oneOf: united types; container keywords only if a single branch allows that shape.
    def union(branches)
      out = {}
      if @profile
        objects = branches.select { |branch| allows?(branch, "object") }
        positions = check_profile_positions(objects)
        out["x-tacit-positional"] = positions if positions && objects.size == 1
      end
      typed = branches.map { |b| b["type"] }
      out["type"] = typed.flatten.uniq if typed.none?(&:nil?)
      { "object" => %w[properties patternProperties additionalProperties],
        "array" => %w[items prefixItems] }.each do |t, kws|
        cands = branches.select { |b| allows?(b, t) } # must be the only branch of that shape
        cands.first.slice(*kws).each { |k, v| out[k] = v } if cands.size == 1
      end
      out
    end

    # Explicit "type" only; no type means any type.
    def types(s)
      t = s["type"]
      t = [t] if t.is_a?(String)
      t.is_a?(Array) && t.all?(String) && !t.empty? && !t.include?("any") ? t : []
    end

    def allows?(s, t)
      ts = types(s)
      ts.empty? || ts.include?(t) || (t == "integer" && ts.include?("number"))
    end

    def container?(s) = allows?(s, "object") || allows?(s, "array")

    def only?(s, t) = types(s) == [t]

    # What an empty block / key without value means.
    def empty_type(s)
      %w[object array string].find { |t| allows?(s, t) }
    end

    def prop_schema(s, key)
      props = s["properties"]
      return resolve(props[key]) if props.is_a?(Hash) && props.key?(key)
      pats = s["patternProperties"]
      if pats.is_a?(Hash)
        pats.each do |re, ps|
          return resolve(ps) if Regexp.new(re).match?(key)
        rescue RegexpError
          next
        end
      end
      ap = s["additionalProperties"]
      ap.is_a?(Hash) ? resolve(ap) : {}
    end

    # Check only the effective types used to decode, not JSON Schema assertions.
    def type_mismatch(value, schema, path = "")
      return [value, schema, path] unless allows?(schema, json_type(value))
      case value
      when Hash
        value.each do |key, child|
          pointer = key.to_s.gsub("~", "~0").gsub("/", "~1")
          mismatch = type_mismatch(child, prop_schema(schema, key), "#{path}/#{pointer}")
          return mismatch if mismatch
        end
      when Array
        item = item_schema(schema)
        value.each_with_index do |child, index|
          mismatch = type_mismatch(child, item, "#{path}/#{index}")
          return mismatch if mismatch
        end
      end
      nil
    end

    def positional_fields(schema)
      annotation = schema["x-tacit-positional"]
      return unless annotation
      fields, pointer = annotation
      fail_at = ->(detail) { raise SchemaError.new(pointer, detail) }
      unless fields.is_a?(Array) && fields.length >= 2 && fields.all?(String)
        fail_at.call("expected an array of at least two property names")
      end
      fail_at.call("property names must be distinct") unless fields.uniq.length == fields.length
      fail_at.call("effective schema must allow only object") unless only?(schema, "object")
      fields.each do |key|
        fail_at.call("unknown property #{JSON.generate(key)}") unless schema["properties"]&.key?(key)
        if container?(prop_schema(schema, key))
          fail_at.call("property #{JSON.generate(key)} must disallow containers")
        end
      end
      fields
    end

    def item_schema(s)
      return {} if s.key?("prefixItems") || !s["items"].is_a?(Hash)
      resolve(s["items"])
    end

    def scalar?(v)
      v.nil? || v == true || v == false || v.is_a?(Numeric) || v.is_a?(String)
    end

    def wrap_list?(item)
      !allows?(item, "string") && !container?(item)
    end

    # Type names never contain "#", "/" or ":", so such a word is a reference.
    def schema_ref_word?(word)
      !word.start_with?('"', "[", "{", "(") && word.match?(%r{[#/:]})
    end

    def simple_list_word?(text)
      !text.empty? && !text.start_with?('"', "[", "{", "(") && !text.match?(/[ \x00-\x1f\x7f]/)
    end

    def edge_whitespace?(text)
      text.match?(/\A#{PROTECTED_WHITESPACE}|#{PROTECTED_WHITESPACE}\z/)
    end

    def comma_list_word?(text)
      !edge_whitespace?(text) && !text.start_with?(",") && !text.end_with?(",") &&
        !text.include?(", ") && !text.include?('"') && simple_list_word?(text.delete(" "))
    end

    def simple_list_schema?(schema)
      allows?(schema, "array") && !allows?(schema, "object") && !allows?(schema, "string")
    end

    def simple_map_key?(text)
      simple_list_word?(text) && !PROTECTED_WHITESPACE.match?(text) && !text.start_with?("#") &&
        text != "-" && !(text.length > 1 && text.end_with?(":"))
    end

    def bare_assignment_key?(text)
      simple_map_key?(text) && !text.include?("=")
    end

    def bare_map_key(text)
      text.length > 1 ? text.delete_suffix(":") : text
    end

    def assignment_pairs(text, minimum, line: nil, diagnose_first: false)
      return unless text.include?("=")
      pairs = []
      until text.empty?
        diagnose = line && (diagnose_first || !pairs.empty?)
        if text.start_with?('"')
          match = /\A#{JSON_STRING_TOKEN}/.match(text)
          return unless match
          separator = match.end(0)
          if text[separator] != "="
            if diagnose && text[separator..].match?(/\A +=/)
              raise Error, "line #{line}: #{Bracketed::SPACED_EQUALS_HINT}"
            end
            return
          end
          key = Tacit.parse_json_string(match[0])
        else
          separator = text.index("=")
          return unless separator
          key = text[0...separator]
          unless bare_assignment_key?(key)
            trimmed = key.sub(/ +\z/, "")
            if diagnose && trimmed != key && bare_assignment_key?(trimmed)
              raise Error, "line #{line}: #{Bracketed::SPACED_EQUALS_HINT}"
            end
            return
          end
        end
        rest = text[(separator + 1)..]
        if diagnose && rest.start_with?(" ")
          raise Error, "line #{line}: #{Bracketed::SPACED_EQUALS_HINT}"
        end
        if rest.start_with?('"')
          match = /\A#{JSON_STRING_TOKEN}(?= |\z)/.match(rest)
          return unless match
          token = match[0]
          text = rest[token.length..].sub(/\A +/, "")
        elsif rest.start_with?("[", "{", "(")
          boundary = Bracketed.boundary(rest) || Tacit.json_container_at(rest)&.[](1)
          return unless boundary && (boundary == rest.length || rest[boundary] == " ")
          token = rest[0...boundary]
          text = rest[boundary..].sub(/\A +/, "")
        else
          token, _, text = rest.partition(" ")
          return unless simple_list_word?(token)
          text = text.sub(/\A +/, "")
        end
        pairs << [key, token]
      end
      pairs if pairs.length >= minimum
    rescue JSON::ParserError
      nil
    end

    def marker?(text) = text == "-" || text.start_with?("- ")

    # Does the root schema declare "$schema" as a property (e.g. a meta-schema)?
    def schema_key_is_data?
      props = resolve(@root)["properties"]
      props.is_a?(Hash) && props.key?("$schema")
    end

    # "- key value" (object starting on the marker line) is only used where the
    # item can't be a string, so a raw token after "- " is a key, never text.
    def compact?(is) = allows?(is, "object") && !allows?(is, "string")

    # Token that reads as a non-string scalar under schema s.
    def boolean_value(token, schema)
      return unless allows?(schema, "boolean")
      return true if token == "true"
      return false if token == "false"
      return if allows?(schema, "string")
      return true if token == "yes" || token == "on"
      return false if token == "no" || token == "off"
    end

    def literal_for?(tok, s)
      (tok == "null" && allows?(s, "null")) ||
        !boolean_value(tok, s).nil? ||
        (tok.match?(NUM) && allows?(s, "integer"))
    end
  end

  # --------------------------------------------------------------- encoder
  class Encoder
    include SchemaUtil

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
        token = ref.empty? || PROTECTED_WHITESPACE.match?(ref) || ref.match?(/[\x00-\x1f\x7f]/) || ref.start_with?('"', '#') ? JSON.generate(ref) : ref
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
      return true if str.match?(/[\x00-\x1f\x7f]/) # newlines, tabs, control chars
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
      quote = k.empty? || (PROTECTED_WHITESPACE.match?(k) || k.match?(/[\x00-\x1f\x7f]/)) || k.start_with?('"', "#", "[", "{", "(") || k == "-" ||
              k.include?("=") || (k.length > 1 && k.end_with?(":")) # "a:" would read as key "a" with the optional colon
      quote ? JSON.generate(k) : k
    end
  end

  # --------------------------------------------------------------- decoder
  class Decoder
    include SchemaUtil

    # text = nil for blank and comment lines; comment = line starts with "#"
    Line = Struct.new(:no, :indent, :text, :raw, :comment, :inline_comment, :comment_owner)

    attr_reader :schema_ref, :comments, :layout_anchors, :multiline_values

    def initialize(schema, registry: [], draft: nil, track_layout: false, exact_numbers: false, strict: false)
      init_schema(schema, registry, draft, strict: strict)
      @track_layout = track_layout
      @exact_numbers = exact_numbers
    end

    def decode(src)
      control = nil
      src.each_line.with_index(1) do |raw, line|
        body = raw.delete_suffix("\r\n").delete_suffix("\n")
        offset = body.index(/[\x00-\x08\x0b-\x1f\x7f]/)
        if offset
          control = [line, offset, raw]
          break
        end
      end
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
      @lines = scan_lines(src)
      if @track_layout
        @comments = {}
        comment_owners = {}
        @lines.each do |line|
          (1..line.raw.count("\n")).each { |offset| comment_owners[line.no + offset] = line.no }
        end
        scan_lines(src, multiline_json: false).each do |line|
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
      src.each_line.with_index(1) do |raw, line|
        break if (control && line > control[0]) || (last_line && line > last_line)
        tab = raw.index("\t")
        break if control && line == control[0] && tab && tab > control[1]
        next unless tab && !@text_block_lines[line] && tab < (Tacit.line_comment_offset(raw) || raw.length)
        raise TabError.new(line, tab + 1)
      end
      if control
        line, offset, raw = control
        literal = @text_block_lines[line] || offset >= (Tacit.line_comment_offset(raw) || raw.length)
        raise ControlError.new(line, offset + 1, raw[offset].ord, literal: literal)
      end
    end

    private

    def scan_lines(source, multiline_json: true, number: 1)
      lines = []
      start = 0
      while start <= source.length
        newline = source.index("\n", start)
        finish = newline || source.length
        first = source[start...finish]
        indent = first[/\A */].length
        comment = first[indent] == "#"
        inline_comment = comment ? nil : Tacit.line_comment_offset(first)
        folded = multiline_json && newline && !comment ? multiline_container(source, start, finish) : nil
        finish = folded[0] if folded
        raw = source[start...finish].sub(/[ \r]+\z/, "")
        text = folded ? folded[1] : raw[indent...inline_comment]&.sub(/ +\z/, "")
        lines << Line.new(number, indent, text.nil? || text.empty? || comment ? nil : text, raw, comment, inline_comment)
        number += raw.count("\n") + 1
        start = finish + 1
      end
      lines
    end

    def multiline_container(source, start, finish)
      stack = []
      chunks = []
      continued = false

      loop do
        raw = source[start...finish].sub(/\r\z/, "")
        line = raw[0...Tacit.line_comment_offset(raw)].sub(/ +\z/, "")
        depth = line[/\A[ \t]*/].length
        active = stack.last
        if active && !line.empty? && depth < active[0] + (line[depth] == active[1] ? 0 : 1)
          return
        end

        return if active && stack.length == 1 && chunks.length == 1 && depth == active[0] &&
          line[depth..].start_with?(active[1] + " ") && !line.include?("=")

        line.scan(/(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|[\[\]{}()]/) do
          match = Regexp.last_match
          token = match[0]
          if token.start_with?('"')
            return if !stack.empty? && (token.length == 1 || !token.end_with?('"'))
          elsif (close = Bracketed::DELIMITERS[token])
            index = match.begin(0)
            stack << [depth, close] if !stack.empty? || index.zero? || [" ", "="].include?(line[index - 1])
          elsif !stack.empty? && token != stack.pop[1]
            return
          end
        end
        chunks << line[depth..] unless line.empty?

        # Keep logical line breaks until the typer selects container syntax.
        return continued ? [finish, chunks.join("\n")] : nil if stack.empty?
        return if finish == source.length
        continued = true
        start = finish + 1
        finish = source.index("\n", start) || source.length
      end
    end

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

    def split_key(l)
      text = l.text
      if text.start_with?('"')
        len = json_string_length(text, l)
        key = Tacit.parse_json_string(text[0, len])
        rest = text[len..]
        rest = rest[1..] if rest.start_with?(":") # optional colon: "a b": x
      else
        key, sep, rest = text.partition(" ")
        rest = sep.empty? ? "" : " " + rest
        raise Error, "line #{l.no}: #{Bracketed::SPACED_EQUALS_HINT}" if key.end_with?("=") && rest.start_with?(" ")
        raise Error, "line #{l.no}: quote object keys containing =" if key.include?("=")
        key = key[0...-1] if key.length > 1 && key.end_with?(":") # optional colon: name: x
      end
      raise Error, "line #{l.no}: #{Bracketed::SPACED_EQUALS_HINT}" if rest.match?(/\A(?: +=|= +)/)
      raise Error, "line #{l.no}: expected space after key" unless rest.empty? || rest.start_with?(" ")
      [key, rest.empty? ? nil : rest.sub(/\A +/, "")]
    rescue JSON::ParserError => error
      raise Error, "line #{l.no}: invalid quoted key: #{error.message}"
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

    # Positional values first, then key=value pairs, as with named arguments.
    # Returns [words, pairs]; nil if the text holds an unquoted word that is
    # neither a plain token nor part of a well-formed assignment tail.
    def positional_split(text, line, allow_commas: false)
      if allow_commas
        comma = comma_separated_tokens(text, line, positional: true)
        return [comma, [], true] if comma
      end
      words = []
      until text.empty?
        if (pairs = assignment_pairs(text, 1))
          return [words, pairs]
        end
        if text.start_with?('"')
          length = json_string_length(text, line)
          word = text[0, length]
          raise Error, "line #{line.no}: invalid quoted positional value" unless QUOTED_JSON_STRING.match?(word)
          raise Error, "line #{line.no}: expected space after quoted value" if length < text.length && text[length] != " "
        else
          length = text.index(" ") || text.length
          word = text[0, length]
          return unless simple_list_word?(word)
          if word.include?("=")
            raise Error, "line #{line.no}: positional value after a named value, or quote #{word.inspect}"
          end
        end
        words << word
        text = text[length..].sub(/\A +/, "")
      end
      [words, []]
    end

    def comma_separated_tokens(text, line, positional: false)
      kind = positional ? "positional" : "list"
      separator = positional ? /(?<![^ =])#{JSON_STRING_TOKEN}|=(?=[\[{(])|, / : /(?<![^ ])#{JSON_STRING_TOKEN}|, /
      words = []
      start = 0
      assignment_end = 0
      text.scan(separator) do
        match = Regexp.last_match
        next if match.begin(0) < assignment_end
        if match[0] == "="
          assignment_end = Bracketed.boundary(text, match.end(0)) || match.end(0)
          next
        end
        next unless match[0] == ", "
        words << text[start...match.begin(0)]
        start = match.end(0)
        raise Error, "line #{line.no}: use one space after a #{kind} comma" if text[start] == " "
      end
      unless words.empty?
        words << text[start..]
        unless words.all? { |word| QUOTED_JSON_STRING.match?(word) || (comma_list_word?(word) && (!positional || !word.include?("="))) }
          item = positional ? "positional value" : "list item"
          raise Error, "line #{line.no}: invalid comma-separated #{item}"
        end
        return words
      end
      nil
    end

    def inline_list_tokens(text, line)
      comma = comma_separated_tokens(text, line)
      return comma if comma
      tokens = simple_list_tokens(text, line)
      if tokens&.any? { |word| word.start_with?(",") || word.end_with?(",") }
        raise Error, "line #{line.no}: leading or trailing comma in inline list item"
      end
      tokens
    end

    def simple_list_tokens(text, line, allow_bracketed_containers: false)
      words = []
      until text.empty?
        if text.start_with?('"')
          length = json_string_length(text, line)
          if length < text.length && text[length] != " "
            raise Error, "line #{line.no}: expected space after quoted list item"
          end
        elsif allow_bracketed_containers && text.start_with?("[", "{", "(")
          length = Bracketed.boundary(text) || Tacit.json_container_at(text)&.[](1)
          return unless length && (length == text.length || text[length] == " ")
        else
          length = text.index(" ") || text.length
          return unless simple_list_word?(text[0, length])
        end
        words << text[0, length]
        text = text[length..].sub(/\A +/, "")
      end
      words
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
        rest = l.text == "-" ? nil : l.text[2..]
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
                  scan_lines(line.raw, multiline_json: false, number: line.no)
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
    def table_header?(l)
      !l.text.start_with?('"') && l.text.match?(/\A[^#{PROTECTED_WHITESPACE.source[1...-1]}=]+ {2,}[^#{PROTECTED_WHITESPACE.source[1...-1]}]/u)
    end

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

    def table_keys(line)
      cells(line).map do |key|
        if key.start_with?('"')
          Tacit.parse_json_string(key)
        elsif key.include?("=")
          raise Error, "line #{line.no}: quote object keys containing ="
        else
          key
        end
      end
    rescue JSON::ParserError
      raise Error, "line #{line.no}: invalid quoted table key"
    end

    def cells(l)
      text = l.text
      out = []
      until text.empty?
        if text.start_with?('"')
          len = json_string_length(text, l)
          out << text[0, len]
          text = text[len..]
          raise Error, "line #{l.no}: need 2 spaces between cells" unless text.empty? || text.start_with?("  ")
        else
          boundary = Bracketed.boundary(text) || Tacit.json_container_at(text)&.[](1)
          idx = if boundary && (boundary == text.length || text[boundary, 2] == "  ")
                  boundary
                else
                  text.index(/ {2,}/) || text.length
                end
          out << text[0, idx]
          text = text[idx..]
        end
        text = text.sub(/\A +/, "")
      end
      out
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

    def json_string_length(text, l)
      i = 1
      while i < text.length
        case text[i]
        when "\\" then i += 2
        when '"' then return i + 1
        else i += 1
        end
      end
      raise Error, "line #{l.no}: unterminated string"
    end
  end
end
