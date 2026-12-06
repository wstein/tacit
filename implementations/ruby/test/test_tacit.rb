require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../lib/tacit"

SCHEMA = JSON.parse(File.read(File.expand_path("../../fixtures/person-edge.schema.json", __dir__)))
EXAMPLE = JSON.parse(File.read(File.join(__dir__, "..", "examples", "person.json")))

class TestTacit < Minitest::Test
  def test_lite_meta_schema_copies_match
    directory = File.expand_path("../lib", __dir__)
    ts_path = File.expand_path("../../typescript/assets/meta_light.schema.json", __dir__)
    assert_equal Tacit.meta_light, JSON.parse(File.read(ts_path))
    assert_equal Tacit.meta_light, Tacit.load_schema(File.join(directory, "meta_light.schema.tacit"))
  end

  def test_native_json_schema_loading_rejects_malformed_surrogate_pairs
    Dir.mktmpdir do |directory|
      path = File.join(directory, "schema.json")
      ['{"title":"\uD800\u0041"}', '{"\uD800\uD800":1}'].each do |source|
        File.write(path, source)
        assert_raises(JSON::ParserError) { Tacit.load_schema(path) }
      end
      File.write(path, '{"title":"\uD83D\uDE00","type":1.0}')
      assert_equal({"title" => "😀", "type" => 1.0}, Tacit.load_schema(path))
    end
  end

  def test_bracketed_errors_preserve_the_surrogate_hint
    error = assert_raises(Tacit::Error) { Tacit.load('("\uD800"=1)') }
    assert_match(/line 1: invalid bracketed Tacit.*unpaired Unicode surrogate/, error.message)
  end

  def rt(data, tables)
    text = Tacit.dump(data, SCHEMA, tables: tables)
    back = Tacit.load(text, SCHEMA)
    assert_equal data, back, "round trip failed (tables=#{tables}):\n#{text}"
    text
  end

  def test_example_round_trip
    rt(EXAMPLE, false)
    rt(EXAMPLE, true)
  end

  def test_variant_a_shape
    text = Tacit.dump({ "name" => "Anna Schmidt", "zip" => "10115",
                            "orders" => [{ "id" => 1, "total" => 19.9 }, { "id" => 2, "total" => 5 }] },
                          SCHEMA)
    assert_equal <<~TXT, text
      name Anna Schmidt
      zip 10115
      orders
        id 1
        total 19.9

        id 2
        total 5
    TXT
  end

  def test_variant_b_table
    text = Tacit.dump({ "orders" => [{ "id" => 1, "total" => 19.9 }, { "id" => 22, "total" => 5 }] },
                          SCHEMA, tables: true)
    assert_equal <<~TXT, text
      orders
        id  total
        1   19.9
        22  5
    TXT
  end

  def test_row_separators_strip_only_ascii_spaces
    schema = {"type" => "array", "items" => {"type" => "array", "items" => {"type" => "string"}}}
    assert_match(/U\+000B/, assert_raises(Tacit::Error) { Tacit.load("A   \vB  \fC  \rD\n", schema) }.message)
    assert_equal [["A", "\vB", "\fC", "\rD"]], Tacit.load(%q(A   "\u000bB"  "\fC"  "\rD") + "\n", schema)
  end

  def test_edge_strings
    ["", " lead", "trail ", "null", "true", "123", "a  b", "\"q", "[x", "{y",
     "multi\nline", "a\n\nb", "tab\tx", "ünï €", "x\n  indented"].each do |s|
      rt({ "name" => s, "nick" => s, "tags" => [s], "mixed" => [s] }, false)
      rt({ "orders" => [{ "id" => 1, "note" => s }, { "id" => 2, "note" => nil }] }, true)
    end
  end

  def test_dogfood_schema_in_tacit
    meta = Tacit.meta_light
    txt = Tacit.dump(SCHEMA, meta)
    assert_equal SCHEMA, Tacit.load(txt, meta)
    assert_includes txt, "  nick\n    type\n      string\n      null\n"
    # the meta-schema light describes itself
    self_txt = Tacit.dump(meta, meta)
    assert_equal meta, Tacit.load(self_txt, Tacit.load(self_txt, meta))
  end

  def test_union_by_shape
    s = { "type" => "object", "properties" => {
      "flag" => { "type" => %w[object boolean], "properties" => { "x" => { "type" => "integer" } } },
      "any" => {}
    } }
    [{ "flag" => true }, { "flag" => { "x" => 1 } }, { "flag" => {} },
     { "any" => [1, "a", { "b" => [] }, [], nil, "- x", "null", "1"] }, { "any" => "text" }].each do |d|
      assert_equal d, Tacit.load(Tacit.dump(d, s), s)
    end
    assert_equal "any\n  - 1\n  - a\n  -\n    k v\n", Tacit.dump({ "any" => [1, "a", { "k" => "v" }] }, s)
  end

  def test_all_of_and_any_of
    s = { "$defs" => { "base" => { "type" => "object", "properties" => { "id" => { "type" => "integer" } } } },
          "allOf" => [{ "$ref" => "#/$defs/base" },
                      { "properties" => { "tags" => { "anyOf" => [{ "type" => "string" },
                                                                   { "type" => "array", "items" => { "enum" => %w[a b] } }] } } }] }
    d = { "id" => 7, "tags" => %w[a b] }
    text = Tacit.dump(d, s)
    assert_equal "id 7\ntags\n  a\n  b\n", text # typed via allOf, union picked by shape, no markers
    assert_equal d, Tacit.load(text, s)
    assert_equal({ "id" => 7, "tags" => "x" }, Tacit.load("id 7\ntags x\n", s))
  end

  def test_nested_arrays_rows_and_markers
    d = { "matrix" => [[1, 2, 3], [40, 5, 6]], "deep" => [[[1, 2], [3]], [[4]]] }
    text = Tacit.dump(d, SCHEMA)
    assert_includes text, "matrix\n  1   2  3\n  40  5  6\n"
    assert_includes text, "deep\n  -\n    1  2\n    3\n  -\n    4\n"
    assert_equal d, Tacit.load(text, SCHEMA)
  end

  def test_compact_object_items
    m = Tacit.meta_light
    s = { "allOf" => [{ "$ref" => "#/a" }, { "type" => "object", "properties" => { "x" => { "type" => "integer" } } },
                      true, { "true" => 1 }, { "[k" => 2 }, {}, { "enum" => ["a", { "k" => 1 }] }] }
    text = Tacit.dump(s, m)
    assert_includes text, "allOf\n  - $ref \"#/a\"\n  - type object\n    properties\n"
    assert_includes text, "  - true\n  - \"true\" 1\n  - \"[k\" 2\n  - {}\n"
    assert_includes text, "      - a\n      -\n        k 1\n" # strings allowed: objects keep the block form
    assert_equal s, Tacit.load(text, m)
  end

  # $ref next to $id / next to other keywords means different things per draft
  def types_of(schema, key, draft)
    e = Tacit::Encoder.new(schema, draft: draft)
    e.send(:types, e.send(:prop_schema, e.send(:resolve, schema), key))
  end

  def test_draft_semantics
    sibling_id = { "$id" => "http://x/base/",
                   "$defs" => { "foo" => { "$id" => "http://x/foo.json", "type" => "string" },
                                "base_foo" => { "$id" => "foo.json", "type" => "number" } },
                   "properties" => { "a" => { "$id" => "http://x/", "$ref" => "foo.json" } } }
    assert_equal ["string"], types_of(sibling_id, "a", "2020-12")
    assert_equal ["number"], types_of(sibling_id, "a", "draft-07")
    assert_equal [], types_of(sibling_id, "a", nil) # unknown draft: untyped, still lossless
    # $schema in the document wins over the default
    assert_equal ["number"], types_of(sibling_id.merge("$schema" => "http://json-schema.org/draft-07/schema#"), "a", "2020-12")

    siblings = { "properties" => { "a" => { "$ref" => "#/definitions/s", "type" => "integer" } },
                 "definitions" => { "s" => { "type" => "string" } } }
    assert_equal "a 5\n", Tacit.dump({ "a" => "5" }, siblings, draft: "draft-07") # sibling type ignored
    assert_equal "a \"5\"\n", Tacit.dump({ "a" => "5" }, siblings, draft: "2020-12") # contradiction: untyped

    legacy_id = { "id" => "http://x/root.json", "properties" => { "a" => { "$ref" => "item.json" } },
                  "definitions" => { "i" => { "id" => "item.json", "type" => "boolean" } } }
    assert_equal ["boolean"], types_of(legacy_id, "a", "draft-04")
    assert_equal [], types_of(legacy_id, "a", "2020-12") # "id" is no keyword there
    assert_raises(Tacit::Error) { Tacit.dump({}, {}, draft: "draft-99") }
  end

  def test_integral_floats_are_kept
    s = { "type" => "object", "properties" => { "n" => { "type" => "integer" }, "rows" => {
      "type" => "array", "items" => { "type" => "object", "properties" => { "a" => { "type" => "integer" }, "b" => { "type" => "number" } } } } } }
    d = { "n" => 1.0, "rows" => [{ "a" => 2.0, "b" => 1 }, { "a" => 3, "b" => 1.5 }] }
    text = Tacit.dump(d, s, tables: true)
    assert_equal "n 1.0\nrows\n  a    b\n  2.0  1\n  3    1.5\n", text
    back = Tacit.load(text, s)
    assert_equal JSON.generate(d), JSON.generate(back) # 1.0 stays 1.0, 1 stays 1
  end

  def test_alignment_uses_display_width
    s = { "type" => "array", "items" => { "type" => "object", "properties" => { "name" => { "type" => "string" }, "n" => { "type" => "integer" } } } }
    d = [{ "name" => "\u6771\u4EAC", "n" => 1 }, { "name" => "K\u00F6ln", "n" => 22 }, { "name" => "e\u0301", "n" => 3 }]
    text = Tacit.dump(d, s, tables: true)
    assert_equal ["name  n", "\u6771\u4EAC  1", "K\u00F6ln  22", "e\u0301     3"], text.lines.map(&:chomp)
    assert_equal d, Tacit.load(text, s)
  end

  # Without multi-line strings there are no text blocks, so a comment line at
  # any indentation, anywhere, must leave the data unchanged.
  def test_comment_fuzz_any_indent
    srand 7
    @strings = ["", "a", "a b", "# x", "#", "null", "12", "- x", "a  b"]
    1500.times do
      d = gen(SCHEMA)
      lines = Tacit.dump(d, SCHEMA, tables: [true, false].sample).lines
      rand(1..6).times do
        at = rand(0..lines.size)
        nxt = (lines[at..].find { |l| l.strip != "" } || "")[/\A */].size
        lines.insert(at, "#{' ' * [0, nxt, nxt + 2].sample}# c\n")
      end
      assert_equal d, Tacit.load(lines.join, SCHEMA), lines.join
    end
  end

  # every subschema gets a title and a tricky multi-line description
  def annotated(node)
    case node
    when Hash
      out = node.transform_values { |v| annotated(v) }
      if node.key?("type") || node.key?("$ref") || node.key?("allOf") || node.key?("anyOf") || node.key?("oneOf")
        out["title"] = "T #{node['type'] || 'ref'}"
        out["description"] = "line one\n\n# not a heading\n  indented  "
      end
      out
    when Array then node.map { |v| annotated(v) }
    else node
    end
  end

  def test_schema_annotations
    s = { "title" => "Order", "type" => "object", "properties" => {
      "id" => { "type" => "integer", "title" => "Order number" },
      "note" => { "type" => "string", "description" => "Free text.\nShown on the invoice." },
      "lines" => { "type" => "array", "items" => { "$ref" => "#/$defs/line" } } },
      "$defs" => { "line" => { "type" => "object", "properties" => {
        "sku" => { "type" => "string", "title" => "Article" }, "qty" => { "type" => "integer" } } } } }
    d = { "id" => 7, "note" => "a\nb", "lines" => [{ "sku" => "A", "qty" => 1 }, { "sku" => "B", "qty" => 2 }] }
    assert_equal <<~TXT, Tacit.dump(d, s, comments: true)
      # Order
      # Order number
      id 7
      # Free text.
      # Shown on the invoice.
      note
        a
        b
      lines
        # Article
        sku A
        qty 1

        sku B
        qty 2
    TXT
    assert_includes Tacit.dump(d, s, comments: true, tables: true), "lines\n  # sku: Article\n  sku  qty\n"
    [false, true].each { |t| assert_equal d, Tacit.load(Tacit.dump(d, s, comments: true, tables: t), s) }
  end

  def test_annotation_fuzz
    srand 11
    s = annotated(SCHEMA)
    meta = Tacit.meta_light
    500.times do
      d = gen(SCHEMA)
      [false, true].each do |t|
        text = Tacit.dump(d, s, comments: true, tables: t)
        assert_equal d, Tacit.load(text, s), text
      end
    end
    assert_equal s, Tacit.load(Tacit.dump(s, meta, comments: true), meta)
  end

  def test_comments
    text = <<~TXT
      # person record
      name Anna
        # comment deeper than its line: still a comment
      bio
        Intro
        # Heading
        body
      # between key and block
      address
        # inside an object
        city Berlin
      orders
        # header comment
        id  total
        # between rows
        1   2

      points
        sku a
        # inside an object item
        qty 1

        # before the second item
        sku b
        qty 2
      tags
        # inside a list
        "# not a comment"
    TXT
    d = Tacit.load(text, SCHEMA)
    assert_equal({ "name" => "Anna", "bio" => "Intro\n# Heading\nbody", "address" => { "city" => "Berlin" },
                   "orders" => [{ "id" => 1, "total" => 2 }],
                   "points" => [{ "sku" => "a", "qty" => 1 }, { "sku" => "b", "qty" => 2 }],
                   "tags" => ["# not a comment"] }, d)
    # the encoder quotes what would otherwise read as a comment
    out = Tacit.dump({ "tags" => ["#x"], "labels" => { "#k" => "#v" }, "bio" => "# Title\ntext" }, SCHEMA)
    assert_equal "tags\n  \"#x\"\nlabels\n  \"#k\" \"#v\"\nbio\n  # Title\n  text\n", out
    assert_equal "\"# x\"\n", Tacit.dump("# x", { "type" => "string" })
    assert_equal "bio \"x\\n# end\"\n", Tacit.dump({ "bio" => "x\n# end" }, SCHEMA) # no trailing "#" line in a text block
  end

  def test_markers_all_or_none
    assert_equal({ "tags" => %w[a b] }, Tacit.load("tags\n  - a\n  - b\n", SCHEMA)) # optional everywhere
    err = assert_raises(Tacit::Error) { Tacit.load("tags\n  a\n  - x\n", SCHEMA) }
    assert_match(/line 3: "- " item in a list without markers/, err.message)
    assert_raises(Tacit::Error) { Tacit.load("tags\n  - a\n  b\n", SCHEMA) }
  end

  def test_schema_header
    d = { "name" => "Anna" }
    text = Tacit.dump(d, SCHEMA, schema_ref: "https://example.com/person.schema.json")
    assert_equal "$schema https://example.com/person.schema.json\nname Anna\n", text
    dec = Tacit::Decoder.new(SCHEMA)
    assert_equal d, dec.decode("# header comes after comments too\n" + text)
    assert_equal "https://example.com/person.schema.json", dec.schema_ref
    assert_equal "my schemas/p.json", Tacit.schema_ref(Tacit.dump(d, SCHEMA, schema_ref: "my schemas/p.json"))
    # a data key "$schema" is quoted where the schema doesn't declare it
    any = { "type" => "object" }
    [{ "$schema" => "x", "a" => 1 }, { "a" => 1, "$schema" => "x" }].each do |v|
      t = Tacit.dump(v, any, schema_ref: "s.json")
      assert_includes t, "\"$schema\" x"
      assert_equal v, Tacit.load(t, any)
    end
    # in a JSON Schema document "$schema" is data (the meta-schema declares it)
    meta = Tacit.meta_light
    s = { "$schema" => "https://json-schema.org/draft/2020-12/schema", "type" => "string" }
    t = Tacit.dump(s, meta, schema_ref: "ignored")
    assert_equal "$schema https://json-schema.org/draft/2020-12/schema\ntype string\n", t
    assert_equal s, Tacit.load(t, meta)
    assert_equal "https://json-schema.org/draft/2020-12/schema", Tacit.schema_ref(t)
  end

  def test_load_file_follows_schema_ref
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "schemas"))
      File.write(File.join(dir, "schemas", "person.schema.tacit"), Tacit.dump(SCHEMA, Tacit.meta_light))
      File.write(File.join(dir, "a.tacit"), Tacit.dump(EXAMPLE, SCHEMA, schema_ref: "schemas/person.schema.tacit"))
      assert_equal EXAMPLE, Tacit.load_file(File.join(dir, "a.tacit")) # relative to the file
      File.write(File.join(dir, "b.tacit"), Tacit.dump(EXAMPLE, SCHEMA, schema_ref: "file://#{dir}/schemas/person.schema.tacit"))
      assert_equal EXAMPLE, Tacit.load_file(File.join(dir, "b.tacit"))
      File.write(File.join(dir, "c.tacit"), Tacit.dump(EXAMPLE, SCHEMA, schema_ref: "https://example.com/p"))
      err = assert_raises(Tacit::Error) { Tacit.load_file(File.join(dir, "c.tacit")) }
      assert_match(/URLs are not fetched. Use --registry or a local path/, err.message)
      assert_equal EXAMPLE, Tacit.load_file(File.join(dir, "c.tacit"), registry: [SCHEMA.merge("$id" => "https://example.com/p")])
      File.write(File.join(dir, "d.tacit"), "name x\n")
      assert_raises(Tacit::Error) { Tacit.load_file(File.join(dir, "d.tacit")) }
    end
  end

  def test_optional_colon_after_key
    text = <<~TXT
      $schema: person.schema.tacit
      name: Anna Schmidt
      address:
        city: Berlin
      labels:
        "pt br": Olá
        url: http://x.de/a:b
      orders:
        id: 1
        total: 2
      points
        sku  qty
        a    1
    TXT
    assert_equal({ "name" => "Anna Schmidt", "address" => { "city" => "Berlin" },
                   "labels" => { "pt br" => "Olá", "url" => "http://x.de/a:b" },
                   "orders" => [{ "id" => 1, "total" => 2 }], "points" => [{ "sku" => "a", "qty" => 1 }] },
                 Tacit.load(text, SCHEMA))
    assert_equal "person.schema.tacit", Tacit.schema_ref(text)
    m = Tacit.meta_light
    assert_equal({ "anyOf" => [{ "type" => "string" }] }, Tacit.load("anyOf:\n  - type: string\n", m))
    # keys that really end with ":" are quoted; colons inside a key are fine
    out = Tacit.dump({ "labels" => { "k:" => "v", "a:b" => "w", ":" => "z" } }, SCHEMA)
    assert_equal "labels\n  \"k:\" v\n  a:b w\n  : z\n", out
    assert_equal({ "labels" => { "k:" => "v", "a:b" => "w", ":" => "z" } }, Tacit.load(out, SCHEMA))
    assert_equal({ "labels" => { "k:" => "v" } }, Tacit.load("labels\n  \"k:\": v\n", SCHEMA))
  end

  def test_lenient_missing_blank_line
    text = "orders\n  id 1\n  total 2\n  id 2\n  total 3\n"
    assert_equal({ "orders" => [{ "id" => 1, "total" => 2 }, { "id" => 2, "total" => 3 }] },
                 Tacit.load(text, SCHEMA))
  end

  def test_errors_have_line_numbers
    err = assert_raises(Tacit::Error) { Tacit.load("name x\nage abc\n", SCHEMA) }
    assert_match(/line 2/, err.message)
    err = assert_raises(Tacit::Error) { Tacit.load("orders\n  id  total\n  1  2  3\n", SCHEMA) }
    assert_match(/line 3: 3 cells/, err.message)
  end

  # ---- fuzz: random documents generated from the schema
  STRINGS = ["", " lead", "trail ", "null", "true", "false", "123", "-4.5", "a  b", "\"q", "[x", "{y",
             "multi\nline", "a\n\nb", "x\n  indented", "end\n", "\nstart", "tab\tx", "ünï €",
             "# hash", "#", "Anna Schmidt", "k v w", "cr\r\nlf", "  ",
             "intro\n# Heading\nbody", "# Top\nx", "x\n# end", "a\n\n# b"].freeze
  KEYS = ["a b", "", "k", "\"q", "null", "x", "#k", "-", "k:", ":", "a:b", "x::"].freeze

  ANY = %w[string integer number boolean null object array].freeze

  # Generates data from the *effective* schema (after $ref/allOf/anyOf merging),
  # so the fuzz also exercises the schema resolver.
  def eff = (@eff ||= Tacit::Encoder.new(SCHEMA))

  def gen(raw, depth = 0, s: eff.send(:resolve, raw))
    types = eff.send(:types, s)
    types = ANY if types.empty?
    t = types.sample
    t = %w[string integer null].sample if depth > 4 && %w[object array].include?(t)
    case t
    when "null" then nil
    when "string" then (@strings || STRINGS).sample
    when "integer" then rand(-1000..1000)
    when "number" then [rand(-1000..1000), rand.round(3) * 100].sample
    when "boolean" then [true, false].sample
    when "array"
      n = depth > 3 ? 0 : [0, 1, 2, 3].sample
      Array.new(n) { gen(nil, depth + 1, s: eff.send(:item_schema, s)) }
    when "object"
      keys = (s["properties"] || {}).keys.select { rand < 0.7 }
      keys += KEYS.sample(rand(0..2)) unless s["properties"]
      keys.to_h { |k| [k, gen(nil, depth + 1, s: eff.send(:prop_schema, s, k))] }
    end
  end

  def test_fuzz
    srand 42
    3000.times do
      d = gen(SCHEMA)
      rt(d, false)
      text = rt(d, true)
      # comments at column 0 may go anywhere without changing the data
      lines = text.lines
      rand(1..4).times { lines.insert(rand(0..lines.size), "# note #{rand(9)}\n") }
      assert_equal d, Tacit.load(lines.join, SCHEMA), "comments changed the data:\n#{lines.join}"
    end
  end

  def test_draft_2020_12_meta_schema_registry
    directory = File.expand_path("../../../examples/json-schema-2020-12", __dir__)
    files = Dir.glob(File.join(directory, "**", "*.tacit")).sort
    assert_equal 8, files.length
    files.each do |file|
      expected = JSON.parse(File.read(file.sub(/\.tacit\z/, ".json")))
      assert_equal JSON.generate(expected), JSON.generate(Tacit.load_schema(file)), file
    end
    assert_equal 8, Tacit.load_registry(directory).length

    Dir.mktmpdir do |dir|
      files.each do |file|
        target = File.join(dir, file.delete_prefix(directory + "/"))
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(file, target)
      end
      registry = Tacit.load_registry(dir)
      assert_equal 8, registry.length
      ref = "https://json-schema.org/draft/2020-12/schema"
      probe = File.join(dir, "probe.tacit")
      File.write(probe, "$schema #{ref}\n$id 42\nnot\n  $id 43\n")
      expected = { "$schema" => ref, "$id" => "42", "not" => { "$id" => "43" } }
      assert_equal expected, Tacit.load_file(probe, registry: registry)
      File.unlink(probe)

      File.write(File.join(dir, "duplicate.json"), JSON.generate("$id" => ref, "type" => "string"))
      error = assert_raises(Tacit::Error) { Tacit.load_registry(dir) }
      assert_match(/Conflicting registry schema/, error.message)
    end
  end

  def test_registry_headers_resolve_across_filenames
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.tacit"), "$schema https://example.test/meta#\n$id https://example.test/entry\nlabel 42\n")
      File.write(File.join(dir, "z.tacit"), "$schema https://example.test/meta#\n$id https://example.test/meta\nproperties\n  label string\n")
      registry = Tacit.load_registry(dir)
      entry = registry.find { |schema| schema["$id"] == "https://example.test/entry" }
      assert_equal "42", entry["label"]

      File.write(File.join(dir, "b.tacit"), "$schema https://example.test/missing\n$id https://example.test/b\n")
      File.write(File.join(dir, "c.tacit"), "$schema https://example.test/other\n$id https://example.test/c\n")
      error = assert_raises(Tacit::Error) { Tacit.load_registry(dir) }
      assert_match(/Unresolved registry schema headers/, error.message)
      assert_includes error.message, "b.tacit: Schema https://example.test/missing"
      assert_includes error.message, "c.tacit: Schema https://example.test/other"
      assert_includes error.message, "URLs are not fetched. Use --registry or a local path"

      File.write(File.join(dir, "b.tacit"), "$schema https://example.test/c\n$id https://example.test/b\n")
      File.write(File.join(dir, "c.tacit"), "$schema https://example.test/b\n$id https://example.test/c\n")
      error = assert_raises(Tacit::Error) { Tacit.load_registry(dir) }
      assert_match(/Unresolved registry schema headers/, error.message)
    end
  end
end
