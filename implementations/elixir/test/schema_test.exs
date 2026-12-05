defmodule Tacit.SchemaTest do
  use ExUnit.Case, async: true
  alias Tacit.{JSON, Number, Schema}

  test "the bundled lite meta-schema matches both reference implementations" do
    bundled = Path.expand("../priv/meta_light.schema.json", __DIR__) |> File.read!()
    reference = Path.expand("../../ruby/lib/meta_light.schema.json", __DIR__) |> File.read!()

    typescript = Path.expand("../../typescript/assets/meta_light.schema.json", __DIR__)

    assert bundled == reference
    assert bundled == File.read!(typescript)
    assert Schema.meta_light() == JSON.decode!(bundled)
  end

  test "a preloaded external anchor controls bare numeric-looking text" do
    schema = JSON.decode!(~s({"$ref":"https://example.test/record#name"}))
    registry = [JSON.decode!(~s({"$id":"https://example.test/record",
      "$defs":{"name":{"$anchor":"name","type":"string"}}}))]
    assert Tacit.decode!("42\n", schema, registry: registry) == "42"
  end

  test "an external dynamic anchor supplies its type unless the root has an override" do
    registry = [JSON.decode!(~s({"$id":"https://example.test/record",
      "$defs":{"name":{"$dynamicAnchor":"name","type":"string"}}}))]
    schema = JSON.decode!(~s({"$dynamicRef":"https://example.test/record#name"}))
    assert Tacit.decode!("42\n", schema, registry: registry) == "42"

    with_override = JSON.decode!(~s({"$dynamicRef":"https://example.test/record#name",
      "$defs":{"name":{"$dynamicAnchor":"name","type":"integer"}}}))
    assert %Number{source: "42"} = Tacit.decode!("42\n", with_override, registry: registry)
  end

  test "references within a registry entry use that document as their base" do
    schema = JSON.decode!(~s({"$ref":"https://example.test/record"}))
    registry = [JSON.decode!(~s({
      "$id":"https://example.test/record","type":"object",
      "properties":{"name":{"$ref":"#/$defs/name"}},"$defs":{"name":{"type":"string"}}
    }))]
    value = Tacit.decode!("name 42\n", schema, registry: registry)
    assert JSON.encode!(value) == ~s({"name":"42"})
    assert Tacit.encode!(value, schema, registry: registry) == "name 42\n"
  end

  test "legacy reference semantics replace sibling types" do
    schema = JSON.decode!(~s({"$defs":{"value":{"type":["integer","string"]}},
      "$ref":"#/$defs/value","type":"string"}))
    assert %Number{source: "42"} = Tacit.decode!("42\n", schema, draft: "draft-07")
    assert Tacit.decode!("42\n", schema, draft: "2020-12") == "42"
  end
end
