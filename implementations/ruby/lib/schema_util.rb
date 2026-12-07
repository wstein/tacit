# frozen_string_literal: true

module Tacit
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
    ALL_TYPES = GeneratedSyntax::SCHEMA_TYPES

    def init_schema(schema, registry = [], draft = nil, strict: false)
      @patterns = {}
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
      roots = [schema, *registry.map { |entry| entry.is_a?(Array) ? entry[1] : entry }]
      discover_references(roots)
      install_profile(schema) if @profile
      visited = {}.compare_by_identity
      roots.each { |node| check_references(node, [], visited, strict: strict) }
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
      target = segments.reduce(document) { |node, key| pointer_child(node, key) }
      return unless target.is_a?(Hash) && target.equal?(relative.reduce(imported) { |node, key| pointer_child(node, key) })

      index_pointer_target(document, segments, target)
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
        each_schema_child(node) { |child, segments| index(child, base, draft, path + segments) }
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

    def discover_references(roots)
      loop do
        indexed = @base.size
        visited = {}.compare_by_identity
        roots.each { |node| check_references(node, [], visited, strict: false, discover: true) }
        break if @base.size == indexed
      end
    end

    def check_references(node, path, visited, strict:, discover: false)
      return unless node.is_a?(Hash) && !visited.key?(node)

      visited[node] = true
      check_annotations(node, path) if strict
      if !discover && (patterns = node["patternProperties"]).is_a?(Hash)
        patterns.each_key { |name| compile_pattern(name, path + ["patternProperties", name]) }
      end
      %w[$ref $dynamicRef].each do |keyword|
        ref = node[keyword]
        next unless ref.is_a?(String)

        target = lookup_reference(ref, node)
        if strict && ref.start_with?("#") && !target.is_a?(Hash) && target != true && target != false
          raise SchemaError.new(schema_pointer(path + [keyword]), "unresolved local schema reference #{JSON.generate(ref)}")
        end
        check_references(target, @schema_paths.fetch(target, []), visited, strict: strict, discover: discover)
      end
      each_schema_child(node) do |child, segments|
        check_references(child, path + segments, visited, strict: strict, discover: discover)
      end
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
      index_pointer_target(doc, segments, target) if target.is_a?(Hash)
      target
    end

    # Only a known schema node can establish scope on the path to a target.
    def index_pointer_target(document, segments, target)
      return if @base.key?(target)

      context = document
      segments.reduce(document) do |node, key|
        child = pointer_child(node, key)
        context = child if @base.key?(child)
        child
      end
      path = @schema_paths.fetch(document, []) + segments
      index(target, @base.fetch(context, ""), @draft[context], path)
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
      if part["patternProperties"].is_a?(Hash)
        parent = @schema_paths.fetch(s, []) + ["patternProperties"]
        part["patternPaths"] = part["patternProperties"].to_h { |pattern, _| [pattern, parent + [pattern]] }
      end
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
        out["patternPaths"] = p["patternPaths"].merge(out.fetch("patternPaths", {})) if p["patternPaths"]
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
      { "object" => %w[properties patternProperties patternPaths additionalProperties],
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

    def compile_pattern(pattern, path)
      @patterns[pattern] ||= PatternProperties.compile(pattern, schema_pointer(path))
    end

    def prop_schema(s, key)
      props = s["properties"]
      return resolve(props[key]) if props.is_a?(Hash) && props.key?(key)
      pats = s["patternProperties"]
      if pats.is_a?(Hash)
        pats.each do |re, ps|
          path = s.fetch("patternPaths", {}).fetch(re, ["patternProperties", re])
          return resolve(ps) if compile_pattern(re, path).match?(key)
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

    def simple_list_schema?(schema)
      allows?(schema, "array") && !allows?(schema, "object") && !allows?(schema, "string")
    end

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
end
