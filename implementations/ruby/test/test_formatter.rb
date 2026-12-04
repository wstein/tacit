require "minitest/autorun"
require_relative "../lib/tacit"

class TestFormatter < Minitest::Test
  def test_normalizes_indentation_and_preserves_header_and_data
    schema = { "type" => "object", "properties" => {
      "address" => { "type" => "object" }, "bio" => { "type" => "string" }
    } }
    input = "$schema: \"person.schema.json\"\n# draft\naddress:\n    city: Berlin  \nweight: 1.0\nbio:\n    Intro\n    # literal text\n    End\n"
    expected = "$schema person.schema.json\naddress\n  city Berlin\nweight 1.0\nbio\n  Intro\n  # literal text\n  End\n"

    assert_equal expected, Tacit.format(input, schema)
    assert_equal expected, Tacit.format(expected, schema)
    assert_equal JSON.generate(Tacit.load(input, schema)), JSON.generate(Tacit.load(expected, schema))
  end

  def test_table_output_preserves_each_rows_key_order
    schema = { "type" => "array", "items" => { "type" => "object" } }
    input = "name Alice\nid 1\n\nid 2\nname Bob\n"

    assert_equal input, Tacit.format(input, schema, tables: true)
  end

  def test_column_zero_schema_key_does_not_turn_into_a_header
    schema = { "type" => "array", "items" => { "type" => "object" } }
    input = "\"$schema\" local\nid 1\n"

    assert_equal input, Tacit.format(input, schema, tables: true)
  end

  def test_intro_and_compact_schema_examples
    directory = File.expand_path("../../../examples", __dir__)
    intro = Tacit.load_file(File.join(directory, "person.intro.tacit"))
    assert_equal({
      "name" => "Anna Schmidt", "age" => 34, "tags" => ["admin", "dev", "on call"],
      "address" => { "zip" => "10115", "city" => "Berlin" }
    }, intro)

    inline = File.read(File.join(directory, "inline.schema.tacit"))
    settings = Tacit::FormatConfig.new(JSON.parse(File.read(File.join(directory, "schema.format.json"))))
    assert_equal inline, Tacit.format(inline, Tacit.meta_light, format_config: settings)
  end
end
