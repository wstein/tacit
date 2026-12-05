require "minitest/autorun"
require "open3"
require "rbconfig"
require "tempfile"
require "tmpdir"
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

  def test_cli_round_trips_exact_number_tokens
    cli = File.expand_path("../bin/tacit", __dir__)
    json = '{"values":[-0,1e2,1e400,1e-400,0.1234567890123456789,9007199254740993]}'
    Tempfile.create(["tacit-exact", ".json"]) do |file|
      file.write("true")
      file.flush
      tacit, error, status = Open3.capture3(RbConfig.ruby, cli, "encode", file.path, "-", stdin_data: json)
      assert status.success?, error
      ["-0", "1e2", "1e400", "1e-400", "0.1234567890123456789", "9007199254740993"].each do |token|
        assert_includes tacit.lines.map(&:strip), "- #{token}"
      end

      formatted, error, status = Open3.capture3(RbConfig.ruby, cli, "format", file.path, "-", stdin_data: "# values\n#{tacit}")
      assert status.success?, error
      assert_equal "# values\n#{tacit}", formatted
      assert_empty error

      decoded, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", file.path, "-", stdin_data: formatted)
      assert status.success?, error
      assert_equal json, JSON.generate(Tacit.parse_json(decoded))
    end
  end

  def test_cli_preserves_numeric_types_in_explicit_and_resolved_schemas
    cli = File.expand_path("../bin/tacit", __dir__)
    json = '{"tiny":1e-400,"rounded":9007199254740992.1}'
    tacit = "tiny 1e-400\nrounded 9007199254740992.1\n"
    schema_id = "https://example.test/exact"
    schemas = {
      "exact.schema.json" => %({"$id":"#{schema_id}","type":"object","properties":{"tiny":{"const":1e-400},"rounded":{"enum":[9007199254740992.1]}}}),
      "exact.schema.tacit" => <<~TACIT
        $id #{schema_id}
        type object
        properties
          tiny
            const 1e-400
          rounded
            enum
              - 9007199254740992.1
      TACIT
    }

    Dir.mktmpdir do |dir|
      registry = File.join(dir, "registry")
      Dir.mkdir(registry)
      schemas.each do |name, source|
        path = File.join(registry, name)
        File.write(path, source)

        encoded, error, status = Open3.capture3(RbConfig.ruby, cli, "encode", path, "-", stdin_data: json)
        assert status.success?, error
        assert_equal tacit, encoded

        decoded, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", path, "-", stdin_data: tacit)
        assert status.success?, error
        assert_equal json, JSON.generate(Tacit.parse_json(decoded))

        file = File.join(dir, "document.tacit")
        File.write(file, "$schema registry/#{name}\n#{tacit}")
        decoded, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", file)
        assert status.success?, error
        assert_equal json, JSON.generate(Tacit.parse_json(decoded))
      end

      file = File.join(dir, "document.tacit")
      File.write(file, "$schema #{schema_id}\n#{tacit}")
      decoded, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", file, "--registry", registry)
      assert status.success?, error
      assert_equal json, JSON.generate(Tacit.parse_json(decoded))

      path = File.join(registry, "exact.schema.json")
      assert_instance_of Float, Tacit.load_schema(path).dig("properties", "tiny", "const")
      assert_equal "1e-400", Tacit.load_schema(path, exact_numbers: true).dig("properties", "tiny", "const").source
    end
  end

  def test_cli_preserves_comments_and_literal_hashes
    fixture = JSON.parse(File.read(File.join(__dir__, "../../fixtures/format-comments.json")))
    cli = File.expand_path("../bin/tacit", __dir__)
    schema = File.expand_path("../../../examples/person.schema.json", __dir__)
    [fixture.fetch("input"), fixture.fetch("text")].each do |input|
      output, error, status = Open3.capture3(RbConfig.ruby, cli, "format", schema, "-", stdin_data: input)
      assert status.success?, error
      assert_equal fixture.fetch("text"), output
      assert_empty error
    end

    annotated, error, status = Open3.capture3(RbConfig.ruby, cli, "format", schema, "-", "--comments", stdin_data: fixture.fetch("input"))
    assert status.success?, error
    assert_includes annotated, "# Person
"
    assert_includes annotated, "# draft
"
    repeated, error, status = Open3.capture3(RbConfig.ruby, cli, "format", schema, "-", "--comments", stdin_data: annotated)
    assert status.success?, error
    assert_equal annotated, repeated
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
