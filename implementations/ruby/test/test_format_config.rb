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
end
