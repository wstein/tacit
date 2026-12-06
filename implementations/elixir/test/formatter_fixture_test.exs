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
    "comments" => :comments
  }

  config_options = %{
    "inlineContainers" => {"bracketed", nested_brackets: true},
    "inlineMapSeparator" => {"space", inline_map_separator: :space},
    "keyColon" => {"prefer", key_colon: :prefer},
    "listSeparator" => {"comma", list_separator: :comma},
    "booleanStyle" => {"on-off", boolean_style: :on_off}
  }

  for fixture <- corpus,
      text = Object.get(fixture, "text", nil),
      %Object{entries: [_ | _] = entries} <- [Object.get(fixture, "options", nil)],
      Object.get(fixture, "diagnostic", nil) == nil do
    {options, pending} =
      Enum.reduce(entries, {[], []}, fn
        {"formatConfig", %Object{entries: config}}, acc ->
          Enum.reduce(config, acc, fn
            {"defaults", %Object{entries: defaults}}, acc ->
              Enum.reduce(defaults, acc, fn {key, value}, {opts, missing} ->
                case Map.get(config_options, key) do
                  {^value, native} -> {opts ++ native, missing}
                  _ -> {opts, ["defaults.#{key}" | missing]}
                end
              end)

            {key, _}, {opts, missing} ->
              {opts, ["formatConfig.#{key}" | missing]}
          end)

        {key, value}, {opts, missing} ->
          case Map.fetch(top_options, key) do
            {:ok, native} -> {[{native, value} | opts], missing}
            :error -> {opts, [key | missing]}
          end
      end)

    if pending != [] do
      @tag skip: "formatter options pending: #{pending |> Enum.sort() |> Enum.join(", ")}"
    end

    @value Object.get(fixture, "value", nil)
    @schema Object.get(fixture, "schema", nil)
    @options options
    @expected text

    test Object.get(fixture, "name", "") do
      schema = if @schema == "meta-light", do: Schema.meta_light(), else: @schema
      encoded = Tacit.encode!(@value, schema, @options)

      assert encoded == @expected
      assert JSON.encode!(Tacit.decode!(encoded, schema, @options)) == JSON.encode!(@value)
    end
  end
end
