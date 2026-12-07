require "minitest/autorun"
require_relative "../lib/tacit"

class Conformance < Minitest::Test
  directory = File.expand_path("../../../conformance", __dir__)
  files = [File.join(directory, "cases/core.json"), *Dir.glob(File.join(directory, "draft-0.10/*.json")).sort]

  test_names = {}
  files.each do |file|
    Tacit.parse_json(File.read(file, encoding: "UTF-8")).each do |fixture|
      test_name = "test_#{fixture.fetch('name').tr(' ', '_')}"
      if test_names.key?(test_name)
        raise ArgumentError, "Duplicate conformance test #{test_name.inspect} in #{test_names.fetch(test_name)} and #{file}"
      end
      test_names[test_name] = file
      define_method(test_name) do
        schema = fixture["schema"]
        schema = Tacit.meta_light if schema == "meta-light"
        opts = fixture.fetch("options", {}).transform_keys(&:to_sym)
        opts[:inline_lists] = opts.delete(:inlineLists) if opts.key?(:inlineLists)
        opts[:inline_maps] = opts.delete(:inlineMaps) if opts.key?(:inlineMaps)
        opts[:list_width] = opts.delete(:listWidth) if opts.key?(:listWidth)
        opts[:schema_format] = opts.delete(:schemaFormat) if opts.key?(:schemaFormat)
        opts[:schema_ref] = opts.delete(:schemaRef) if opts.key?(:schemaRef)
        opts[:format_config] = Tacit::FormatConfig.new(opts.delete(:formatConfig)) if opts.key?(:formatConfig)
        decode_opts = opts.slice(:registry, :draft, :strict).merge(exact_numbers: true)
        input = fixture["input"] || fixture.fetch("text")
        if fixture.key?("diagnostic")
          diagnostic = fixture.fetch("diagnostic")
          assert_kind_of Hash, diagnostic
          kind = diagnostic.fetch("kind")
          if kind == "schema"
            error = assert_raises(Tacit::SchemaError) { Tacit.load(input, schema, **decode_opts) }
            assert_equal diagnostic.fetch("schemaPointer"), error.schema_pointer
            assert_includes(error.message, diagnostic["includes"]) if diagnostic.key?("includes")
            next
          end
          line = diagnostic.fetch("line")
          assert_includes %w[syntax type], kind
          assert(line.is_a?(Integer) && line.positive?, "expected a 1-based diagnostic line")
          error = assert_raises(Tacit::Error) { Tacit.load(input, schema, **decode_opts) }
          assert_match(/\Aline #{line}:/, error.message)
          assert_equal kind, error.kind
          assert_equal diagnostic["column"], error.column if diagnostic.key?("column")
          assert_includes(error.message, diagnostic["includes"]) if diagnostic.key?("includes")
          assert(error.message.end_with?(diagnostic["suffix"]), error.message) if diagnostic.key?("suffix")
        else
          value = fixture.fetch("value")
          decoded = Tacit.load(input, schema, **decode_opts)
          assert_equal JSON.generate(value), JSON.generate(decoded)
          next if fixture["readerOnly"] == true

          if fixture.key?("text")
            assert_equal fixture["text"], Tacit.dump(value, schema, **opts)
          else
            output = Tacit.dump(decoded, schema, **opts)
            assert_equal JSON.generate(value), JSON.generate(Tacit.load(output, schema, **decode_opts))
          end
        end
      end
    end
  end
end
