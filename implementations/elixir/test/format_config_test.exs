defmodule Tacit.FormatConfigTest do
  use ExUnit.Case, async: true

  alias Tacit.JSON

  @schema %{
    "type" => "object",
    "title" => "Inventory",
    "properties" => %{
      "tags" => %{"type" => "array", "items" => %{"type" => "string"}}
    },
    "x-tacit-format" => %{"defaults" => %{"inlineLists" => true, "comments" => true}}
  }

  test "schema defaults are opt-in for formatting" do
    source = "tags\n  red\n  blue\n"
    assert Tacit.format!(source, @schema) == source
    assert Tacit.format!(source, @schema, schema_format: true) == "# Inventory\ntags red blue\n"
  end

  test "sidecar merges individual defaults and explicit false overrides both" do
    config = JSON.decode!(~s({"defaults":{"comments":false,"keyColon":"prefer"}}))
    value = JSON.decode!(~s({"tags":["red","blue"]}))
    options = [schema_format: true, format_config: config]

    assert Tacit.encode!(value, @schema, options) == "tags: red blue\n"

    assert Tacit.encode!(value, @schema, Keyword.put(options, :inline_lists, false)) ==
             "tags:\n  red\n  blue\n"

    assert Tacit.encode!(value, @schema, Keyword.put(options, :comments, true)) ==
             "# Inventory\ntags: red blue\n"
  end

  test "preferred colons take precedence over a sidecar bracket map separator" do
    config = %{
      "defaults" => %{
        "inlineContainers" => "bracketed",
        "inlineMapSeparator" => "space",
        "keyColon" => "prefer"
      }
    }

    assert Tacit.encode!(JSON.decode!(~s({"name":"Ada"})), nil, format_config: config) ==
             "{name: Ada}\n"
  end

  test "malformed and unsupported settings are reported" do
    assert_raise ArgumentError, "format config: defaults must be an object", fn ->
      Tacit.format!("name Ada\n", nil, format_config: %{"defaults" => []})
    end

    assert_raise ArgumentError, "format config: comments must be a boolean", fn ->
      Tacit.format!("name Ada\n", nil, format_config: %{"defaults" => %{"comments" => "false"}})
    end

    assert_raise ArgumentError, "format config: invalid JSON Pointer \"/bad~2key\"", fn ->
      Tacit.format!("name Ada\n", nil, format_config: %{"paths" => %{"/bad~2key" => "block"}})
    end
  end

  test "malformed local settings report the visited data pointer only with opt-in" do
    schema = %{
      "type" => "object",
      "properties" => %{
        "a/b" => %{"type" => "string", "x-tacit-format" => %{"positional" => "invalid"}}
      }
    }

    assert Tacit.format!("a/b value\n", schema) == "a/b value\n"
    assert Tacit.format!("other value\n", schema, schema_format: true) == "other value\n"

    for {settings, error} <- [
          {false, "nested x-tacit-format must be an object"},
          {nil, "nested x-tacit-format must be an object"},
          {%{"positional" => "invalid"}, "positional must be a boolean"},
          {%{"tables" => true}, ~s(unknown nested x-tacit-format key "tables")},
          {%{"defaults" => %{"positional" => true}, "positionalSeparator" => "comma"},
           "nested x-tacit-format must use either direct settings or defaults"}
        ] do
      schema = put_in(schema, ["properties", "a/b", "x-tacit-format"], settings)

      assert_raise ArgumentError,
                   ~s(format config: #{error} at data JSON Pointer "/a~1b"),
                   fn -> Tacit.format!("a/b value\n", schema, schema_format: true) end
    end
  end

  test "a recursive reference to the document schema keeps its document defaults" do
    schema = %{
      "type" => "object",
      "properties" => %{"node" => %{"$ref" => "#"}},
      "x-tacit-format" => %{"defaults" => %{"comments" => true}}
    }

    text = "node\n  name Ada\n"
    assert Tacit.format!(text, schema, schema_format: true) == text
  end
end
