defmodule Tacit.FormatterFixtureTest do
  use ExUnit.Case, async: true

  alias Tacit.{JSON, Object, Schema}

  root = Path.expand("../../../conformance", __DIR__)

  corpus =
    ["cases/*.json", "draft-0.10/*.json"]
    |> Enum.flat_map(&Path.wildcard(Path.join(root, &1)))
    |> Enum.flat_map(fn file -> file |> File.read!() |> JSON.decode!() end)

  top_options = %{
    "registry" => :registry,
    "draft" => :draft,
    "schemaRef" => :schema_ref,
    "comments" => :comments,
    "schemaFormat" => :schema_format,
    "inlineLists" => :inline_lists,
    "inlineMaps" => :inline_maps,
    "markers" => :markers,
    "tables" => :tables,
    "compact" => :compact
  }

  config_options = %{
    "inlineContainers" => ~w(block bracketed),
    "inlineMapSeparator" => ~w(space equals),
    "keyColon" => ~w(omit prefer),
    "listSeparator" => ~w(space comma),
    "booleanStyle" => ~w(true-false yes-no on-off),
    "comments" => [false, true],
    "tables" => [false, true],
    "markers" => [false, true],
    "inlineLists" => [false, true],
    "inlineMaps" => [false, true],
    "packing" => ~w(all records)
  }

  pending_config = fn
    %Object{entries: config} ->
      Enum.flat_map(config, fn
        {"defaults", %Object{entries: defaults}} ->
          for {key, setting} <- defaults,
              setting not in Map.get(config_options, key, []),
              do: "defaults.#{key}"

        {"profile", profile} when profile in ["default", "compact"] ->
          []

        {"paths", %Object{entries: entries}} ->
          for {path, layout} <- entries,
              layout not in ~w(auto inline block groups markers),
              do: "paths.#{path}"

        {key, _} ->
          [key]
      end)

    nil ->
      []
  end

  pending_layouts = %{
    "marked reference shorthand" => ["compact marked references use the reference shorthand"],
    "inline map assignments" => [
      "named maps with undeclared keys use explicit assignments on positional schemas",
      "assignment-looking object key survives encoding",
      "preserves ordinary strings and equals signs in values",
      "inline labels can mix bare and quoted keys",
      "quoted assignment keys preserve empty keys, equals and escaped quotes",
      "assignments let an untyped property use an inline map",
      "inline map under an object or boolean schema",
      "schema extension keywords can use explicit assignments"
    ],
    "inline list token selection" => [
      "comma inline lists quote a potential JSON opener",
      "inline scalar lists switch to comma mode and retain multiword items",
      "commas without following spaces remain part of scalar words",
      "inline mixed lists preserve numeric types and quoted escapes",
      "inline arrays with scalar alternatives",
      "a quote in a bare word leaves comma-space inside the next quoted word",
      "an internal quote in a key cannot hide a JSON-shaped value from the encoder",
      "inline lists quote strings requiring quotes or spaces"
    ],
    "local positional formatting" => [
      "local positional hints prevent automatic bracketing of an enclosing object",
      "field positional formatting does not leak to siblings or descendants",
      "nested positional separators can follow references and override across allOf"
    ],
    "annotations on grouped records" => [
      "sidecar can turn off tables while preserving the schema comment default"
    ]
  }

  for fixture <- corpus,
      text = Object.get(fixture, "text", nil),
      %Object{entries: [_ | _] = entries} <- [Object.get(fixture, "options", nil)],
      Object.get(fixture, "diagnostic", nil) == nil do
    name = Object.get(fixture, "name", "")
    schema = Object.get(fixture, "schema", nil)

    {options, pending} =
      Enum.reduce(entries, {[], []}, fn
        {"formatConfig", value}, {opts, missing} ->
          pending = Enum.map(pending_config.(value), &("formatConfig." <> &1))
          {[{:format_config, value} | opts], pending ++ missing}

        {key, value}, {opts, missing} ->
          case Map.fetch(top_options, key) do
            {:ok, native} -> {[{native, value} | opts], missing}
            :error -> {opts, [key | missing]}
          end
      end)

    schema_defaults =
      if options[:schema_format], do: Object.get(schema, "x-tacit-format", nil)

    pending = Enum.map(pending_config.(schema_defaults), &("schema format." <> &1)) ++ pending

    table_default =
      Object.get(Object.get(schema_defaults, "defaults", nil), "tables", false)

    sidecar_defaults = Object.get(options[:format_config], "defaults", nil)
    tables = Keyword.get(options, :tables, Object.get(sidecar_defaults, "tables", table_default))

    pending =
      pending ++
        if(tables, do: ["aligned tables"], else: []) ++
        for {group, names} <- pending_layouts, name in names, do: group

    if pending != [] do
      @tag skip: "formatter options pending: #{pending |> Enum.sort() |> Enum.join(", ")}"
    end

    @value Object.get(fixture, "value", nil)
    @schema schema
    @options options
    @expected text

    test name do
      schema = if @schema == "meta-light", do: Schema.meta_light(), else: @schema
      encoded = Tacit.encode!(@value, schema, @options)

      assert encoded == @expected
      assert JSON.encode!(Tacit.decode!(encoded, schema, @options)) == JSON.encode!(@value)
    end
  end
end
