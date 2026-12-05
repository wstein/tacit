require "minitest/autorun"
require_relative "../lib/tacit"

class Conformance < Minitest::Test
  fixtures = Tacit.parse_json(File.read(File.join(__dir__, "../../../conformance/cases/core.json"), encoding: "UTF-8"))

  fixtures.each do |fixture|
    define_method("test_#{fixture.fetch('name').tr(' ', '_')}") do
      schema = fixture["schema"]
      schema = Tacit.meta_light if schema == "meta-light"
      opts = fixture.fetch("options", {}).transform_keys(&:to_sym)
      opts[:inline_lists] = opts.delete(:inlineLists) if opts.key?(:inlineLists)
      opts[:inline_maps] = opts.delete(:inlineMaps) if opts.key?(:inlineMaps)
      opts[:list_width] = opts.delete(:listWidth) if opts.key?(:listWidth)
      opts[:schema_format] = opts.delete(:schemaFormat) if opts.key?(:schemaFormat)
      opts[:schema_ref] = opts.delete(:schemaRef) if opts.key?(:schemaRef)
      opts[:format_config] = Tacit::FormatConfig.new(opts.delete(:formatConfig)) if opts.key?(:formatConfig)
      decode_opts = opts.slice(:registry, :draft).merge(exact_numbers: true)
      input = fixture["input"] || fixture.fetch("text")
      if fixture.key?("errorLine")
        error = assert_raises(Tacit::Error) { Tacit.load(input, schema, **decode_opts) }
        assert_match(/\Aline #{fixture.fetch("errorLine")}:/, error.message)
        assert_includes(error.message, fixture.fetch("errorMessage")) if fixture.key?("errorMessage")
        assert(error.message.end_with?(fixture.fetch("errorMessageSuffix")), error.message) if fixture.key?("errorMessageSuffix")
      else
        value = fixture.fetch("value")
        assert_equal JSON.generate(value), JSON.generate(Tacit.load(input, schema, **decode_opts))
        assert_equal fixture.fetch("text"), Tacit.dump(value, schema, **opts)
      end
    end
  end
end

class Draft010Conformance < Minitest::Test
  directory = File.expand_path("../../../conformance/draft-0.10", __dir__)
  Dir.glob(File.join(directory, "*.json")).sort.each do |file|
    Tacit.parse_json(File.read(file, encoding: "UTF-8")).each do |fixture|
      define_method("test_#{fixture.fetch('name').tr(' ', '_')}") do
        schema = fixture.fetch("schema")
        input = fixture.fetch("input")
        if fixture.key?("error")
          error = assert_raises(Tacit::Error) { Tacit.load(input, schema, exact_numbers: true) }
          kind = error.message.include?(" is not a valid ") ? "type" : "syntax"
          assert_equal fixture.fetch("error"), kind
          assert_includes error.message, fixture.fetch("hint") if fixture.key?("hint")
        else
          value = Tacit.load(input, schema, exact_numbers: true)
          assert_equal JSON.generate(fixture.fetch("value")), JSON.generate(value)
          assert_equal JSON.generate(value), JSON.generate(Tacit.load(Tacit.dump(value, schema), schema, exact_numbers: true))
        end
      end
    end
  end
end
