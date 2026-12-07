defmodule Tacit.Schema do
  @moduledoc false
  alias Tacit.{Number, Object, PatternProperties}

  defmodule Location do
    @moduledoc false
    defstruct [:node, :base, :draft, path: []]
  end

  defstruct [
    :locations,
    :documents,
    :anchors,
    :root_base,
    :dynamic_root_base,
    :format_trace,
    :strict,
    overlays: nil,
    data_path: []
  ]

  @types Enum.sort(Tacit.GeneratedSyntax.schema_types())
  @schema_forms Tacit.GeneratedSyntax.schema_forms()
  @dictionaries ~w(properties patternProperties $defs definitions dependentSchemas dependencies)
  @children ~w(additionalProperties items prefixItems allOf anyOf oneOf not if then else contains
               propertyNames unevaluatedItems unevaluatedProperties additionalItems contentSchema)

  @doc "Return the bundled lite meta-schema for reading Tacit schema documents."
  def meta_light do
    :tacit
    |> :code.priv_dir()
    |> Path.join("meta_light.schema.json")
    |> File.read!()
    |> Tacit.JSON.decode!()
  end

  def root(node, options \\ []) do
    draft = draft_version(options[:draft])

    base =
      Enum.find_value(Keyword.get(options, :registry, []), "tacit-internal://schema/root", fn
        [name, value] when is_binary(name) and value == node ->
          document(uri("tacit-internal://schema/root", name))

        _ ->
          nil
      end)

    initial = %Location{base: base, draft: draft}
    root = child(initial, node)
    profile? = Object.get(node, "x-tacit-profile", :absent) != :absent
    {documents, anchors} = index(root, {%{root.base => root}, %{}}, options[:strict], profile?)

    {documents, anchors, registry_roots} =
      options
      |> Keyword.get(:registry, [])
      |> Enum.with_index()
      |> Enum.reduce({documents, anchors, []}, fn
        {[name, target], _}, acc when is_binary(name) and is_binary(target) ->
          acc

        {entry, position}, {documents, anchors, roots} ->
          {alias_uri, node} =
            case entry do
              [name, value] when is_binary(name) -> {document(uri(root.base, name)), value}
              _ -> {nil, entry}
            end

          base = alias_uri || "tacit-internal://schema/registry/#{position}"
          registry_root = child(%{initial | base: base}, node)

          {documents, anchors} =
            index(registry_root, {documents, anchors}, options[:strict], profile?)

          documents =
            if alias_uri do
              canonical = Map.get(documents, registry_root.base, registry_root)
              register(documents, alias_uri, canonical, profile?)
            else
              documents
            end

          {documents, anchors, [registry_root | roots]}
      end)

    documents =
      Enum.reduce(Keyword.get(options, :registry, []), documents, fn
        [name, target], result when is_binary(name) and is_binary(target) ->
          case documents[document(uri(root.base, target))] do
            nil -> result
            canonical -> register(result, document(uri(root.base, name)), canonical, profile?)
          end

        _, result ->
          result
      end)

    schema = %__MODULE__{
      locations: [root],
      documents: documents,
      anchors: anchors,
      root_base: root.base,
      dynamic_root_base: root.base,
      strict: options[:strict]
    }

    roots = [root | Enum.reverse(registry_roots)]
    schema = discover_reference_targets(schema, roots)
    schema = if profile?, do: install_profile(schema, root), else: schema
    {schema, _visited} = walk_reference_roots(schema, roots, false)
    schema
  end

  defp discover_reference_targets(schema, roots) do
    {discovered, _visited} = walk_reference_roots(schema, roots, true)

    if discovered.documents == schema.documents and discovered.anchors == schema.anchors,
      do: discovered,
      else: discover_reference_targets(discovered, roots)
  end

  defp walk_reference_roots(schema, roots, discover?) do
    Enum.reduce(roots, {schema, MapSet.new()}, fn root, state ->
      index_reference_targets(root, state, discover?)
    end)
  end

  defp index(location, {documents, anchors}, strict, profile?, validate? \\ true) do
    if strict, do: check_annotations!(location)

    if validate? do
      location.node
      |> Object.get("patternProperties", nil)
      |> object_entries()
      |> Enum.each(fn {pattern, _} -> compile_pattern(location, pattern) end)
    end

    {documents, anchors} =
      case identifier(location) do
        nil ->
          {documents, anchors}

        id ->
          case URI.parse(id).fragment do
            name when is_binary(name) and name != "" ->
              {documents, Map.put(anchors, location.base <> "#" <> name, location)}

            _ ->
              {register(documents, location.base, location, profile?), anchors}
          end
      end

    anchors =
      Enum.reduce(["$anchor", "$dynamicAnchor"], anchors, fn keyword, result ->
        case Object.get(location.node, keyword, nil) do
          name when is_binary(name) -> Map.put(result, location.base <> "#" <> name, location)
          _ -> result
        end
      end)

    Enum.reduce(children(location.node), {documents, anchors}, fn {segments, node}, registry ->
      index(child(location, node, segments), registry, strict, profile?, validate?)
    end)
  end

  def profile_selection?(schema) do
    schema.overlays != nil or
      Enum.any?(schema.documents, fn {_, location} ->
        Object.get(location.node, "x-tacit-profile", :absent) != :absent
      end)
  end

  def assert_profile_selection!(schema, reference) do
    address = uri(schema.root_base, reference)
    fragment = URI.parse(address).fragment
    selected = if fragment in [nil, ""], do: schema.documents[document(address)]

    selected_profile? =
      selected && Object.get(selected.node, "x-tacit-profile", :absent) != :absent

    if (schema.overlays != nil || selected_profile?) && List.first(schema.locations) != selected do
      Tacit.Error.schema!(
        "/$schema",
        "header and supplied schema must select the same reading profile"
      )
    end
  end

  defp register(documents, key, location, profile?) do
    existing = documents[key]

    if profile? && existing && existing.node != location.node do
      Tacit.Error.schema!("/allOf/0/$ref", "duplicate schema resource ID " <> key)
    end

    Map.put_new(documents, key, location)
  end

  defp install_profile(schema, root) do
    annotation = Object.get(root.node, "x-tacit-profile", nil)
    allowed = ~w($schema $id id $comment title description allOf x-tacit-profile x-tacit-format)

    Enum.each(object_entries(root.node), fn {key, _} ->
      unless key in allowed do
        Tacit.Error.schema!(
          schema_pointer([key]),
          "a reading profile cannot add schema assertions"
        )
      end
    end)

    reading = Object.get(annotation, "reading", nil)

    unless object_entries(annotation) |> length() == 1 and object_node?(reading) do
      Tacit.Error.schema!("/x-tacit-profile", "expected a reading overlay map")
    end

    reference =
      case Object.get(root.node, "allOf", nil) do
        [branch] ->
          case object_entries(branch) do
            [{"$ref", ref}] when is_binary(ref) and ref != "" -> ref
            _ -> nil
          end

        _ ->
          nil
      end

    unless reference && URI.parse(reference).fragment in [nil, ""] do
      Tacit.Error.schema!("/allOf", "expected one reference to a schema resource root")
    end

    imported = schema.documents[document(uri(root.base, reference))]

    unless imported && object_node?(imported.node) do
      Tacit.Error.schema!("/allOf/0/$ref", "imported schema resource is missing")
    end

    if Object.get(imported.node, "x-tacit-profile", :absent) != :absent do
      Tacit.Error.schema!("/allOf/0/$ref", "cannot import a reading profile")
    end

    if imported.draft != root.draft do
      Tacit.Error.schema!("/allOf/0/$ref", "profile and imported schema must use the same draft")
    end

    targets = profile_targets(imported, [], %{}, imported, schema)

    overlays =
      Map.new(object_entries(reading), fn {path, overlay} ->
        pointer = schema_pointer(["x-tacit-profile", "reading", path])
        target = targets[path]

        unless target do
          Tacit.Error.schema!(pointer, "overlay pointer must select a schema object")
        end

        fields =
          case object_entries(overlay) do
            [{"x-tacit-positional", value}] -> value
            _ -> Tacit.Error.schema!(pointer, "expected only x-tacit-positional")
          end

        existing = Object.get(target.node, "x-tacit-positional", :absent)

        if existing != :absent && existing != fields do
          declaration = schema_pointer(target.path ++ ["x-tacit-positional"])
          Tacit.Error.schema!(pointer, "conflicting positional declaration at " <> declaration)
        end

        {target, {fields, pointer <> "/x-tacit-positional"}}
      end)

    schema = %{schema | overlays: overlays, dynamic_root_base: imported.base}
    Enum.each(overlays, fn {target, _} -> positional_fields(%{schema | locations: [target]}) end)
    schema
  end

  defp profile_targets(location, path, targets, imported, schema) do
    pointer = schema_pointer(path)

    if object_node?(location.node) and not Map.has_key?(targets, pointer) do
      targets =
        Enum.reduce(children(location.node), Map.put(targets, pointer, location), fn
          {segments, node}, result ->
            profile_targets(
              child(location, node, segments),
              path ++ segments,
              result,
              imported,
              schema
            )
        end)

      Enum.reduce(["$ref", "$dynamicRef"], targets, fn keyword, result ->
        reference = Object.get(location.node, keyword, nil)

        case profile_reference(schema, imported, location, reference) do
          {target, relative} -> profile_targets(target, relative, result, imported, schema)
          nil -> result
        end
      end)
    else
      targets
    end
  end

  defp profile_reference(schema, imported, source, reference) when is_binary(reference) do
    address = uri(source.base, reference)
    fragment = URI.decode(URI.parse(address).fragment || "")
    depth = length(imported.path)

    with "/" <> path <- fragment,
         %Location{} = resource <- schema.documents[document(address)],
         %Location{} = target <- pointer(resource, path, schema.documents),
         true <- object_node?(target.node) and Enum.take(target.path, depth) == imported.path,
         relative = Enum.drop(target.path, depth),
         ^target <- pointer_location(imported, relative, schema.documents) do
      if schema.strict, do: check_annotation_tree!(target)
      {target, relative}
    else
      _ -> nil
    end
  end

  defp profile_reference(_, _, _, _), do: nil

  defp object_node?(%Object{}), do: true
  defp object_node?(node), do: is_map(node) and not is_struct(node)

  defp object_entries(%Object{entries: entries}), do: entries
  defp object_entries(node) when is_map(node) and not is_struct(node), do: Map.to_list(node)
  defp object_entries(_), do: []

  @known_annotations Tacit.GeneratedSyntax.schema_annotations()

  defp check_annotations!(location) do
    entries =
      case location.node do
        %Object{entries: entries} -> entries
        map when is_map(map) -> Map.to_list(map)
        _ -> []
      end

    Enum.each(entries, fn {key, value} ->
      if is_binary(key) and String.starts_with?(key, "x-tacit-") and key not in @known_annotations do
        Tacit.Error.schema!(schema_pointer(location.path ++ [key]), "unknown Tacit annotation")
      end

      if key == "x-tacit-schema-syntax" and value not in Tacit.GeneratedSyntax.schema_forms() do
        Tacit.Error.schema!(
          schema_pointer(location.path ++ [key]),
          "expected a recognized Tacit schema shorthand"
        )
      end
    end)
  end

  defp schema_pointer(path) do
    Enum.map_join(path, fn segment ->
      "/" <> (segment |> String.replace("~", "~0") |> String.replace("/", "~1"))
    end)
  end

  defp check_annotation_tree!(location) do
    check_annotations!(location)

    Enum.each(children(location.node), fn {segments, node} ->
      check_annotation_tree!(child(location, node, segments))
    end)
  end

  defp children(node) do
    dictionaries =
      Enum.flat_map(@dictionaries, fn keyword ->
        case Object.get(node, keyword, nil) do
          %Object{entries: entries} -> for {key, value} <- entries, do: {[keyword, key], value}
          map when is_map(map) -> for {key, value} <- map, do: {[keyword, key], value}
          _ -> []
        end
      end)

    dictionaries ++
      Enum.flat_map(@children, fn keyword ->
        case Object.get(node, keyword, nil) do
          nil ->
            []

          values when is_list(values) ->
            for {value, index} <- Enum.with_index(values),
                do: {[keyword, Integer.to_string(index)], value}

          value ->
            [{[keyword], value}]
        end
      end)
  end

  defp child(parent, node, segments \\ []) do
    location = %Location{
      node: node,
      base: parent.base,
      path: parent.path ++ segments,
      draft: draft_version(Object.get(node, "$schema", nil)) || parent.draft
    }

    case identifier(location) do
      nil ->
        location

      id ->
        case URI.parse(id).fragment do
          name when is_binary(name) and name != "" -> location
          _ -> %{location | base: document(uri(location.base, id))}
        end
    end
  end

  defp identifier(%Location{node: node, draft: draft}) do
    key = if draft == 4 or draft == 3, do: "id", else: "$id"

    case Object.get(node, key, nil) do
      id when is_binary(id) -> id
      _ -> nil
    end
  end

  defp draft_version(value) when is_binary(value) do
    case Regex.run(~r/draft-0?([3467])\b/, value) do
      [_, version] ->
        String.to_integer(version)

      _ ->
        cond do
          String.contains?(value, "2019-09") -> 2019
          String.contains?(value, "2020-12") -> 2020
          true -> nil
        end
    end
  end

  defp draft_version(value) when is_integer(value), do: value
  defp draft_version(_), do: nil

  defp uri(base, "#" <> _ = fragment), do: document(base) <> fragment

  defp uri(base, reference) do
    base |> URI.merge(reference) |> URI.to_string()
  rescue
    ArgumentError -> reference
  end

  defp document(reference), do: reference |> String.split("#", parts: 2) |> hd()

  def get(value, key, default \\ nil)

  def get(%__MODULE__{} = schema, key, default) do
    Enum.reduce_while(sources(schema), default, fn location, _ ->
      case Object.get(location.node, key, :absent) do
        :absent -> {:cont, default}
        value -> {:halt, value}
      end
    end)
  end

  def get(value, key, default), do: Object.get(value, key, default)

  def syntax(%__MODULE__{} = schema) do
    Enum.find_value(sources(schema), fn location ->
      value = Object.get(location.node, "x-tacit-schema-syntax", nil)
      if value in @schema_forms, do: value
    end)
  end

  def types(%__MODULE__{} = schema), do: types(schema, MapSet.new())

  defp types(schema, seen) do
    if MapSet.member?(seen, schema.locations) do
      @types
    else
      seen = MapSet.put(seen, schema.locations)

      sources(schema)
      |> Enum.map(&source_types(&1, schema, seen))
      |> Enum.reject(&is_nil/1)
      |> intersect()
    end
  end

  defp intersect([]), do: @types
  defp intersect([single]), do: single

  defp intersect(variants) do
    common =
      Enum.filter(@types, fn type ->
        Enum.all?(variants, &(type in &1 or (type == "integer" and "number" in &1)))
      end)

    common =
      if "number" in common and Enum.any?(variants, &("integer" not in &1)),
        do: common -- ["integer"],
        else: common

    if common == [], do: @types, else: common
  end

  defp source_types(location, schema, seen) do
    case Object.get(location.node, "type", nil) do
      names when is_list(names) and names != [] ->
        names

      name when is_binary(name) ->
        [name]

      _ ->
        values =
          case Object.get(location.node, "const", :absent) do
            :absent -> Object.get(location.node, "enum", nil)
            literal -> [literal]
          end

        branches = variants(location)

        cond do
          is_list(values) and values != [] ->
            values |> Enum.map(&kind/1) |> Enum.uniq()

          branches != [] ->
            Enum.flat_map(variant_locations(location), &types(%{schema | locations: [&1]}, seen))
            |> Enum.uniq()

          true ->
            nil
        end
    end
  end

  defp variants(location) do
    case Object.get(location.node, "anyOf", Object.get(location.node, "oneOf", [])) do
      values when is_list(values) -> values
      _ -> []
    end
  end

  defp variant_locations(location) do
    keyword =
      if Object.get(location.node, "anyOf", :absent) == :absent, do: "oneOf", else: "anyOf"

    for {node, index} <- Enum.with_index(variants(location)),
        do: child(location, node, [keyword, Integer.to_string(index)])
  end

  defp sources(schema), do: Enum.flat_map(schema.locations, &resolve(&1, schema, MapSet.new()))

  defp resolve(location, environment, seen) do
    if MapSet.member?(seen, location) do
      []
    else
      seen = MapSet.put(seen, location)
      reference = Object.get(location.node, "$ref", nil)
      dynamic = Object.get(location.node, "$dynamicRef", nil)

      inherited =
        cond do
          is_binary(reference) -> resolve_target(environment, location, reference, false, seen)
          is_binary(dynamic) -> resolve_target(environment, location, dynamic, true, seen)
          true -> []
        end

      cond do
        is_binary(reference) and is_integer(location.draft) and location.draft <= 7 ->
          inherited

        is_binary(reference) and is_nil(location.draft) and is_binary(identifier(location)) ->
          []

        true ->
          intersections = Object.get(location.node, "allOf", [])

          [
            location
            | inherited ++
                Enum.flat_map(
                  List.wrap(intersections) |> Enum.with_index(),
                  fn {node, index} ->
                    resolve(
                      child(location, node, ["allOf", Integer.to_string(index)]),
                      environment,
                      seen
                    )
                  end
                )
          ]
      end
    end
  end

  defp resolve_target(environment, source, reference, dynamic, seen) do
    target = reference_target(environment, source, reference, dynamic)
    if target, do: resolve(target, environment, seen), else: []
  end

  defp reference_target(environment, source, reference, dynamic) do
    address = uri(source.base, reference)
    base = document(address)

    fragment = URI.parse(address).fragment || ""
    decoded = URI.decode(fragment)

    if !environment.strict or not String.starts_with?(reference, "#") or
         (String.valid?(decoded) and not Regex.match?(~r/%(?![0-9A-Fa-f]{2})/, fragment)) do
      fragment_target(environment, base, decoded, dynamic)
    end
  end

  defp fragment_target(environment, base, fragment, dynamic) do
    case fragment do
      "" -> environment.documents[base]
      "/" <> path -> pointer_target(environment, base, path)
      name -> anchor(environment, base, name, dynamic)
    end
  end

  defp index_reference_targets(location, {schema, visited} = state, discover?) do
    if MapSet.member?(visited, location) do
      state
    else
      state =
        Enum.reduce(["$ref", "$dynamicRef"], {schema, MapSet.put(visited, location)}, fn
          keyword, state -> index_reference_target(location, keyword, state, discover?)
        end)

      Enum.reduce(children(location.node), state, fn {segments, node}, result ->
        index_reference_targets(child(location, node, segments), result, discover?)
      end)
    end
  end

  defp index_reference_target(location, keyword, {schema, visited} = state, discover?) do
    case Object.get(location.node, keyword, nil) do
      reference when is_binary(reference) ->
        environment = if discover?, do: %{schema | strict: false}, else: schema
        target = reference_target(environment, location, reference, keyword == "$dynamicRef")

        if not discover? and schema.strict == true and String.starts_with?(reference, "#") and
             (is_nil(target) or not (object_node?(target.node) or is_boolean(target.node))) do
          Tacit.Error.schema!(
            schema_pointer(location.path ++ [keyword]),
            "unresolved local schema reference " <> Tacit.JSON.encode!(reference)
          )
        end

        if target && not MapSet.member?(visited, target) do
          schema = index_resource(schema, target, discover?)
          index_reference_targets(target, {schema, visited}, discover?)
        else
          state
        end

      _ ->
        state
    end
  end

  defp index_resource(schema, location, discover?) do
    root = schema.documents[schema.root_base]
    profile? = Object.get(root.node, "x-tacit-profile", :absent) != :absent
    strict = not discover? and schema.strict == true

    {documents, anchors} =
      index(location, {schema.documents, schema.anchors}, strict, profile?, not discover?)

    %{schema | documents: documents, anchors: anchors}
  end

  defp pointer_target(environment, base, path) do
    target = pointer(environment.documents[base], path, environment.documents)
    if target && environment.strict, do: check_annotation_tree!(target)
    target
  end

  defp anchor(environment, base, name, dynamic) do
    target = environment.anchors[base <> "#" <> name]
    root_target = environment.anchors[environment.dynamic_root_base <> "#" <> name]

    if dynamic and not is_nil(target) and not is_nil(root_target) and
         Object.get(target.node, "$dynamicAnchor", nil) == name and
         Object.get(root_target.node, "$dynamicAnchor", nil) == name,
       do: root_target,
       else: target
  end

  defp pointer(nil, _, _), do: nil

  defp pointer(root, path, documents),
    do: pointer_location(root, pointer_segments(path), documents)

  defp pointer_segments(path) do
    path
    |> String.split("/")
    |> Enum.map(&(&1 |> String.replace("~1", "/") |> String.replace("~0", "~")))
  end

  defp pointer_location(current, [], _), do: current

  defp pointer_location(current, [key], _) do
    child(current, dereference(current.node, key), [key])
  end

  defp pointer_location(current, [key | rest], documents) do
    node = dereference(current.node, key)
    location = child(current, node, [key])

    # An intermediate map establishes scope only if the schema walk or an
    # explicit reference selected it as a resource.
    scope =
      if documents[location.base] == location,
        do: location,
        else: %{current | node: node, path: location.path}

    pointer_location(scope, rest, documents)
  end

  defp dereference(list, key) when is_list(list) do
    case Integer.parse(key) do
      {index, ""} when index >= 0 -> Enum.at(list, index)
      _ -> nil
    end
  end

  defp dereference(node, key), do: Object.get(node, key, nil)

  def allows?(schema, "integer"), do: Enum.any?(types(schema), &(&1 in ["integer", "number"]))
  def allows?(schema, kind), do: kind in types(schema)
  def only?(schema, kind), do: types(schema) == [kind]
  def container?(schema), do: allows?(schema, "object") || allows?(schema, "array")

  def header_is_data?(schema), do: declared_property?(schema, "$schema")

  def local_format_nodes(schema) do
    document_root = Map.fetch!(schema.documents, schema.root_base)

    for location <- sources(schema),
        location != document_root,
        value <- [Object.get(location.node, "x-tacit-format", :absent)],
        value != :absent,
        do: value
  end

  def positional_format(schema, setting) do
    Enum.find_value(local_format_nodes(schema), fn local ->
      settings = Object.get(local, "defaults", local)

      case Object.get(settings, setting, :absent) do
        :absent -> nil
        value -> {:setting, value}
      end
    end)
  end

  def positional_fields(schema) do
    case positional_declaration(schema, MapSet.new()) do
      nil -> nil
      {fields, pointer} -> validate_positional!(schema, fields, pointer)
    end
  end

  defp positional_declaration(%__MODULE__{overlays: nil} = schema, _) do
    Enum.find_value(sources(schema), &own_position/1)
  end

  defp positional_declaration(schema, seen) do
    unless MapSet.member?(seen, schema.locations) do
      seen = MapSet.put(seen, schema.locations)

      declarations =
        Enum.flat_map(sources(schema), fn location ->
          own = schema.overlays[location] || own_position(location)

          branches =
            for branch <- variant_locations(location),
                branch_schema = %{schema | locations: [branch]},
                allows?(branch_schema, "object"),
                do: positional_declaration(branch_schema, seen)

          common = common_position(branches)
          branch = if length(branches) == 1, do: common
          List.wrap(own) ++ List.wrap(branch)
        end)

      skipped = Enum.map(schema.locations, &schema.overlays[&1])
      common_position(Enum.reject(declarations ++ skipped, &is_nil/1))
    end
  end

  defp own_position(location) do
    case Object.get(location.node, "x-tacit-positional", :absent) do
      :absent -> nil
      fields -> {fields, schema_pointer(location.path ++ ["x-tacit-positional"])}
    end
  end

  defp common_position(positions) do
    case Enum.reject(positions, &is_nil/1) do
      [] ->
        nil

      [{fields, pointer} = first | rest] ->
        case Enum.find(rest, fn {other, _} -> other != fields end) do
          nil ->
            if nil not in positions, do: first

          {_, other} ->
            Tacit.Error.schema!(other, "conflicting positional declaration at " <> pointer)
        end
    end
  end

  defp validate_positional!(schema, fields, pointer) do
    unless is_list(fields) and length(fields) >= 2 and Enum.all?(fields, &is_binary/1),
      do: Tacit.Error.schema!(pointer, "expected an array of at least two property names")

    unless length(Enum.uniq(fields)) == length(fields),
      do: Tacit.Error.schema!(pointer, "property names must be distinct")

    unless only?(schema, "object"),
      do: Tacit.Error.schema!(pointer, "effective schema must allow only object")

    Enum.each(fields, fn key ->
      name = Tacit.JSON.encode!(key)

      unless declared_property?(schema, key),
        do: Tacit.Error.schema!(pointer, "unknown property " <> name)

      if container?(property(schema, key)),
        do: Tacit.Error.schema!(pointer, "property " <> name <> " must disallow containers")
    end)

    fields
  end

  def declared_property?(schema, key) do
    Enum.any?(structural_sources(schema, "object"), fn source ->
      source.node
      |> Object.get("properties", nil)
      |> Object.get(key, :absent)
      |> Kernel.!=(:absent)
    end)
  end

  def data_child(%__MODULE__{format_trace: nil} = schema, _), do: schema
  def data_child(schema, key), do: %{schema | data_path: [key | schema.data_path]}

  def property(%__MODULE__{} = schema, key) do
    sources = structural_sources(schema, "object")

    declared =
      for source <- sources,
          node = Object.get(Object.get(source.node, "properties", nil), key, :absent),
          node != :absent,
          do: child(source, node, ["properties", key])

    matching = if declared == [], do: pattern_property(sources, key), else: []

    children =
      case declared ++ matching do
        [] -> members(sources, "additionalProperties")
        candidates -> candidates
      end

    data_child(%{schema | locations: children}, key)
  end

  defp pattern_property(sources, key) do
    matching =
      Enum.find_value(sources, fn source ->
        source.node
        |> Object.get("patternProperties", nil)
        |> object_entries()
        |> Enum.find_value(fn {pattern, _} ->
          if PatternProperties.match?(pattern, pattern_pointer(source, pattern), key), do: pattern
        end)
      end)

    for source <- sources,
        matching != nil,
        node = Object.get(Object.get(source.node, "patternProperties", nil), matching, :absent),
        node != :absent,
        do: child(source, node, ["patternProperties", matching])
  end

  defp compile_pattern(source, pattern) do
    PatternProperties.compile!(pattern, pattern_pointer(source, pattern))
  end

  defp pattern_pointer(source, pattern),
    do: schema_pointer(source.path ++ ["patternProperties", pattern])

  def item(%__MODULE__{} = schema) do
    sources = structural_sources(schema, "array")

    children =
      if Enum.any?(sources, &Object.get(&1.node, "prefixItems", nil)),
        do: [],
        else: members(sources, "items")

    %{schema | locations: children}
  end

  defp members(sources, keyword) do
    for source <- sources,
        value = Object.get(source.node, keyword, nil),
        do: child(source, value, [keyword])
  end

  defp structural_sources(schema, kind) do
    Enum.flat_map(sources(schema), fn source ->
      branches = variant_locations(source)

      case Enum.filter(branches, &allows?(%{schema | locations: [&1]}, kind)) do
        [one] -> [source | resolve(one, schema, MapSet.new())]
        _ -> [source]
      end
    end)
  end

  def kind(%Object{}), do: "object"
  def kind(%Number{} = value), do: if(Number.integral?(value), do: "integer", else: "number")
  def kind(value) when is_integer(value), do: "integer"
  def kind(value) when is_float(value), do: "number"
  def kind(value) when is_list(value), do: "array"
  def kind(value) when is_boolean(value), do: "boolean"
  def kind(nil), do: "null"
  def kind(value) when is_binary(value), do: "string"
  def kind(value) when is_map(value), do: "object"
end
