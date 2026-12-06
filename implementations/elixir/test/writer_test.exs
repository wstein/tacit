defmodule Tacit.WriterTest do
  use ExUnit.Case, async: true

  alias Tacit.JSON

  test "flat brackets precede inline forms" do
    schema = JSON.decode!(~s({"type":"object","properties":{
      "tags":{"type":"array","items":{"type":"string"}},
      "address":{"type":"object","properties":{"zip":{"type":"string"},"city":{"type":"string"}}}
    }}))
    value = JSON.decode!(~s({"tags":["admin","dev"],"address":{"zip":"10115","city":"Berlin"}}))

    assert_layout(
      value,
      schema,
      [flat_brackets: true, inline_lists: true, inline_maps: true],
      "tags [admin dev]\naddress {zip: 10115, city: Berlin}\n"
    )

    assert_layout(
      value,
      schema,
      [inline_lists: true, inline_maps: true],
      "tags admin dev\naddress zip 10115 city Berlin\n"
    )
  end

  test "nested values fall back to the base form" do
    schema = JSON.decode!(~s({"type":"object","properties":{"tags":{"type":"array",
      "items":{"type":"array","items":{"type":"integer"}}}}}))
    value = JSON.decode!(~s({"tags":[[1,2]]}))

    assert_layout(
      value,
      schema,
      [flat_brackets: true, inline_lists: true],
      "tags\n  1  2\n"
    )
  end

  test "aligned tables take precedence over optional markers" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"object","properties":{
      "sku":{"type":"string"},"qty":{"type":"integer"}
    }}}))
    value = JSON.decode!(~s([{"sku":"X-1","qty":10},{"sku":"Y 2","qty":3}]))
    assert_layout(value, schema, [tables: true, markers: true], "sku  qty\nX-1  10\nY 2  3\n")
    assert_layout(value, schema, [markers: true], "- sku X-1\n  qty 10\n- sku Y 2\n  qty 3\n")
  end

  test "table padding measures CJK, combining marks, and emoji graphemes" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"object","properties":{
      "n":{"type":"string"},"score":{"type":"integer"}
    }}}))
    value = JSON.decode!(~s([{"n":"東京","score":1},{"n":"é","score":2},{"n":"👩‍💻","score":3}]))
    assert_layout(value, schema, [tables: true], "n     score\n東京  1\né     2\n👩‍💻    3\n")
  end

  test "root scalar strings that resemble schema headers stay data" do
    schema = JSON.decode!(~s({"type":"string"}))

    for value <- ["$schema: foo", "$schema foo"] do
      assert_layout(value, schema, [], JSON.encode!(value) <> "\n")
    end

    list_schema = JSON.decode!(~s({"type":"array","items":{"type":"string"}}))
    assert_layout(["$schema: foo", "next"], list_schema, [], "\"$schema: foo\"\nnext\n")
  end

  test "aligned tables quote first cells that resemble comments or markers" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"object","properties":{
      "first":{"type":"string"},"second":{"type":"string"}
    }}}))

    value =
      JSON.decode!(
        ~s([{"first":"#hidden","second":"#data"},{"first":"- marker","second":"value"}])
      )

    assert_layout(
      value,
      schema,
      [tables: true],
      "first       second\n\"#hidden\"   \"#data\"\n\"- marker\"  value\n"
    )
  end

  test "unmarked array rows quote the first cell before emitting a line" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"array","items":{"type":"string"}}}))
    value = [["#hidden", "#data"], ["- marker", "value"], ["[left]", "right"]]

    assert_layout(
      value,
      schema,
      [],
      "\"#hidden\"  \"#data\"\n\"- marker\"  value\n\"[left]\"  right\n"
    )
  end

  test "tables fall back to key lines for a heading containing NBSP" do
    schema =
      JSON.decode!(
        ~s({"type":"array","items":{"type":"object","additionalProperties":{"type":"string"}}})
      )

    value = JSON.decode!(~s([{"a\u00A0b":"left","next":"right"}]))

    assert_layout(value, schema, [tables: true], ~s("a\u00A0b" left\nnext right\n))
  end

  test "flat brackets quote protected whitespace inside strings" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"string"}}))
    value = ["a\uFEFFb", "a\u00A0b"]

    assert_layout(value, schema, [flat_brackets: true], ~s(["a\uFEFFb" "a\u00A0b"]\n))
  end

  test "flat brackets keep U+180E as an unquoted data character" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"string"}}))
    value = ["\u180Ex", "x\u180E"]

    assert_layout(value, schema, [flat_brackets: true], "[\u180Ex x\u180E]\n")
  end

  test "flat brackets quote delimiter and quote characters in map keys" do
    value = %Tacit.Object{entries: [{"a]b", "one"}, {"a\"b", "two"}]}
    schema = JSON.decode!(~s({"type":"object","additionalProperties":{"type":"string"}}))
    expected = "{\"a]b\": one, \"a\\\"b\": two}\n"
    assert_layout(value, schema, [flat_brackets: true], expected)

    nested_schema = JSON.decode!(~s({"type":"object","properties":{
      "payload":{"type":"object","additionalProperties":{"type":"string"}}
    }}))
    nested = %Tacit.Object{entries: [{"payload", value}]}
    assert_layout(nested, nested_schema, [flat_brackets: true], "payload " <> expected)
  end

  test "colon, Boolean and comma preferences compose" do
    schema = JSON.decode!(~s({"type":"object","properties":{
      "active":{"type":"boolean"},"tags":{"type":"array","items":{"type":"string"}}
    }}))
    value = JSON.decode!(~s({"active":true,"tags":["admin","on call"]}))

    assert_layout(
      value,
      schema,
      [key_colon: :prefer, boolean_style: :yes_no, inline_lists: true, list_separator: :comma],
      "active: yes\ntags: admin, on call\n"
    )
  end

  test "formatter retains a schema header and can change its colon style" do
    schema = JSON.decode!(~s({"type":"object"}))
    source = ~s($schema "person schema.tacit"\nname  Anna\n)

    assert Tacit.format!(source, schema, key_colon: :prefer) ==
             ~s($schema: "person schema.tacit"\nname: Anna\n)
  end

  test "a schema data property suppresses a generated header" do
    schema = JSON.decode!(~s({"type":"object","properties":{"$schema":{"type":"string"}}}))
    value = JSON.decode!(~s({"$schema":"data"}))

    assert Tacit.encode!(value, schema, schema_ref: "external.schema.tacit") ==
             Tacit.encode!(value, schema)
  end

  test "formatting a schema data property does not parse it as a header" do
    schema =
      JSON.decode!(
        ~s({"type":"object","properties":{"$schema":{"type":"array","items":{"type":"string"}}}})
      )

    source = ~s($schema "a b" c\n)
    assert Tacit.format!(source, schema) == ~s("$schema"\n  a b\n  c\n)
  end

  test "schema comments take precedence over a bracketed layout" do
    schema =
      JSON.decode!(
        ~s({"type":"object","properties":{"name":{"type":"string","title":"Full name"}}})
      )

    value = JSON.decode!(~s({"name":"Anna Schmidt"}))

    assert_layout(
      value,
      schema,
      [nested_brackets: true, comments: true],
      "# Full name\nname Anna Schmidt\n"
    )
  end

  defp assert_layout(value, schema, options, expected) do
    encoded = Tacit.encode!(value, schema, options)
    assert encoded == expected
    assert JSON.encode!(Tacit.decode!(encoded, schema)) == JSON.encode!(value)
  end
end
