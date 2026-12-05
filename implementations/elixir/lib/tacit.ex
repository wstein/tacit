defmodule Tacit do
  @moduledoc "Native Tacit Draft 0.10 codec. See the Elixir README for the implemented conformance surface."

  alias Tacit.{Parser, Schema, Typer}

  @doc "Decode Tacit text using the supplied schema."
  def decode!(source, schema \\ nil, options \\ []) when is_binary(source) do
    Typer.decode!(Parser.document(source), Schema.root(schema, options))
  end

  @doc "Encode an ordered JSON value using the lossless base layout."
  defdelegate encode!(value, schema \\ nil, options \\ []), to: Tacit.Writer
end
