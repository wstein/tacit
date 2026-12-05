defmodule Tacit.Parser do
  @moduledoc false

  alias Tacit.{Chars, Error, JSON, Lexer}

  @equals_hint "remove the spaces around `=` or use `: `"

  defmodule Document do
    @moduledoc false
    @enforce_keys [:lines]
    defstruct [:lines]
  end

  # Physical line nodes remain uninterpreted until the effective schema
  # selects an object, list, table, or text block.
  def document(source), do: %Document{lines: Lexer.lines(source)}

  def trivia?({_, _, ""}), do: true
  def trivia?({_, _, "#" <> _}), do: true
  def trivia?(_), do: false

  def marker?(text), do: text == "-" or String.starts_with?(text, "- ")

  def children(rows, indent) do
    Enum.split_while(rows, fn {_, spaces, _} = row -> spaces > indent or trivia?(row) end)
  end

  def key_line(text, n) do
    case Lexer.quoted_prefix(text) do
      {:ok, key, rest} ->
        {JSON.decode!(key), after_key(rest, n)}

      _ ->
        [key | tail] = String.split(text, " ", parts: 2)

        rest =
          case tail do
            [value] -> " " <> value
            [] -> ""
          end

        if String.ends_with?(key, "=") and rest != "", do: Error.syntax!(n, @equals_hint)
        if String.contains?(key, "="), do: Error.syntax!(n, "quote object keys containing =")

        {if(byte_size(key) > 1, do: String.replace_suffix(key, ":", ""), else: key),
         after_key(rest, n)}
    end
  end

  defp after_key("", _), do: nil
  defp after_key(":", _), do: nil
  defp after_key(": " <> rest, n), do: after_key(" " <> rest, n)

  defp after_key(" " <> _ = text, n) do
    value = String.trim_leading(text, " ")
    if String.starts_with?(value, "="), do: Error.syntax!(n, @equals_hint)
    if value == "", do: nil, else: value
  end

  defp after_key(_, n), do: Error.syntax!(n, "expected space after key")

  def comma_mode?(text), do: comma_offsets(text) != []

  defp comma_offsets(text), do: Lexer.comma_offsets(text)

  @doc false
  def packed_assignment?(text), do: match?({:ok, [_, _ | _]}, assignments(text))

  def assignments(text), do: assignments(text, [])
  defp assignments("", []), do: :no
  defp assignments("", pairs), do: {:ok, Enum.reverse(pairs)}

  defp assignments(text, pairs) do
    case Lexer.assignment_head(text) do
      :spaced ->
        :spaced

      {:ok, key, rest} ->
        boundary = cell_boundary(rest, 1)

        if boundary == 0 do
          :no
        else
          <<token::binary-size(boundary), tail::binary>> = rest

          key =
            case quoted(key) do
              {:ok, name} -> name
              _ -> key
            end

          assignments(String.trim_leading(tail, " "), [{key, token} | pairs])
        end

      _ ->
        :no
    end
  end

  def inline_list(text, line) do
    offsets = comma_offsets(text)

    tokens =
      case offsets do
        [] ->
          cells(text, 1)

        offsets ->
          {items, start} =
            Enum.map_reduce(offsets, 0, fn offset, start ->
              {binary_part(text, start, offset - start), offset + 2}
            end)

          items ++ [binary_part(text, start, byte_size(text) - start)]
      end

    Enum.each(tokens, fn token ->
      case quoted(token) do
        {:ok, _} ->
          :ok

        :error ->
          Error.syntax!(line, "invalid quoted list item")

        :bare ->
          if token == "" or String.starts_with?(token, [",", "[", "{"]) or
               String.ends_with?(token, ",") or Chars.any?(token, &Chars.control?/1),
             do: Error.syntax!(line, "invalid bare inline list item")

          if offsets != [] and
               (String.contains?(token, "\"") or
                  Chars.space_at_edge?(token)),
             do: Error.syntax!(line, "invalid comma-separated list item")
      end
    end)

    tokens
  end

  def cells("", _), do: []

  def cells(text, width) do
    length = cell_boundary(text, width)
    <<token::binary-size(length), rest::binary>> = text
    [token | cells(String.trim_leading(rest, " "), width)]
  end

  defp cell_boundary(text, width) do
    quoted_end =
      case Lexer.quoted_prefix(text) do
        {:ok, quoted, _} -> byte_size(quoted)
        :error -> nil
      end

    boundary = quoted_end || Lexer.bracket_boundary(text)

    if boundary &&
         (boundary == byte_size(text) or
            String.starts_with?(
              binary_part(text, boundary, byte_size(text) - boundary),
              String.duplicate(" ", width)
            )) do
      boundary
    else
      minimum = String.duplicate(" ", width)

      case :binary.match(text, minimum) do
        {index, _} -> index
        :nomatch -> byte_size(text)
      end
    end
  end

  def bracket?(<<"[", _::binary>>), do: true
  def bracket?(<<"{", _::binary>>), do: true
  def bracket?(_), do: false

  def quoted(<<"\"", _::binary>> = text) do
    try do
      case JSON.decode!(text) do
        value when is_binary(value) -> {:ok, value}
        _ -> :error
      end
    rescue
      [ArgumentError, ErlangError] -> :error
    end
  end

  def quoted(_), do: :bare
end
