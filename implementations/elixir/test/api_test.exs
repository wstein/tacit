defmodule Tacit.APITest do
  use ExUnit.Case, async: true

  alias Tacit.{Error, Object}

  test "decode returns values and structured syntax errors" do
    assert {:ok, %Object{entries: [{"name", "Ada"}]}} = Tacit.decode("name Ada\n")
    assert {:error, %Error{kind: "syntax", line: 2}} = Tacit.decode("name Ada\nname Grace\n")
  end

  test "encode returns text and structured type errors" do
    schema = %{"type" => "string"}
    assert {:ok, "Ada\n"} = Tacit.encode("Ada", schema)
    assert {:error, %Error{kind: "type", line: 1}} = Tacit.encode([], schema)
  end

  test "format returns text and structured syntax errors" do
    assert {:ok, "name Ada\n"} = Tacit.format("name: Ada\n")
    assert {:error, %Error{kind: "syntax", line: 2}} = Tacit.format("name Ada\nname Grace\n")
  end

  test "other exceptions propagate through all three wrappers" do
    assert_raise FunctionClauseError, fn -> Tacit.decode(:invalid) end
    assert_raise ArgumentError, fn -> Tacit.encode("Ada", nil, list_width: -1) end
    assert_raise ArgumentError, fn -> Tacit.format("name Ada\n", nil, list_width: -1) end
  end
end
