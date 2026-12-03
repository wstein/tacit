require_relative "../../implementations/ruby/lib/tacit"
C = File.join(__dir__, "cases"); T = File.join(__dir__, "reference")
def diffs(a, b, path = "$", out = [])
  if a.is_a?(Hash) && b.is_a?(Hash)
    (a.keys | b.keys).each { |k| diffs(a[k], b[k], "#{path}.#{k}", out) unless a.key?(k) && b.key?(k) && JSON.generate(a[k]) == JSON.generate(b[k]) }
    (a.keys - b.keys).each { |k| } 
  elsif a.is_a?(Array) && b.is_a?(Array) && a.size == b.size
    a.each_index { |i| diffs(a[i], b[i], "#{path}[#{i}]", out) }
  elsif JSON.generate(a) != JSON.generate(b)
    out << "#{path}: expected #{JSON.generate(a)[0, 50]} got #{JSON.generate(b)[0, 50]}"
  end
  out
end
j = ->(f) { JSON.parse(File.read(f, encoding: "UTF-8")) }
%w[haiku sonnet opus].each do |m|
  o = File.join(__dir__, "out", m)
  puts "== #{m}"
  [["shop.tacit", "shop.json", "shop.schema.json"], ["config.tacit", "config.json", "config.schema.json"],
   ["user.schema.tacit", "user.schema.json", "meta.schema.json"]].each do |out, want, schema|
    begin
      got = Tacit.load(File.read("#{o}/#{out}", encoding: "UTF-8"), j["#{C}/#{schema}"])
      d = diffs(j["#{C}/#{want}"], got)
      puts "  #{out}: #{d.empty? ? 'OK' : "#{d.size} diff(s)"}"; d.each { |x| puts "      #{x}" }
    rescue Tacit::Error, JSON::ParserError => e
      puts "  #{out}: PARSE ERROR #{e.message[0, 100]}"
    end
  end
  begin
    d = diffs(j["#{T}/read.json"], j["#{o}/read.json"])
    puts "  read.json: #{d.empty? ? 'OK' : "#{d.size} diff(s)"}"; d.each { |x| puts "      #{x}" }
  rescue JSON::ParserError => e
    puts "  read.json: INVALID JSON"
  end
end
