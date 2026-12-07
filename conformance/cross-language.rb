# frozen_string_literal: true

require_relative "../implementations/ruby/lib/tacit"

STDIN.each_line do |line|
  request = Tacit.parse_json(line)
  schema = request.fetch("schema")
  begin
    if (fixture = request["draft_fixture"])
      schema = Tacit.meta_light if schema == "meta-light"
      settings = fixture.fetch("options", {})
      options = {registry: settings.fetch("registry", []), draft: settings["draft"], strict: settings["strict"]}
      decoded = Tacit.load(fixture.fetch("input"), schema, exact_numbers: true, **options)
      output = Tacit.dump(decoded, schema, **options)
      value = Tacit.load(output, schema, exact_numbers: true, **options)
      puts JSON.generate({ "value" => decoded, "text" => output, "roundtrip" => value })
      next
    end
    config = request["format_config"]
    encoded = Tacit.dump(
      request.fetch("value"), schema,
      tables: request.fetch("tables", false),
      positional: request.fetch("positional", false),
      format_config: config && Tacit::FormatConfig.new(config)
    )
    decoded = Tacit.load(request.fetch("text"), schema, exact_numbers: true)
    reply = { "text" => encoded, "value" => decoded }
    if request.key?("recordSource")
      reply["record"] = Tacit.load(request.fetch("recordSource"), schema, exact_numbers: true)
    end
    puts JSON.generate(reply)
  rescue StandardError => error
    reply = { "error" => error.message }
    if error.is_a?(Tacit::Error)
      reply["kind"] = error.kind
      if error.is_a?(Tacit::SchemaError)
        reply["schemaPointer"] = error.schema_pointer
      else
        reply["line"] = error.message[/\Aline (\d+):/, 1]&.to_i
        reply["column"] = error.column if error.respond_to?(:column)
      end
    end
    puts JSON.generate(reply)
  end
end
