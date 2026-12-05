defmodule Tacit.ConformanceTest do
  use ExUnit.Case, async: true

  alias Tacit.{Error, JSON, Number, Object, Schema}

  root = Path.expand("../../../conformance", __DIR__)

  files = [
    Path.join(root, "cases/core.json") | Path.wildcard(Path.join(root, "draft-0.10/*.json"))
  ]

  for file <- files, fixture <- file |> File.read!() |> JSON.decode!() do
    @fixture fixture

    test Object.get(fixture, "name", "") do
      assert_fixture(@fixture)
    end
  end

  defp assert_fixture(fixture) do
    input = Object.get(fixture, "input", Object.get(fixture, "text", nil))

    schema =
      case Object.get(fixture, "schema", nil) do
        "meta-light" -> Schema.meta_light()
        supplied -> supplied
      end

    options = Object.get(fixture, "options", nil)

    schema_options = [
      registry: Object.get(options, "registry", []),
      draft: Object.get(options, "draft", nil)
    ]

    case Object.get(fixture, "diagnostic", nil) do
      nil ->
        decoded = Tacit.decode!(input, schema, schema_options)
        assert JSON.encode!(decoded) == JSON.encode!(Object.get(fixture, "value", nil))
        encoded = Tacit.encode!(decoded, schema, schema_options)

        if is_nil(options) or match?(%Object{entries: []}, options) do
          expected = Object.get(fixture, "baseText", Object.get(fixture, "text", nil))
          if is_binary(expected), do: assert(encoded == expected)
        end

        assert JSON.encode!(Tacit.decode!(encoded, schema, schema_options)) ==
                 JSON.encode!(decoded)

      diagnosis ->
        error = assert_raise Error, fn -> Tacit.decode!(input, schema, schema_options) end
        kind = Object.get(diagnosis, "kind", nil)
        assert kind in ["syntax", "type"]
        assert error.kind == kind
        assert %Number{source: line} = Object.get(diagnosis, "line", nil)
        assert error.line >= 1
        assert Integer.to_string(error.line) == line
    end
  end
end
