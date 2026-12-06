defmodule Tacit do
  @moduledoc "Native Tacit Draft 0.10 codec. See the Elixir README for the implemented conformance surface."

  alias Tacit.{Formatter, Parser, Schema, Typer, Writer}

  @type value ::
          nil
          | boolean()
          | String.t()
          | integer()
          | float()
          | Tacit.Number.t()
          | Tacit.Object.t()
          | [value()]
  @type schema :: nil | boolean() | Tacit.Object.t() | %{optional(String.t()) => term()}

  @doc "Decode Tacit text using the supplied schema."
  @spec decode!(String.t(), schema(), keyword()) :: value()
  def decode!(source, schema \\ nil, options \\ []) when is_binary(source) do
    Typer.decode!(Parser.document(source), Schema.root(schema, options))
  end

  @formatter_options ~w(assignment_separator comment_boundaries comments compact
    configured empty_collections format_config inline_map_separator line_width list_width
    nested_brackets packing path positional positional_default positional_separator
    record schema_format schema_keyword_packing source_comments)a

  defp formatter_options?(options),
    # Keep the public encoder's table alignment, inline-map packing, and bracket width limit.
    do:
      Enum.any?(@formatter_options, &Keyword.has_key?(options, &1)) or
        options[:tables] == true or options[:inline_maps] == true or
        options[:flat_brackets] == true

  @doc "Encode an ordered JSON value using the lossless base layout."
  @spec encode!(value(), schema(), keyword()) :: String.t()
  def encode!(value, schema \\ nil, options \\ []) do
    if formatter_options?(options),
      do: Formatter.encode!(value, schema, options),
      else: Writer.encode!(value, schema, options)
  end

  @doc "Decode and format a Tacit document, retaining its schema header and source comments."
  @spec format!(String.t(), schema(), keyword()) :: String.t()
  defdelegate format!(source, schema \\ nil, options \\ []), to: Formatter
  @doc "Decode Tacit text and return its value or a diagnostic."
  @spec decode(String.t(), schema(), keyword()) :: {:ok, value()} | {:error, Tacit.Error.t()}
  def decode(source, schema \\ nil, options \\ []),
    do: result(fn -> decode!(source, schema, options) end)

  @doc "Encode a JSON value and return its document or a diagnostic."
  @spec encode(value(), schema(), keyword()) :: {:ok, String.t()} | {:error, Tacit.Error.t()}
  def encode(value, schema \\ nil, options \\ []),
    do: result(fn -> encode!(value, schema, options) end)

  @doc "Format Tacit text and return its document or a diagnostic."
  @spec format(String.t(), schema(), keyword()) :: {:ok, String.t()} | {:error, Tacit.Error.t()}
  def format(source, schema \\ nil, options \\ []),
    do: result(fn -> format!(source, schema, options) end)

  defp result(operation) do
    {:ok, operation.()}
  rescue
    error in Tacit.Error -> {:error, error}
  end
end
