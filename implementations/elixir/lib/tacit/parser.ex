defmodule Tacit.Parser do
  @moduledoc false

  alias Tacit.{Chars, Error, JSON, Lexer}
  alias Tacit.Lexer.Line

  @equals_hint "remove the spaces around `=` or use `: `"

  defmodule Document do
    @moduledoc false
    @enforce_keys [:nodes]
    defstruct [:nodes, :control]
  end

  defmodule Node do
    @moduledoc false
    @enforce_keys [:line]
    defstruct [:line, children: []]
  end

  def document(source) do
    control = Lexer.first_control(source)
    %Document{nodes: source |> Lexer.logical_lines() |> structure(), control: control}
  end

  defp structure([]), do: []

  defp structure([line | rest]) do
    if trivia?(line) do
      [%Node{line: line} | structure(rest)]
    else
      {nested, rest} = Enum.split_while(rest, &(&1.indent > line.indent or trivia?(&1)))
      # A separator at the end of one node's span can delimit a grouped
      # record. Keep it as a sibling while preserving physical line order.
      {trailing, nested} = nested |> Enum.reverse() |> Enum.split_while(&trivia?/1)

      [
        %Node{line: line, children: structure(Enum.reverse(nested))}
        | structure(Enum.reverse(trailing, rest))
      ]
    end
  end

  def lines(nodes), do: Enum.flat_map(nodes, fn node -> [node.line | lines(node.children)] end)

  def trivia?(%Node{line: line}), do: trivia?(line)
  def trivia?(%Line{text: ""}), do: true
  def trivia?(%Line{text: "#" <> _}), do: true
  def trivia?(_), do: false

  def marker?(text), do: text == "-" or String.starts_with?(text, "- ")

  def marked_record(%Line{} = line, token, nested) do
    structure([%Line{line | indent: line.indent + 2, text: token} | lines(nested)])
  end

  def records(nodes, indent, bare_keys \\ fn text, line -> [elem(key_line(text, line), 0)] end) do
    Stream.unfold(nodes, &next_record(&1, indent, MapSet.new(), [], bare_keys))
  end

  defp next_record([], _, _, [], _), do: nil
  defp next_record([], _, _, current, _), do: {Enum.reverse(current), []}

  defp next_record([%Node{line: %Line{text: ""}} | tail], indent, keys, current, bare_keys) do
    rest = Enum.drop_while(tail, &trivia?/1)

    if current == [],
      do: next_record(rest, indent, keys, [], bare_keys),
      else: {Enum.reverse(current), rest}
  end

  defp next_record([%Node{line: %Line{text: "#" <> _}} | tail], indent, keys, current, bare_keys),
    do: next_record(tail, indent, keys, current, bare_keys)

  defp next_record(
         [%Node{line: %Line{number: n, text: text} = line} = node | tail] = all,
         indent,
         keys,
         current,
         bare_keys
       ) do
    require_row!(line, indent)

    names =
      case assignments(text) do
        {:ok, pairs} -> Enum.map(pairs, &elem(&1, 0))
        :spaced -> Error.syntax!(n, @equals_hint)
        :no -> bare_keys.(text, n)
      end

    names = MapSet.new(names)

    if MapSet.disjoint?(keys, names) do
      next_record(tail, indent, MapSet.union(keys, names), [node | current], bare_keys)
    else
      {Enum.reverse(current), all}
    end
  end

  def require_row!(%Line{number: line, indent: spaces, text: text} = source, indent) do
    check_tabs!(source)
    if spaces != indent, do: Error.syntax!(line, "unexpected indentation")
    if marker?(text), do: Error.syntax!(line, "mixed marked and unmarked list")
  end

  def check_tabs!(%Line{physical: lines}) when is_list(lines),
    do: Enum.each(lines, &check_tabs!/1)

  def check_tabs!(%Line{text: text, number: number, indent: indent}),
    do: check_tab!(text, number, indent)

  def check_tab!(text, line, indent) do
    case :binary.match(text, "\t") do
      {offset, 1} ->
        column = indent + length(String.codepoints(binary_part(text, 0, offset))) + 1
        Error.syntax!(line, "Tab is not allowed here. Use a space.", column)

      :nomatch ->
        :ok
    end
  end

  def key_line(text, n) do
    case Lexer.quoted_prefix(text) do
      {:ok, key, rest} ->
        case quoted(key) do
          {:ok, name} -> {name, after_key(rest, n)}
          :error -> Error.syntax!(n, "invalid quoted key")
        end

      :error ->
        if String.starts_with?(text, "\""), do: Error.syntax!(n, "invalid quoted key")
        [key | tail] = String.split(text, " ", parts: 2)

        rest =
          case tail do
            [value] -> " " <> value
            [] -> ""
          end

        if String.ends_with?(key, "=") and rest != "", do: Error.syntax!(n, @equals_hint)
        if String.contains?(key, "="), do: Error.syntax!(n, "quote object keys containing =")

        {bare_key(key), after_key(rest, n)}
    end
  end

  def bare_key(key) when byte_size(key) > 1, do: String.replace_suffix(key, ":", "")
  def bare_key(key), do: key

  defp after_key("", _), do: nil
  defp after_key(":", _), do: nil
  defp after_key(": " <> rest, n), do: after_key(" " <> rest, n)

  defp after_key(" " <> _ = text, n) do
    value = String.trim_leading(text, " ")
    if String.starts_with?(value, "="), do: Error.syntax!(n, @equals_hint)
    if value == "", do: nil, else: value
  end

  defp after_key(_, n), do: Error.syntax!(n, "expected space after key")

  def positional_comma_mode?(text), do: Lexer.comma_offsets(text, true) != []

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

          tail = String.trim_leading(tail, " ")

          case quoted(key) do
            {:ok, name} -> assignments(tail, [{name, token} | pairs])
            :bare -> assignments(tail, [{key, token} | pairs])
            :error -> :no
          end
        end

      _ ->
        :no
    end
  end

  def inline_list(text, line, positional? \\ false) do
    offsets = Lexer.comma_offsets(text, positional?)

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
          if token == "" or String.starts_with?(token, [",", "[", "{", "("]) or
               String.ends_with?(token, ",") or Chars.any?(token, &Chars.control?/1),
             do: Error.syntax!(line, "invalid bare inline list item")

          if offsets != [] and
               (String.contains?(token, ["\"", ", "]) or
                  Chars.space_at_edge?(token)),
             do: Error.syntax!(line, "invalid comma-separated list item")
      end
    end)

    tokens
  end

  def positional_tokens(text), do: positional_tokens(text, [])
  defp positional_tokens("", tokens), do: {Enum.reverse(tokens), nil}

  defp positional_tokens(text, tokens) do
    case Lexer.assignment_head(text) do
      {:ok, _, _} ->
        {Enum.reverse(tokens), text}

      _ ->
        length = cell_boundary(text, 1)
        <<token::binary-size(length), rest::binary>> = text
        positional_tokens(String.trim_leading(rest, " "), [token | tokens])
    end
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
  def bracket?(<<"(", _::binary>>), do: true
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
