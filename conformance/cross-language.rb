# frozen_string_literal: true

require_relative "../implementations/ruby/lib/tacit"

STDIN.each_line do |line|
  request = Tacit.parse_json(line)
  schema = request.fetch("schema")
  begin
    config = request["format_config"]
    encoded = Tacit.dump(
      request.fetch("value"), schema,
      tables: request.fetch("tables", false),
      positional: request.fetch("positional", false),
      format_config: config && Tacit::FormatConfig.new(config)
    )
    decoded = Tacit.load(request.fetch("text"), schema, exact_numbers: true)
    puts JSON.generate({ "text" => encoded, "value" => decoded })
  rescue StandardError => error
    puts JSON.generate({ "error" => error.message })
  end
end
