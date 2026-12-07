defmodule Tacit.Lexer do
  @moduledoc false
  alias Tacit.Chars
  import Tacit.GeneratedSyntax, only: [bracket_delimiter: 1, conditional_separator: 1]

  defmodule Line do
    @moduledoc false
    @enforce_keys [:number, :indent, :text]
    defstruct [:number, :indent, :text, :inline_comment, :literal_text, :physical]
  end

  def lines(source), do: source |> String.split("\n") |> Enum.with_index(1) |> Enum.map(&line/1)

  def first_control(source) do
    {_, found} =
      source
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.reduce_while({1, nil}, fn {raw, number}, {remaining, nil} ->
        next = remaining + byte_size(raw) + 1

        line =
          if next <= byte_size(source) + 1 and String.ends_with?(raw, "\r"),
            do: binary_part(raw, 0, byte_size(raw) - 1),
            else: raw

        case first_line_control(line, number, false) do
          nil -> {:cont, {next, nil}}
          error -> {:halt, {next, error}}
        end
      end)

    found
  end

  def first_line_control(line, number, text_block) do
    line
    |> String.to_charlist()
    |> Enum.with_index(1)
    |> Enum.find_value(fn {point, column} ->
      if point != 9 and Chars.control?(point) do
        stripped = String.trim_leading(line, " ")
        offset = inline_comment_offset(stripped)

        comment =
          String.starts_with?(stripped, "#") or
            (offset != nil and
               column >
                 length(
                   String.codepoints(
                     binary_part(line, 0, byte_size(line) - byte_size(stripped) + offset)
                   )
                 ))

        hex = point |> Integer.to_string(16) |> String.pad_leading(4, "0")

        hint =
          if text_block or comment,
            do: "",
            else: ~s(; use an escape such as "\\u#{hex}" in a quoted string)

        %Tacit.Error{
          kind: :syntax,
          line: number,
          column: column,
          detail: "control character U+#{hex} is not allowed" <> hint
        }
      end
    end)
  end

  @closers %{"[" => "]", "{" => "}", "(" => ")"}
  @container_tokens ~r/(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|[\[\]{}()]/

  def logical_lines(source), do: source |> lines() |> logical()

  defp logical([]), do: []

  defp logical([head | tail]) do
    case balance(head.text, head.indent, []) do
      {:ok, [_ | _] = stack} ->
        case continuation(tail, stack, [head], [head.text]) do
          {:ok, rest, physical, text} ->
            [%{head | text: text, physical: physical} | logical(rest)]

          :incomplete ->
            [head | logical(tail)]
        end

      _ ->
        [head | logical(tail)]
    end
  end

  defp continuation([], _, _, _), do: :incomplete

  defp continuation([line | rest], [{opening, close} | _] = stack, physical, chunks) do
    if line.text == "" or String.starts_with?(line.text, "#") do
      continuation(rest, stack, [line | physical], chunks)
    else
      depth = line.indent + byte_size(line.text) - byte_size(String.trim_leading(line.text, "\t"))
      text = String.trim_leading(line.text, "\t")
      minimum = opening + if(String.starts_with?(text, close), do: 0, else: 1)

      cond do
        depth < minimum ->
          :incomplete

        match?([_], stack) and match?([_], chunks) and depth == opening and
          String.starts_with?(text, close <> " ") and not String.contains?(text, "=") ->
          :incomplete

        true ->
          case balance(line.text, depth, stack) do
            {:ok, []} ->
              # Keep logical line breaks until the typer selects container syntax.
              {:ok, rest, Enum.reverse([line | physical]),
               Enum.reverse([text | chunks]) |> Enum.join("\n")}

            {:ok, stack} ->
              continuation(rest, stack, [line | physical], [text | chunks])

            :incomplete ->
              :incomplete
          end
      end
    end
  end

  defp balance("#" <> _, _, stack), do: {:ok, stack}

  defp balance(text, indent, stack) do
    Enum.reduce_while(Regex.scan(@container_tokens, text, return: :index), {:ok, stack}, fn
      [{offset, size}], {:ok, stack} ->
        token = binary_part(text, offset, size)

        cond do
          String.starts_with?(token, "\"") ->
            if stack != [] and (size == 1 or not String.ends_with?(token, "\"")),
              do: {:halt, :incomplete},
              else: {:cont, {:ok, stack}}

          Map.has_key?(@closers, token) ->
            if stack != [] or offset == 0 or :binary.at(text, offset - 1) in [32, ?=],
              do: {:cont, {:ok, [{indent, Map.fetch!(@closers, token)} | stack]}},
              else: {:cont, {:ok, stack}}

          stack == [] ->
            {:cont, {:ok, stack}}

          true ->
            case stack do
              [{_, ^token} | rest] -> {:cont, {:ok, rest}}
              _ -> {:halt, :incomplete}
            end
        end
    end)
  end

  defp line({raw, number}) do
    stripped = trim_line(raw)
    text = String.trim_leading(stripped, " ")
    indent = byte_size(stripped) - byte_size(text)

    case raw |> String.trim_leading(" ") |> inline_comment_offset() do
      nil ->
        %Line{number: number, indent: indent, text: text}

      offset ->
        %Line{
          number: number,
          indent: indent,
          text: text |> binary_part(0, offset) |> trim_line(),
          inline_comment: binary_part(text, offset, byte_size(text) - offset),
          literal_text: text
        }
    end
  end

  defp inline_comment_offset("#" <> _), do: nil

  defp inline_comment_offset(text) do
    tokens = ~r/(?<![^ =\[{(])"(?:[^"\\\r\n]|\\.)*(?:"|$)|(?<= )#(?= )/

    Enum.find_value(Regex.scan(tokens, text, return: :index), fn [{offset, length}] ->
      if length == 1 and :binary.at(text, offset) == ?#, do: offset
    end)
  end

  defp trim_line(""), do: ""

  defp trim_line(raw) do
    if :binary.last(raw) in [32, 13],
      do: trim_line(binary_part(raw, 0, byte_size(raw) - 1)),
      else: raw
  end

  def header?(text), do: String.starts_with?(text, ["$schema ", "$schema: "])

  def quoted_prefix(<<34, rest::binary>> = source) do
    case quoted_end(rest, 1) do
      nil ->
        :error

      length ->
        <<quoted::binary-size(length), tail::binary>> = source
        {:ok, quoted, tail}
    end
  end

  def quoted_prefix(_), do: :error

  defp quoted_end(<<34, _::binary>>, offset), do: offset + 1

  defp quoted_end(<<92, point::utf8, rest::binary>>, offset) when point != 10,
    do: quoted_end(rest, offset + 1 + byte_size(<<point::utf8>>))

  defp quoted_end(<<point::utf8, rest::binary>>, offset) when point >= 32 and point != 92,
    do: quoted_end(rest, offset + byte_size(<<point::utf8>>))

  defp quoted_end(_, _), do: nil

  def assignment_head(text) do
    {key, tail} = assignment_key(text)
    equal = String.trim_leading(tail, " ")

    with true <- key != "",
         <<"=", value::binary>> <- equal do
      if equal == tail and not String.starts_with?(value, " "),
        do: {:ok, key, value},
        else: :spaced
    else
      _ -> :no
    end
  end

  defp assignment_key(<<34, _::binary>> = text) do
    case quoted_prefix(text) do
      {:ok, key, tail} -> {key, tail}
      :error -> {"", text}
    end
  end

  defp assignment_key(<<opening, _::binary>> = text) when opening in [?[, ?{, ?(],
    do: {"", text}

  defp assignment_key(text) do
    {key, tail} = split_while(text, &(&1 != ?= and not Chars.space_or_bom?(&1)))

    if key == "-" or String.starts_with?(key, "#") or
         (key != ":" and String.ends_with?(key, ":")) or Chars.any?(key, &Chars.control?/1),
       do: {"", text},
       else: {key, tail}
  end

  def assignment_offset(text), do: assignment_offset(text, 0)

  defp assignment_offset(text, offset) do
    {key, tail} = assignment_key(text)

    if key != "" and String.starts_with?(tail, "=") do
      offset
    else
      case :binary.match(text, " ") do
        {index, 1} ->
          next = index + 1
          assignment_offset(binary_part(text, next, byte_size(text) - next), offset + next)

        :nomatch ->
          nil
      end
    end
  end

  def comma_offsets(text, positional? \\ false),
    do: comma_offsets(text, 0, true, positional?, [])

  defp comma_offsets("", _, _, _, acc), do: Enum.reverse(acc)

  defp comma_offsets(<<34, rest::binary>> = text, offset, true, positional?, acc) do
    case quoted_prefix(text) do
      {:ok, token, tail} ->
        comma_offsets(tail, offset + byte_size(token), false, positional?, acc)

      :error ->
        comma_offsets(rest, offset + 1, false, positional?, acc)
    end
  end

  defp comma_offsets(<<opener, rest::binary>> = text, offset, true, true, acc)
       when opener in [?[, ?{, ?(] do
    case bracket_boundary(text) do
      nil ->
        comma_offsets(rest, offset + 1, false, true, acc)

      length ->
        <<_::binary-size(length), tail::binary>> = text
        comma_offsets(tail, offset + length, false, true, acc)
    end
  end

  defp comma_offsets(<<",", " ", rest::binary>>, offset, _, positional?, acc),
    do: comma_offsets(rest, offset + 2, true, positional?, [offset | acc])

  defp comma_offsets(<<byte, rest::binary>>, offset, _, positional?, acc),
    do: comma_offsets(rest, offset + 1, byte in [32, ?=], positional?, acc)

  def table_header?(text) do
    {key, tail} = split_while(text, &(&1 not in [34, ?=] and not Chars.space_or_bom?(&1)))

    case tail do
      <<"  ", more::binary>> ->
        case String.trim_leading(more, " ") do
          <<point::utf8, _::binary>> -> key != "" and not Chars.space_or_bom?(point)
          _ -> false
        end

      _ ->
        false
    end
  end

  def split_while(source, predicate) do
    length = prefix_size(source, predicate, 0)
    <<prefix::binary-size(length), rest::binary>> = source
    {prefix, rest}
  end

  defp prefix_size(<<point::utf8, rest::binary>>, predicate, offset) do
    if predicate.(point),
      do: prefix_size(rest, predicate, offset + byte_size(<<point::utf8>>)),
      else: offset
  end

  defp prefix_size(_, _, offset), do: offset

  defmodule Token do
    @moduledoc false
    @enforce_keys [:type, :text, :line, :column]
    defstruct [:type, :text, :line, :column]
  end

  def bracket_token(source, line, column) do
    case bracket_prefix(source) do
      {:ok, type, text, rest} ->
        {:ok, %Token{type: type, text: text, line: line, column: column}, rest}

      :error ->
        :error
    end
  end

  defp bracket_prefix(<<34, _::binary>> = source) do
    case quoted_prefix(source) do
      {:ok, token, rest} ->
        if String.contains?(token, <<127>>), do: :error, else: {:ok, :quoted, token, rest}

      :error ->
        :error
    end
  end

  defp bracket_prefix(<<point, _::binary>> = source) when point in [32, 10] do
    {token, rest} = split_while(source, &(&1 in [32, 10]))
    {:ok, :space, token, rest}
  end

  defp bracket_prefix(<<point, rest::binary>>) when bracket_delimiter(point),
    do: {:ok, :punctuation, <<point>>, rest}

  defp bracket_prefix(<<point, rest::binary>>)
       when conditional_separator(point) and
              (rest == "" or binary_part(rest, 0, 1) in [" ", "\n", "]", "}", ")"]),
       do: {:ok, :punctuation, <<point>>, rest}

  defp bracket_prefix(source), do: bracket_word(source, source, 0)

  defp bracket_word(<<point::utf8, rest::binary>>, source, length) do
    cond do
      conditional_separator(point) and punctuation_boundary?(rest) ->
        finish_word(source, length)

      point == 34 or bracket_delimiter(point) or Chars.control?(point) or Chars.space?(point) ->
        finish_word(source, length)

      true ->
        bracket_word(rest, source, length + byte_size(<<point::utf8>>))
    end
  end

  defp bracket_word(_, source, length), do: finish_word(source, length)

  defp punctuation_boundary?(rest),
    do: rest == "" or String.starts_with?(rest, [" ", "\n", "]", "}", ")"])

  defp finish_word(_, 0), do: :error

  defp finish_word(source, length) do
    <<token::binary-size(length), rest::binary>> = source
    {:ok, :bare, token, rest}
  end

  def bracket_boundary(<<open, rest::binary>>) when open in [?[, ?{, ?(],
    do: bracket_boundary(rest, [closing(open)], 1)

  def bracket_boundary(_), do: nil

  defp bracket_boundary(<<34, _::binary>> = source, stack, offset) do
    case quoted_prefix(source) do
      {:ok, quoted, rest} -> bracket_boundary(rest, stack, offset + byte_size(quoted))
      :error -> nil
    end
  end

  defp bracket_boundary(<<open, rest::binary>>, stack, offset) when open in [?[, ?{, ?(],
    do: bracket_boundary(rest, [closing(open) | stack], offset + 1)

  defp bracket_boundary(<<close, _::binary>>, [close], offset), do: offset + 1

  defp bracket_boundary(<<close, rest::binary>>, [close | stack], offset),
    do: bracket_boundary(rest, stack, offset + 1)

  defp bracket_boundary(<<point, _::binary>>, _, _) when point in [?], ?}, ?), 13], do: nil

  defp bracket_boundary(<<_, rest::binary>>, stack, offset),
    do: bracket_boundary(rest, stack, offset + 1)

  defp bracket_boundary(<<>>, _, _), do: nil

  defp closing(?[), do: ?]
  defp closing(?{), do: ?}
  defp closing(?(), do: ?)
end
