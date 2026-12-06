defmodule Tacit.FormatCommentsTest do
  use ExUnit.Case, async: true

  alias Tacit.{JSON, Object}

  test "formats the shared comment fixture without moving literal text" do
    fixture =
      Path.expand("../../fixtures/format-comments.json", __DIR__)
      |> File.read!()
      |> JSON.decode!()

    schema =
      JSON.decode!(~s({"type":"object","properties":{
        "name":{"type":"string"},
        "address":{"type":"object","properties":{"city":{"type":"string"}}},
        "tags":{"type":"array","items":{"type":"string"}},
        "bio":{"type":"string"}
      }}))

    for {input_key, text_key} <- [
          {"input", "text"},
          {"multilineInput", "multilineText"},
          {"scalarRowsInput", "scalarRowsText"}
        ] do
      input = Object.get(fixture, input_key, nil)
      expected = Object.get(fixture, text_key, nil)
      assert Tacit.format!(input, schema) == expected
      assert Tacit.format!(expected, schema) == expected
    end
  end

  test "keeps comments at compact member boundaries and after the last value" do
    input = "# start\na: x\n# before b\nb: y\nc: z\n# end\n"
    schema = %{"type" => "object"}
    expected = "# start\na x\n# before b\nb y\nc z\n# end\n"
    assert Tacit.format!(input, schema, compact: true) == expected
    assert Tacit.format!(expected, schema, compact: true) == expected
  end

  test "keeps comments with table records after alignment" do
    schema = JSON.decode!(~s({"type":"array","items":{"type":"object","properties":{
      "n":{"type":"string"},"score":{"type":"integer"}
    }}}))
    input = "# heading\nn  score\n東京  1\n# next row\nx  2\n# end\n"
    expected = "# heading\nn     score\n東京  1\n# next row\nx     2\n# end\n"

    assert Tacit.format!(input, schema, tables: true) == expected
    assert Tacit.format!(expected, schema, tables: true) == expected
  end

  test "does not duplicate generated annotations and keeps handwritten comments" do
    schema = %{
      "type" => "object",
      "title" => "Example",
      "properties" => %{"a" => %{"type" => "string", "title" => "First field"}}
    }

    for text <- [
          "# Example\n# First field\n# handwritten\na x\n",
          "# handwritten\n# Example\n# First field\na x\n"
        ] do
      assert Tacit.format!(text, schema, comments: true) == text
    end
  end

  test "unsafe reattachment is rejected when it would change a value" do
    schema = Tacit.Schema.root(%{"type" => "string"})
    {value, layout} = Tacit.FormatComments.decode!("# start\nAda\n", schema)

    assert Tacit.FormatComments.restore("Mallory\n", value, layout, schema) == nil
  end

  test "a comment on a positional field keeps its named line" do
    schema =
      JSON.decode!(~s({"type":"object","properties":{"address":{"type":"object",
        "x-tacit-positional":["zip","city"],
        "properties":{"zip":{"type":"string"},"city":{"type":"string"}}
      }}}))

    input = "address\n    zip: 10115\n    # where they live\n    city: Berlin\n"
    expected = "address\n  zip 10115\n  # where they live\n  city Berlin\n"
    assert Tacit.format!(input, schema, positional: true) == expected
  end
end
