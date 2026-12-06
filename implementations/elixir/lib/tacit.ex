defmodule Tacit do
  @moduledoc "Native Tacit Draft 0.10 codec. See the Elixir README for the implemented conformance surface."

  alias Tacit.{FormatComments, JSON, Lexer, Parser, Schema, Typer}

  @doc "Decode Tacit text using the supplied schema."
  def decode!(source, schema \\ nil, options \\ []) when is_binary(source) do
    Typer.decode!(Parser.document(source), Schema.root(schema, options))
  end

  @doc "Encode an ordered JSON value using the lossless base layout."
  defdelegate encode!(value, schema \\ nil, options \\ []), to: Tacit.Writer

  @doc "Decode and format a Tacit document, retaining its schema header and source comments."
  def format!(source, schema \\ nil, options \\ []) when is_binary(source) do
    effective = Schema.root(schema, options)
    {value, layout} = FormatComments.decode!(source, effective)

    options =
      if Schema.header_is_data?(effective),
        do: options,
        else: Keyword.put_new_lazy(options, :schema_ref, fn -> schema_reference(source) end)

    case layout.comments do
      [] ->
        encode!(value, schema, options)

      _ ->
        options =
          options
          |> Keyword.put(:source_comments, true)
          |> Keyword.put(:comment_boundaries, FormatComments.boundaries(layout))

        output = encode!(value, schema, options)
        FormatComments.restore(output, value, layout, effective) || source
    end
  end

  defp schema_reference(source) do
    case Enum.drop_while(Lexer.lines(source), &Parser.trivia?/1) do
      [%Lexer.Line{indent: 0, text: text} | _] ->
        if Lexer.header?(text) do
          [_, token] = String.split(text, " ", parts: 2)
          token = String.trim_leading(token, " ")
          if String.starts_with?(token, "\""), do: JSON.decode!(token), else: token
        end

      _ ->
        nil
    end
  end
end
