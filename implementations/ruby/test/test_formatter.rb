require "minitest/autorun"
require "open3"
require "rbconfig"
require "tempfile"
require "tmpdir"
require_relative "../lib/tacit"

class TestFormatter < Minitest::Test
  def test_shared_unicode_display_width
    path = File.expand_path("../../../conformance/display-width.json", __dir__)
    JSON.parse(File.read(path, encoding: "UTF-8")).each do |fixture|
      assert_equal fixture.fetch("width"), Tacit.width(fixture.fetch("text")), fixture.fetch("name")
    end
  end

  def test_explicit_tacit_scalar_schema_controls_bare_root_values
    schema = { "type" => "string" }
    assert_equal "42", Tacit.load("42", schema)
    assert_equal 42, Tacit.load("42")
    assert_equal "42", Tacit.load("$schema string.schema.tacit\n42", schema)
    assert_equal "1e400", Tacit.load("1e400", exact_numbers: true).source
  end

  def test_cli_rejects_a_standalone_json_file_and_suggests_conversion
    cli = File.expand_path("../bin/tacit", __dir__)
    fixture = File.expand_path("../../fixtures/standalone-data.json", __dir__)
    output, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", fixture, stdin_data: "")
    assert_equal 1, status.exitstatus
    assert_empty output
    assert_match(/JSON input is not supported; convert with `tacit encode SCHEMA data\.json`/, error)
  end

  def test_cli_applies_an_explicit_schema_to_scalar_roots_and_rejects_json_containers
    cli = File.expand_path("../bin/tacit", __dir__)
    Tempfile.create(["tacit-json-schema", ".json"]) do |schema|
      File.write(schema.path, '{"type":"string"}')
      output, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", schema.path, "-", stdin_data: "42")
      assert status.success?, error
      assert_equal "\"42\"\n", output

      File.write(schema.path, '{"type":"object","properties":{"zip":{"type":"string"}}}')
      output, error, status = Open3.capture3(RbConfig.ruby, cli, "decode", schema.path, "-", stdin_data: '{"zip":10115}')
      assert_equal 1, status.exitstatus
      assert_empty output
      assert_match(/use `\{a: 1\}` or `\(a=1\)`/, error)
    end
  end

  def test_json_container_type_checks_use_exact_numbers_even_with_native_number_output
    schema = { "type" => "array", "items" => { "type" => "integer" } }
    assert_equal [2.0], Tacit.load("[2.0]", schema)
    assert_raises(Tacit::Error) { Tacit.load("[1e-400]", schema) }
  end

  def test_cli_keeps_leading_comments_above_a_native_root_value
    cli = File.expand_path("../bin/tacit", __dir__)
    [
      ["integer", "# answer\n42\n", "# answer\n42\n"],
      ["object", "# empty\n{}\n", "# empty\n{}\n"],
      ["string", "# code\n42\n", "# code\n\"42\"\n"]
    ].each do |type, source, expected|
      Tempfile.create(["tacit-root-comments", ".json"]) do |schema|
        schema.write(JSON.generate({ "type" => type }))
        schema.flush
        [source, expected].each do |input|
          output, error, status = Open3.capture3(RbConfig.ruby, cli, "format", schema.path, "-", "--compact", stdin_data: input)
          assert status.success?, error
          assert_equal expected, output
          assert_empty error
        end
      end
    end
  end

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

  def test_exact_numbers_have_token_equality_and_numeric_operations
    value = Tacit.parse_json("1.50")
    same = Tacit.parse_json("1.50")
    alternate = Tacit.parse_json("1.5")

    assert_equal value, same
    assert value.eql?(same)
    assert_equal value.hash, same.hash
    assert_equal "found", { value => "found" }[same]
    refute_equal value, alternate
    refute value.eql?(alternate)
    refute_equal value, 1.5
    assert_equal "1.50", value.to_s
    assert_equal "#<Tacit::JsonNumber 1.50>", value.inspect
    assert_equal '[1.50,1.5]', JSON.generate([value, alternate])

    assert_equal Rational(3, 2), value.to_r
    assert_equal alternate.to_r, value.to_r
    assert_equal 1.5, value.to_f
    assert_equal 0, value <=> alternate
    assert_equal(-1, value <=> 2)
    assert_equal [1, value, 2], [2, value, 1].sort
    assert_equal Rational(5, 2), value + 1
    assert_equal Rational(5, 2), 1 + value
    assert_equal Rational(1, 2), 2 - value
    assert_equal Rational(3, 4), value / 2
    assert_equal Rational(9, 4), value**2
    assert_equal 0.1.to_r + value.to_r, 0.1 + value
    assert_nil value <=> "1.50"
  end

  def test_exact_numbers_bound_rational_materialization
    value = Tacit.parse_json("1e100001")
    assert_equal "1e100001", value.to_s
    assert_equal "1e100001", JSON.generate(value)
    assert_raises(RangeError) { value.to_r }
    assert_raises(RangeError) { Tacit.parse_json("1e-100001").to_r }

    assert_equal Rational(1, 10**400), Tacit.parse_json("1e-400").to_r
    assert_equal Rational(10**400), Tacit.parse_json("1e400").to_r
    assert_equal Rational(0), Tacit.parse_json("-0e100001").to_r
    assert Tacit.parse_json("-0").zero?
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

  def test_positional_person_example_is_stable_with_its_schema_formatting_hints
    path = File.expand_path("../../../examples/person-positional/person.tacit", __dir__)
    cli = File.expand_path("../bin/tacit", __dir__)
    output, error, status = Open3.capture3(RbConfig.ruby, cli, "format", path, "--schema-format", binmode: true)

    assert status.success?, error
    assert_equal File.binread(path), output
    assert_empty error
  end

  def test_the_last_positional_cli_flag_overrides_the_example_schema_hints
    path = File.expand_path("../../../examples/person-positional/person.tacit", __dir__)
    cli = File.expand_path("../bin/tacit", __dir__)
    args = [RbConfig.ruby, cli, "format", path, "--schema-format"]
    named, error, status = Open3.capture3(*args, "--positional", "--no-positional")
    assert status.success?, error
    assert_match(/^address:\n  zip: 10115\n  city: Berlin$/, named)
    positional, error, status = Open3.capture3(*args, "--no-positional", "--positional", binmode: true)
    assert status.success?, error
    assert_equal File.binread(path), positional
  end

  def test_the_last_table_and_comment_cli_flags_override_sidecar_defaults
    input = '{"points":[{"sku":"A","qty":2},{"sku":"B","qty":4}]}'
    cli = File.expand_path("../bin/tacit", __dir__)
    schema = File.expand_path("../../../examples/person.schema.json", __dir__)
    sidecar = File.expand_path("../../fixtures/table-comment-defaults.format.json", __dir__)
    args = [RbConfig.ruby, cli, "encode", schema, "-", "--format-config", sidecar]
    annotated = "# Person\n# A person with contact details, orders, and preferences.\npoints\n  sku  qty\n  A    2\n  B    4\n"
    grouped = "points\n  sku A\n  qty 2\n\n  sku B\n  qty 4\n"
    [
      [[], annotated],
      [%w[--tables --no-tables --comments --no-comments], grouped],
      [%w[--no-tables --tables --no-comments --comments], annotated]
    ].each do |flags, expected|
      output, error, status = Open3.capture3(*args, *flags, stdin_data: input)
      assert status.success?, error
      assert_equal expected, output
    end
  end

  def test_the_last_inline_cli_flags_override_sidecar_defaults_and_compact_rendering
    input = "tags admin dev\nlabels en=Hello de=Hallo\n"
    cli = File.expand_path("../bin/tacit", __dir__)
    schema = File.expand_path("../../../examples/person.schema.json", __dir__)
    sidecar = File.expand_path("../../fixtures/inline-defaults.format.json", __dir__)
    args = [RbConfig.ruby, cli, "format", schema, "-", "--compact", "--format-config", sidecar]
    inline = "tags admin dev\nlabels en Hello de Hallo\n"
    block = "tags\n  admin\n  dev\nlabels\n  en Hello\n  de Hallo\n"
    [
      [[], inline],
      [%w[--inline-lists --no-inline-lists --inline-maps --no-inline-maps], block],
      [%w[--no-inline-lists --inline-lists --no-inline-maps --inline-maps], inline]
    ].each do |flags, expected|
      output, error, status = Open3.capture3(*args, *flags, stdin_data: input)
      assert status.success?, error
      assert_equal expected, output
    end
  end

  def test_the_last_marker_cli_flag_overrides_the_sidecar_default
    input = '{"points":[{"sku":"A","qty":2},{"sku":"B","qty":4}]}'
    cli = File.expand_path("../bin/tacit", __dir__)
    schema = File.expand_path("../../../examples/person.schema.json", __dir__)
    sidecar = File.expand_path("../../fixtures/marker-defaults.format.json", __dir__)
    args = [RbConfig.ruby, cli, "encode", schema, "-", "--format-config", sidecar]
    marked = "points\n  - sku A\n    qty 2\n  - sku B\n    qty 4\n"
    grouped = "points\n  sku A\n  qty 2\n\n  sku B\n  qty 4\n"
    [
      [[], marked],
      [%w[--markers --no-markers], grouped],
      [%w[--no-markers --markers], marked]
    ].each do |flags, expected|
      output, error, status = Open3.capture3(*args, *flags, stdin_data: input)
      assert status.success?, error
      assert_equal expected, output
    end
  end

  def test_cli_preserves_comments_and_literal_hashes
    fixture = JSON.parse(File.read(File.join(__dir__, "../../fixtures/format-comments.json")))
    cli = File.expand_path("../bin/tacit", __dir__)
    schema = File.expand_path("../../../examples/person.schema.json", __dir__)
    [%w[input text], %w[multilineInput multilineText], %w[scalarRowsInput scalarRowsText]].each do |input_key, text_key|
      expected = fixture.fetch(text_key)
      [fixture.fetch(input_key), expected].each do |input|
        output, error, status = Open3.capture3(RbConfig.ruby, cli, "format", schema, "-", stdin_data: input)
        assert status.success?, error
        assert_equal expected, output
        assert_empty error
      end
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

  def test_cli_warns_and_returns_unchanged_bytes_when_comment_restoration_is_unsafe
    fixture = JSON.parse(File.read(File.join(__dir__, "../../fixtures/format-comments.json")))
    input = fixture.fetch("fallbackInput")
    cli = File.expand_path("../bin/tacit", __dir__)
    schema = File.expand_path("../../../examples/person.schema.json", __dir__)
    preload = <<~RUBY
      cli = ARGV.shift
      require File.expand_path("../lib/tacit", File.dirname(cli))
      Tacit::FormatComments.define_singleton_method(:restore) { |*, **| nil }
      load cli
    RUBY
    output, error, status = Open3.capture3(RbConfig.ruby, "-e", preload, "--", cli, "format", schema, "-", stdin_data: input, binmode: true)

    assert status.success?, error
    assert_equal input.b, output
    assert_equal "warning: comments prevented reformatting, output unchanged\n", error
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
