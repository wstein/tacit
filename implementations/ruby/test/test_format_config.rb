require "minitest/autorun"
require_relative "../lib/tacit"

class TestFormatConfig < Minitest::Test
  def test_person_schema_annotations_match_sidecar_when_enabled
    examples = File.expand_path("../../../examples", __dir__)
    schema = Tacit.load_schema(File.join(examples, "person.schema.tacit"))
    data = JSON.parse(File.read(File.join(examples, "person.json")))
    config = Tacit::FormatConfig.new(JSON.parse(File.read(File.join(examples, "person.format.json"))))

    expected = Tacit.dump(data, schema, format_config: config)
    actual = Tacit.dump(data, schema, schema_format: true)
    assert_equal expected, actual
    assert_includes actual, "points\n  sku    qty\n  X-1    10\n  \"Y 2\"  3\n"
    assert_equal JSON.generate(data), JSON.generate(Tacit.load(actual, schema))
    assert_equal actual, Tacit.format(actual, schema, schema_format: true)
  end

  def test_preferences_and_sidecar_overrides
    schema = {
      "type" => "object",
      "properties" => { "items" => { "type" => "array" }, "a" => { "type" => "object" } },
      "x-tacit-format" => {
        "profile" => "compact",
        "defaults" => { "keyColon" => "prefer", "assignmentSeparator" => "equals" },
        "paths" => { "/a" => "inline" }
      }
    }
    data = { "a" => { "first" => 1, "second" => 2 }, "items" => [] }
    override = Tacit::FormatConfig.new(
      "defaults" => { "emptyCollections" => "implicit-when-safe" }, "paths" => { "/a" => "block" }
    )

    assert_equal "a\n  first 1\n  second 2\nitems\n", Tacit.dump(data, schema)
    assert_equal "a: first=1 second=2\nitems: []\n", Tacit.dump(data, schema, schema_format: true)
    assert_equal "a:\n  first: 1\n  second: 2\nitems:\n", Tacit.dump(data, schema, schema_format: true, format_config: override)
  end

  def test_key_colon_maps_marks_undeclared_keys
    schema = {
      "type" => "object",
      "properties" => {
        "shop" => { "type" => "string" },
        "names" => { "type" => "object", "additionalProperties" => { "type" => "string" } }
      }
    }
    data = { "shop" => "Nordlicht", "names" => { "de" => "Jacke", "en" => "Jacket" } }
    config = Tacit::FormatConfig.new("defaults" => { "keyColon" => "maps" })
    text = "shop Nordlicht\nnames\n  de: Jacke\n  en: Jacket\n"
    assert_equal text, Tacit.dump(data, schema, format_config: config)
    assert_equal JSON.generate(data), JSON.generate(Tacit.load(text, schema))

    meta = Tacit.meta_light
    source = "type object\nproperties\n  shop string\n  names object\n    additionalProperties string\n"
    expected = "type object\nproperties\n  shop: string\n  names: object\n    additionalProperties string\n"
    assert_equal expected, Tacit.format(source, meta, compact: true, format_config: config)
  end

  def test_record_only_packing_and_codepoint_width
    fields = { "a" => { "type" => "string" }, "b" => { "type" => "integer" } }
    row = { "type" => "object", "properties" => fields }
    schema = { "type" => "object", "properties" => fields.merge("rows" => { "type" => "array", "items" => row }) }
    data = { "a" => "Hello world", "b" => 1, "rows" => [{ "a" => "😀", "b" => 2 }, { "a" => "😀😀", "b" => 3 }] }
    config = Tacit::FormatConfig.new("profile" => "compact", "defaults" => { "packing" => "records", "lineWidth" => 9 })
    result = "a Hello world\nb 1\nrows\n  a=😀 b=2\n\n  a 😀😀\n  b 3\n"
    assert_equal result, Tacit.dump(data, schema, format_config: config)
    assert_equal data, Tacit.load(result, schema)
    assert_equal result, Tacit.format(result, schema, format_config: config)
  end
end
