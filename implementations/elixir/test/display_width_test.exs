defmodule Tacit.DisplayWidthTest do
  use ExUnit.Case, async: true

  alias Tacit.{DisplayWidth, JSON, Number, Object}

  test "shared Unicode display width" do
    path = Path.expand("../../../conformance/display-width.json", __DIR__)

    for fixture <- path |> File.read!() |> JSON.decode!() do
      %Number{source: width} = Object.get(fixture, "width", nil)
      name = Object.get(fixture, "name", nil)

      assert DisplayWidth.measure(Object.get(fixture, "text", nil)) == String.to_integer(width),
             name
    end
  end
end
