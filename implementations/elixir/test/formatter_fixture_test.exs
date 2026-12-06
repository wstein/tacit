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
    "strict" => :strict,
    "listWidth" => :list_width
  }

  for fixture <- corpus,
      text = Object.get(fixture, "text", nil),
      %Object{entries: [_ | _] = entries} <- [Object.get(fixture, "options", nil)],
      Object.get(fixture, "diagnostic", nil) == nil do
    name = Object.get(fixture, "name", "")
    schema = Object.get(fixture, "schema", nil)

    options =
      Enum.map(entries, fn
        {"formatConfig", value} ->
          {:format_config, value}

        {key, value} ->
          case Map.fetch(top_options, key) do
            {:ok, :list_width} ->
              {:list_width, String.to_integer(value.source)}

            {:ok, native} ->
              {native, value}

            :error ->
              raise ArgumentError,
                    "formatter fixture #{inspect(name)}: unknown option #{inspect(key)}"
          end
      end)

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
