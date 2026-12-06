defmodule Tacit do
  @moduledoc "Native Tacit Draft 0.10 codec. See the Elixir README for the implemented conformance surface."

  alias Tacit.{Formatter, Parser, Schema, Typer, Writer}

  @doc "Decode Tacit text using the supplied schema."
  def decode!(source, schema \\ nil, options \\ []) when is_binary(source) do
    Typer.decode!(Parser.document(source), Schema.root(schema, options))
  end

  @formatter_options ~w(assignment_separator comment_boundaries comments compact
    configured empty_collections format_config inline_map_separator line_width list_width
    nested_brackets packing path positional positional_default positional_separator
    record schema_format schema_keyword_packing source_comments)a

  defp formatter_options?(options),
    # Public tables and inline maps retain their original alignment and record packing.
    do:
      Enum.any?(@formatter_options, &Keyword.has_key?(options, &1)) or
        options[:tables] == true or options[:inline_maps] == true

  @doc "Encode an ordered JSON value using the lossless base layout."
  def encode!(value, schema \\ nil, options \\ []) do
    if formatter_options?(options),
      do: Formatter.encode!(value, schema, options),
      else: Writer.encode!(value, schema, options)
  end

  @doc "Decode and format a Tacit document, retaining its schema header and source comments."
  defdelegate format!(source, schema \\ nil, options \\ []), to: Formatter
end
