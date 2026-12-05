defmodule Tacit.ValueTest do
  use ExUnit.Case, async: true

  test "retains object order and numeric lexemes without converting through float" do
    source = ~s({"z":1e400,"a":-0,"integer":9007199254740993,"decimal":0.00100})
    assert source == source |> Tacit.JSON.decode!() |> Tacit.JSON.encode!()

    assert source ==
             source
             |> Tacit.JSON.decode!()
             |> Tacit.encode!()
             |> Tacit.decode!()
             |> Tacit.JSON.encode!()
  end
end
