defmodule Tacit.FormatLayoutTest do
  use ExUnit.Case, async: true

  alias Tacit.JSON

  test "escaped pointer paths merge by key and ignore absent targets" do
    schema = %{
      "type" => "object",
      "additionalProperties" => %{"type" => "array", "items" => %{"type" => "string"}},
      "x-tacit-format" => %{"paths" => %{"/a~1b~0" => "block", "/other" => "inline"}}
    }

    config = %{"paths" => %{"/a~1b~0" => "inline", "/missing" => "block"}}
    data = JSON.decode!(~s({"a/b~":["one","two"],"other":["three","four"]}))

    assert Tacit.encode!(data, schema, schema_format: true, format_config: config) ==
             "a/b~ one two\nother three four\n"
  end

  test "width counts code points and includes the key of a bracketed value" do
    data = JSON.decode!(~s({"漢":["😀","x"]}))

    schema = %{
      "type" => "object",
      "additionalProperties" => %{"type" => "array", "items" => %{"type" => "string"}}
    }

    config = fn width ->
      %{
        "paths" => %{"" => "block"},
        "defaults" => %{"inlineContainers" => "bracketed", "lineWidth" => width}
      }
    end

    assert Tacit.encode!(data, schema, format_config: config.(7)) == "漢 [😀 x]\n"
    assert Tacit.encode!(data, schema, format_config: config.(6)) == "漢\n  😀\n  x\n"
  end

  test "compact packing splits at width and keeps single fields readable" do
    data = JSON.decode!(~s({"a":"x","b":"y","c":"z"}))
    config = %{"profile" => "compact", "defaults" => %{"lineWidth" => 7}}
    text = Tacit.encode!(data, %{"type" => "object"}, format_config: config)

    assert text == "a=x b=y\nc z\n"
    assert Tacit.decode!(text, %{"type" => "object"}) == data
  end
end
