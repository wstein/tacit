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

    assert_raise Error, ~r/use `a: 1` or `a=1`/, fn ->
      Tacit.decode!(~s({"a":1}), object)
    end

    assert JSON.encode!(Tacit.decode!(~s({"a": 1}), object)) == ~s({"a":1})
    assert Tacit.decode!(~s({"a":1}), schema(~s({"type":"string"}))) == ~s({"a":1})
  end

  defp schema(source), do: JSON.decode!(source)
end
