# Round-trips the official JSON-Schema-Test-Suite through Tacit:
#   1. every schema, written with the meta-schema light   (dogfooding)
#   2. every valid instance, written with its own schema
# Usage: ruby test/suite_roundtrip.rb TESTS_DIR [--meta META_DIR] [--drafts] [-v]
#   --drafts: assume a draft per test case instead of "unknown":
#             *-legacy.json -> draft-07 (draft-04 for cases using "id"), others -> 2020-12
#   --meta: directory with the official meta-schema documents (schema.json, meta/*.json);
#           schemas are then written with the real 2020-12 meta-schema instead of meta-light.
require_relative "../lib/tacit"

dir = ARGV[0] or abort "usage: suite_roundtrip.rb TESTS_DIR [-v]"
verbose = ARGV.include?("-v")
registry = []
meta = Tacit.meta_light
if (i = ARGV.index("--meta"))
  registry = Tacit.load_registry(ARGV[i + 1])
  meta = registry.find { |d| d["$id"] == "https://json-schema.org/draft/2020-12/schema" } or abort "no 2020-12 meta"
end
stats = Hash.new(0)
failures = []

drafts = ARGV.include?("--drafts")

check = lambda do |kind, data, schema, where, reg = [], draft = nil|
  [false, true].each do |tables|
    text = Tacit.dump(data, schema, tables: tables, registry: reg, draft: draft)
    back = Tacit.load(text, schema, registry: reg, draft: draft)
    if JSON.generate(back) == JSON.generate(data)
      stats["#{kind} ok"] += 1
    else
      stats["#{kind} MISMATCH"] += 1
      failures << [where, kind, tables, text]
    end
  rescue Tacit::Error, StandardError => e
    stats["#{kind} ERROR"] += 1
    failures << [where, kind, tables, "#{e.class}: #{e.message}"]
  end
end

Dir.glob(File.join(dir, "**", "*.json")).sort.each do |file|
  doc = JSON.parse(File.read(file, encoding: "UTF-8"))
  doc["tests"].each do |tc|
    where = "#{File.basename(file)} / #{tc['description']}"
    check.call("schema", tc["schema"], meta, where, registry)
    draft = nil
    if drafts
      legacy = file.include?("legacy")
      draft = legacy ? (JSON.generate(tc["schema"]).include?('"id":') ? "draft-04" : "draft-07") : "2020-12"
    end
    tc["tests"].each do |t|
      check.call("instance", t["data"], tc["schema"], "#{where} / #{t['description']}", [], draft) if t["valid"]
    end
  end
end

stats.sort.each { |k, v| puts format("%-20s %d", k, v) }
failures.first(verbose ? 50 : 5).each do |where, kind, tables, info|
  puts "\n--- #{kind} (tables=#{tables}) #{where}\n#{info}"
end
exit(failures.empty? ? 0 : 1)
