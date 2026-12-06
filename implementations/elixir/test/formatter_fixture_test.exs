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
    "compact" => :compact,
    "positional" => :positional,
    "listWidth" => :list_width
  }

  config_options = %{
    "inlineContainers" => ~w(block bracketed),
    "inlineMapSeparator" => ~w(space equals),
    "keyColon" => ~w(omit prefer maps),
    "schemaKeywordPacking" => ~w(block inline),
    "emptyCollections" => ~w(explicit implicit-when-safe),
    "listSeparator" => ~w(space comma auto),
    "assignmentSeparator" => ~w(auto equals),
    "booleanStyle" => ~w(true-false yes-no on-off),
    "comments" => [false, true],
    "tables" => [false, true],
    "markers" => [false, true],
    "inlineLists" => [false, true],
    "inlineMaps" => [false, true],
    "packing" => ~w(all records),
    "positional" => [false, true],
    "positionalSeparator" => ~w(auto space comma)
  }

  pending_config = fn
    %Object{entries: config} ->
      Enum.flat_map(config, fn
        {"defaults", %Object{entries: defaults}} ->
          for {key, setting} <- defaults,
              key != "lineWidth" and setting not in Map.get(config_options, key, []),
              do: "defaults.#{key}"

        {"profile", profile} when profile in ["default", "compact"] ->
          []

        {"paths", %Object{entries: entries}} ->
          for {path, layout} <- entries,
              layout not in ~w(auto inline block groups markers positional named table nested-table),
              do: "paths.#{path}"

        {key, _} ->
          [key]
      end)

    nil ->
      []
  end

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
            {:ok, native} ->
              {[
                 {native,
                  if(native == :list_width, do: String.to_integer(value.source), else: value)}
                 | opts
               ], missing}

            :error ->
              {opts, [key | missing]}
          end
      end)

    schema_defaults =
      if options[:schema_format], do: Object.get(schema, "x-tacit-format", nil)

    pending = Enum.map(pending_config.(schema_defaults), &("schema format." <> &1)) ++ pending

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
