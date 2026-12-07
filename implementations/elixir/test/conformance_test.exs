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
      draft: Object.get(options, "draft", nil),
      strict: Object.get(options, "strict", false)
    ]

    case Object.get(fixture, "diagnostic", :absent) do
      :absent ->
        decoded = Tacit.decode!(input, schema, schema_options)
        assert JSON.encode!(decoded) == JSON.encode!(Object.get(fixture, "value", nil))

        if Object.get(fixture, "readerOnly", false) != true do
          encoded = Tacit.encode!(decoded, schema, schema_options)

          if is_nil(options) or match?(%Object{entries: []}, options) do
            if base = Object.get(fixture, "baseText", nil) do
              assert reason = Object.get(fixture, "baseTextReason", nil)
              assert is_binary(reason) and reason != ""
              assert encoded == base
            else
              if expected = Object.get(fixture, "text", nil), do: assert(encoded == expected)
            end
          end

          assert JSON.encode!(Tacit.decode!(encoded, schema, schema_options)) ==
                   JSON.encode!(decoded)
        end

      %Object{} = diagnosis ->
        assert_diagnostic(diagnosis, input, schema, schema_options)
    end
  end

  defp assert_diagnostic(diagnosis, input, schema, schema_options) do
    case Object.get(diagnosis, "kind", nil) do
      "schema" ->
        error = assert_raise Error, fn -> Tacit.decode!(input, schema, schema_options) end
        assert error.kind == :schema
        assert is_binary(pointer = Object.get(diagnosis, "schemaPointer", nil))
        assert error.schema_pointer == pointer

        if includes = Object.get(diagnosis, "includes", nil),
          do: assert(Exception.message(error) =~ includes)

      _ ->
        error = assert_raise Error, fn -> Tacit.decode!(input, schema, schema_options) end

        kind =
          case Object.get(diagnosis, "kind", nil) do
            "syntax" -> :syntax
            "type" -> :type
            other -> flunk("invalid diagnostic kind: #{inspect(other)}")
          end

        assert error.kind == kind
        assert %Number{source: line} = Object.get(diagnosis, "line", nil)
        assert error.line >= 1
        assert Integer.to_string(error.line) == line

        case Object.get(diagnosis, "column", nil) do
          %Number{source: column} -> assert error.column == String.to_integer(column)
          nil -> :ok
        end
    end
  end
end
