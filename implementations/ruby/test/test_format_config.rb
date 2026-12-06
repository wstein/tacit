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

  def test_nested_positional_settings_are_validated_only_with_schema_formatting
    value = {"one" => {"a" => "x", "b" => "y"}}
    input = "one x y\n"
    cases = [
      [{"tables" => true}, /unknown nested x-tacit-format key "tables"/],
      [{"defaults" => {"bogus" => 1}}, /unknown nested x-tacit-format defaults key "bogus"/],
      [{"positional" => "yes"}, /positional must be a boolean/],
      [{"defaults" => {"positionalSeparator" => "invalid"}}, /positionalSeparator must be one of/],
      [{"positional" => true, "defaults" => {}}, /must use either direct settings or defaults/]
    ]
    cases.each do |hint, message|
      schema = {"type" => "object", "properties" => {
        "one" => {"type" => "object", "properties" => {"a" => {"type" => "string"}, "b" => {"type" => "string"}},
                  "x-tacit-positional" => %w[a b], "x-tacit-format" => hint}
      }}
      assert_equal value, Tacit.load(input, schema)
      assert_equal "one\n  a x\n  b y\n", Tacit.dump(value, schema)
      assert_match message, assert_raises(Tacit::Error) { Tacit.dump(value, schema, schema_format: true) }.message
      assert_match message, assert_raises(Tacit::Error) { Tacit.format(input, schema, schema_format: true) }.message
    end
  end

  def test_invalid_reused_positional_hints_identify_the_data_path_and_skip_unused_schemas
    schema = {
      "type" => "object",
      "properties" => {
        "unused" => {"$ref" => "#/$defs/position"},
        "a/~" => {"type" => "array", "items" => {"allOf" => [{"$ref" => "#/$defs/position"}]}}
      },
      "$defs" => {"position" => {"type" => "object", "x-tacit-format" => {"positionalSeparator" => "invalid"}}}
    }
    value = {"a/~" => [{}]}
    message = 'positionalSeparator must be one of auto, space, comma at data JSON Pointer "/a~1~0/0"'
    empty = {"a/~" => []}
    assert_equal Tacit.dump(empty, schema), Tacit.dump(empty, schema, schema_format: true)
    assert Tacit.dump(value, schema)
    assert_includes assert_raises(Tacit::Error) { Tacit.dump(value, schema, schema_format: true) }.message, message
    assert_includes assert_raises(Tacit::Error) { Tacit.format('{"a/~": [{}]}', schema, schema_format: true) }.message, message
  end
end
