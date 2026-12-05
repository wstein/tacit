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
      "tags [admin dev]\naddress {zip=10115 city=Berlin}\n"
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
      "tags\n  - [1 2]\n"
    )
  end

  test "unaligned tables take precedence over optional markers" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"object","properties":{
      "sku":{"type":"string"},"qty":{"type":"integer"}
    }}}))
    value = JSON.decode!(~s([{"sku":"X-1","qty":10},{"sku":"Y 2","qty":3}]))
    assert_layout(value, schema, [tables: true, markers: true], "sku  qty\nX-1  10\nY 2  3\n")
    assert_layout(value, schema, [markers: true], "- sku X-1\n  qty 10\n- sku Y 2\n  qty 3\n")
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

  defp assert_layout(value, schema, options, expected) do
    encoded = Tacit.encode!(value, schema, options)
    assert encoded == expected
    assert JSON.encode!(Tacit.decode!(encoded, schema)) == JSON.encode!(value)
  end
end
