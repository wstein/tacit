defmodule Tacit.Object do
  @moduledoc "An ordered JSON object represented by a list of key-value pairs."
  defstruct entries: []
  @type t :: %__MODULE__{entries: [{String.t(), Tacit.value()}]}

  def get(%__MODULE__{entries: entries}, key, default) do
    case List.keyfind(entries, key, 0) do
      {^key, value} -> value
      nil -> default
    end
  end

  def get(map, key, default) when is_map(map), do: Map.get(map, key, default)
  def get(_, _, default), do: default
end

defmodule Tacit.Number do
  @moduledoc "A JSON number retaining its exact source spelling."
  defstruct [:source]
  @type t :: %__MODULE__{source: String.t()}

  @pattern ~r/\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?\z/
  def token?(source), do: Regex.match?(@pattern, source)

  def integral?(%__MODULE__{source: source}) do
    [mantissa | exponent] = String.split(source, ["e", "E"])
    digits = String.replace(mantissa, ["-", "."], "")

    places =
      case String.split(mantissa, ".") do
        [_, fraction] -> byte_size(fraction)
        [_] -> 0
      end

    power =
      case exponent do
        [exponent] -> String.to_integer(exponent)
        [] -> 0
      end

    String.trim(digits, "0") == "" ||
      places - power <= byte_size(digits) - byte_size(String.trim_trailing(digits, "0"))
  end
end

defmodule Tacit.JSON do
  @moduledoc "JSON interop that retains object ordering and number lexemes."
  alias Tacit.{Lexer, Number, Object}

  def decode!(source) do
    callbacks = %{
      object_finish: fn reversed, previous ->
        {%Object{entries: Enum.reverse(reversed)}, previous}
      end,
      integer: fn _ -> :tacit_number end,
      float: fn _ -> :tacit_number end,
      null: nil
    }

    {value, nil, rest} = :json.decode(source, nil, callbacks)
    if not json_whitespace?(rest), do: raise(ArgumentError, "trailing JSON data")

    # OTP can normalize lexemes before calling its number decoders (for
    # example -0 becomes 0). Read numbers from the validated JSON source.
    {value, []} = retain_numbers(value, number_tokens(source, []))
    value
  end

  defp json_whitespace?(<<>>), do: true

  defp json_whitespace?(<<byte, rest::binary>>) when byte in [9, 10, 13, 32],
    do: json_whitespace?(rest)

  defp json_whitespace?(_), do: false

  defp number_tokens(<<34, _::binary>> = source, acc) do
    {:ok, _, rest} = Lexer.quoted_prefix(source)
    number_tokens(rest, acc)
  end

  defp number_tokens(<<byte, _::binary>> = source, acc) when byte == ?- or byte in ?0..?9 do
    {number, rest} = Lexer.split_while(source, &(&1 in ?0..?9 or &1 in ~c(-+.eE)))
    number_tokens(rest, [number | acc])
  end

  defp number_tokens(<<_, rest::binary>>, acc), do: number_tokens(rest, acc)
  defp number_tokens(<<>>, acc), do: Enum.reverse(acc)

  defp retain_numbers(:tacit_number, [source | rest]), do: {%Number{source: source}, rest}

  defp retain_numbers(%Object{entries: entries}, tokens) do
    {entries, rest} =
      Enum.map_reduce(entries, tokens, fn {key, value}, remaining ->
        {value, remaining} = retain_numbers(value, remaining)
        {{key, value}, remaining}
      end)

    {%Object{entries: entries}, rest}
  end

  defp retain_numbers(value, tokens) when is_list(value) do
    Enum.map_reduce(value, tokens, &retain_numbers/2)
  end

  defp retain_numbers(value, tokens), do: {value, tokens}

  def encode!(value), do: IO.iodata_to_binary(json(value))

  defp json(%Object{entries: entries}) do
    [
      "{",
      Enum.intersperse(
        Enum.map(entries, fn {key, value} ->
          [:json.encode_binary(key), ":", json(value)]
        end),
        ","
      ),
      "}"
    ]
  end

  defp json(%Number{source: source}) do
    if Number.token?(source), do: source, else: raise(ArgumentError, "invalid JSON number")
  end

  defp json(list) when is_list(list),
    do: ["[", Enum.intersperse(Enum.map(list, &json/1), ","), "]"]

  defp json(nil), do: "null"
  defp json(value), do: :json.encode(value)
end

defmodule Tacit.Error do
  @moduledoc "A Tacit diagnostic with a data location or a schema pointer."
  defexception [:kind, :line, :column, :detail, :schema_pointer]

  @type t :: %__MODULE__{
          kind: :syntax | :type | :schema,
          line: pos_integer() | nil,
          column: pos_integer() | nil,
          detail: String.t(),
          schema_pointer: String.t() | nil
        }

  @impl true
  def message(%{kind: :schema} = error), do: "schema #{error.schema_pointer}: #{error.detail}"
  def message(error), do: "line #{error.line}: #{error.detail}"

  @doc false
  @spec schema!(String.t(), String.t()) :: no_return()
  def schema!(pointer, detail),
    do: raise(__MODULE__, kind: :schema, schema_pointer: pointer, detail: detail)

  @doc false
  @spec syntax!(pos_integer(), String.t()) :: no_return()
  @spec syntax!(pos_integer(), String.t(), pos_integer() | nil) :: no_return()
  def syntax!(line, detail, column \\ nil),
    do: raise(__MODULE__, kind: :syntax, line: line, column: column, detail: detail)

  @doc false
  @spec type!(pos_integer(), String.t()) :: no_return()
  def type!(line, detail), do: raise(__MODULE__, kind: :type, line: line, detail: detail)
end
