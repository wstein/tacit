defmodule Tacit.FormSelectionTest do
  use ExUnit.Case, async: true

  alias Tacit.{Error, JSON}

  test "a bracketed alias follows its effective item schema" do
    source = "[yes no on off]\n"

    assert Tacit.decode!(source, schema(~s({"type":"array","items":{"type":"boolean"}}))) ==
             [true, false, true, false]

    assert Tacit.decode!(
             source,
             schema(~s({"type":"array","items":{"type":["boolean","string"]}}))
           ) == ["yes", "no", "on", "off"]
  end

  test "a bracketed quoted alias stays a string" do
    assert Tacit.decode!("[\"yes\"]\n", schema(~s({"type":"array","items":{"type":"string"}}))) ==
             ["yes"]
  end

  test "a bracket opener selects Tacit syntax when a container is allowed" do
    object = schema(~s({"type":"object"}))

    assert_raise Error, ~r/use `\{a: 1\}` or `\(a=1\)`/, fn ->
      Tacit.decode!(~s({"a":1}), object)
    end

    assert JSON.encode!(Tacit.decode!(~s({"a": 1}), object)) == ~s({"a":1})
    assert Tacit.decode!(~s({"a":1}), schema(~s({"type":"string"}))) == ~s({"a":1})
  end

  test "a non-compact marked item cannot continue as an object" do
    union = schema(~s({"type":"array","items":{"type":["object","string"]}}))
    compact = schema(~s({"type":"array","items":{"type":"object"}}))

    assert Tacit.decode!("- a=1 b=2\n", union) == ["a=1 b=2"]

    assert_raise Error, ~r/line 1: value and indented block/, fn ->
      Tacit.decode!("- a=1 b=2\n  c 3\n", union)
    end

    assert JSON.encode!(Tacit.decode!("- a=1 b=2\n  c 3\n", compact)) ==
             ~s([{"a":1,"b":2,"c":3}])
  end

  test "only valid positional declarations enable a positional prefix" do
    for declaration <- [
          ~s("x-tacit-positional":["x"],"properties":{"x":{"type":"string"}}),
          ~s("x-tacit-positional":["x","x"],"properties":{"x":{"type":"string"}}),
          ~s("x-tacit-positional":["x","y"],"properties":{"x":{"type":"string"}}),
          ~s("x-tacit-positional":["x","y"],"properties":{"x":{"type":"array"},"y":{"type":"string"}})
        ] do
      document = schema(~s({"type":"object","properties":{"a":{"type":"object",#{declaration}}}}))

      assert_raise Error, ~r|schema /properties/a/x-tacit-positional:|, fn ->
        Tacit.decode!("a demo\n", document)
      end
    end

    document =
      schema(
        ~s({"type":"object","properties":{"a":{"type":"object","x-tacit-positional":["x","y"],"properties":{"x":{"type":"string"},"y":{"type":"string"}}}}})
      )

    assert JSON.encode!(Tacit.decode!("a demo\n", document)) == ~s({"a":{"x":"demo"}})
    assert JSON.encode!(Tacit.decode!("a y demo\n", document)) == ~s({"a":{"y":"demo"}})
  end

  test "root distinguishes empty, scalar, row, and block forms" do
    assert_decodes("# only a comment\n", ~s({"type":["object","array","string"]}), "{}")
    assert_decodes("$schema person.tacit\n", ~s({"type":"array"}), "[]")
    assert_decodes("42\n", "{}", "42")
    assert_decodes("id 42\n", "{}", ~s({"id":42}))

    assert_decodes(
      "[1]  2\n",
      ~s({"type":"array","items":{"type":"array","items":{"type":["array","integer"]}}}),
      "[[[1],2]]"
    )

    assert_raise Error, ~r/block is not a valid integer/, fn ->
      Tacit.decode!("1\n2\n", schema(~s({"type":"integer"})))
    end
  end

  test "effective item schemas select tables, grouped objects, rows or lists" do
    row = "name  qty\nBolt  2\n"

    assert_decodes(
      row,
      ~s({"type":"array","items":{"type":"object"}}),
      ~s([{"name":"Bolt","qty":2}])
    )

    assert_decodes(
      row,
      ~s({"type":"array","items":{"type":"string"}}),
      ~s(["name  qty","Bolt  2"])
    )

    assert_decodes(
      "name Bolt\nname Nut\n",
      ~s({"type":"array","items":{"type":"object"}}),
      ~s([{"name":"Bolt"},{"name":"Nut"}])
    )

    assert_decodes("1 2\n3 4\n", ~s({"type":"array","items":{"type":"integer"}}), "[1,2,3,4]")

    assert_decodes(
      "1  2\n3  4\n",
      ~s({"type":"array","items":{"type":"array","items":{"type":"integer"}}}),
      "[[1,2],[3,4]]"
    )
  end

  test "keyed tokens select the literal, inline list, inline map, or assignment form" do
    assert_decodes(
      "a 1 2\n",
      ~s({"type":"object","properties":{"a":{"type":"array","items":{"type":"integer"}}}}),
      ~s({"a":[1,2]})
    )

    object = ~s({"type":"object","properties":{"a":{"type":"object"}}})
    assert_decodes("a x 1\n", object, ~s({"a":{"x":1}}))
    assert_decodes("a x=1\n  y 2\n", object, ~s({"a":{"x":1,"y":2}}))
    assert_decodes("a x=1\n", "{}", ~s({"a":"x=1"}))
    assert_decodes("a x=1 y=2\n", "{}", ~s({"a":{"x":1,"y":2}}))
    assert_decodes("a \"1 2\"\n", "{}", ~s({"a":"1 2"}))

    assert_raise Error, ~r/remove the spaces around/, fn ->
      Tacit.decode!("a x= 1\n", schema(object))
    end

    assert_raise Error, ~r/value and indented block/, fn ->
      Tacit.decode!("a {x: 1}\n  y 2\n", schema(object))
    end
  end

  test "bare members and markers use the child schema or empty form" do
    assert_decodes("a\n  k v\n", "{}", ~s({"a":{"k":"v"}}))

    assert_decodes(
      "a\n  k v\n    more\n",
      ~s({"type":"object","properties":{"a":{"type":"string"}}}),
      ~S({"a":"k v\n  more"})
    )

    assert_decodes(
      "-\n  k v\n-\n",
      ~s({"type":"array","items":{"type":"object"}}),
      ~s([{"k":"v"},{}])
    )

    assert_decodes("- 1\n", ~s({"type":["array","object"]}), "[1]")
    assert_decodes("k 1\n", ~s({"type":["array","object"]}), ~s({"k":1}))
  end

  test "text blocks are the string fallback after eligible container forms" do
    source = "note\n  first\n  second\n"

    assert_decodes(
      source,
      ~s({"type":"object","properties":{"note":{"type":["string","null"]}}}),
      ~S({"note":"first\nsecond"})
    )

    assert_decodes(
      "note\n  \tfirst\n  second\n",
      ~s({"type":"object","properties":{"note":{"type":["string","null"]}}}),
      ~S({"note":"\tfirst\nsecond"})
    )

    assert_decodes(
      source,
      ~s({"type":"object","properties":{"note":{"type":["string","array"],"items":{"type":"string"}}}}),
      ~s({"note":["first","second"]})
    )

    assert_decodes(
      "note\n  first one\n  second two\n",
      ~s({"type":"object","properties":{"note":{"type":["string","object"]}}}),
      ~s({"note":{"first":"one","second":"two"}})
    )
  end

  test "subschema shorthand selects type names, enum tokens and marked references" do
    document = "type string \"null\"\nenum 1 \"1\"\nanyOf\n  - string\n  - $ref \"#/$defs/x\"\n"
    actual = Tacit.decode!(document, Tacit.Schema.meta_light())

    assert JSON.encode!(actual) ==
             ~s({"type":["string","null"],"enum":[1,"1"],"anyOf":[{"type":"string"},{"$ref":"#/$defs/x"}]})
  end

  defp assert_decodes(source, definition, expected) do
    assert JSON.encode!(Tacit.decode!(source, schema(definition))) == expected
  end

  defp schema(source), do: JSON.decode!(source)
end
