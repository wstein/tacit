# frozen_string_literal: true

require_relative "../implementations/ruby/lib/tacit"

STDIN.each_line do |line|
  request = Tacit.parse_json(line)
  schema = request.fetch("schema")
  begin
    if (fixture = request["draft_fixture"])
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
    puts JSON.generate({ "error" => error.message })
  end
end
