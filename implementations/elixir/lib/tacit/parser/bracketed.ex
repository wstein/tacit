defmodule Tacit.Parser.Bracketed do
  @moduledoc false
  alias Tacit.{Chars, Error, Lexer, Parser}

  @equals_hint "remove the spaces around `=` or use `: `"
  @list_colon ~s(use `{a: 1}` for a map or quote `"a: 1"`)
  @map_colon "use `{a: 1}` or `(a=1)`"
  @argument_colon "use `key=value` for named arguments"
  @map_value "expected a value after the map key"
  @map_spaces "quote values containing spaces or use comma-space between map entries"
  @map_colon_value "quote values containing colon-space or use comma-space between map entries"
  @comma_space "use `, ` between entries."
  @punctuation %{"," => :comma, ":" => :colon, "=" => :equals}

  defdelegate boundary(source), to: Lexer, as: :bracket_boundary

  def parse!(<<open, rest::binary>>, line, column \\ nil) when open in [?[, ?{, ?(] do
    {tree, remainder, next_column} =
      container(rest, kind(<<open>>), line, advance(column, "["))

    if remainder != "", do: invalid(line, "unexpected text after closing bracket", next_column)
    tree
  end

  defp container(source, kind, line, column) do
    close = %{list: "]", map: "}", arguments: ")"}[kind]
    {reversed, remaining, next_column} = parts(source, close, line, column, [])
    tokens = Enum.reverse(reversed)

    comma =
      Enum.any?(Enum.chunk_every(tokens, 2, 1, :discard), fn [a, b] ->
        a == :comma and space?(b)
      end)

    {entries(tokens, kind, comma, line, [], nil), remaining, next_column}
  end

  defp kind("["), do: :list
  defp kind("{"), do: :map
  defp kind("("), do: :arguments

  defp parts(source, close, line, column, acc) do
    case Lexer.bracket_token(source, line, column) do
      {:ok, token, rest} ->
        next_column = advance(token.column, token.text)

        case token.text do
          ^close ->
            {acc, rest, next_column}

          closing when closing in ["]", "}", ")"] ->
            invalid(token.line, "unexpected closing bracket", token.column)

          opening when opening in ["[", "{", "("] ->
            {value, tail, after_child} = container(rest, kind(opening), line, next_column)
            raw = opening <> binary_part(rest, 0, byte_size(rest) - byte_size(tail))
            parts(tail, close, line, after_child, [{:nested, value, raw} | acc])

          text ->
            value = if token.type == :punctuation, do: Map.fetch!(@punctuation, text), else: text
            parts(rest, close, line, next_column, [value | acc])
        end

      :error ->
        invalid(line, invalid_token_hint(source), column)
    end
  end

  defp invalid_token_hint(<<point::utf8, _::binary>>) when point > 127 do
    if Chars.space?(point),
      do: "quote words containing Unicode whitespace",
      else: "invalid or incomplete token"
  end

  defp invalid_token_hint(_), do: "invalid or incomplete token"

  defp advance(nil, _), do: nil
  defp advance(column, text), do: column + length(String.codepoints(text))

  defp pair_hint(key, tokens, comma, map?) do
    {padding, rest} =
      case tokens do
        [head | tail] -> if space?(head), do: {head, tail}, else: {"", tokens}
        [] -> {"", []}
      end

    first = String.trim_leading(padding, " ")

    parts =
      Enum.take_while(rest, fn token -> if comma, do: token != :comma, else: not space?(token) end)

    raw =
      first <>
        Enum.map_join(parts, fn
          {:nested, _, text} -> text
          :colon -> ":"
          :equals -> "="
          :comma -> ","
          text -> text
        end)

    value =
      if raw == "" or String.contains?(raw, "\n") or length(String.codepoints(raw)) > 20,
        do: "…",
        else: raw

    if map?, do: "use `{#{key}: #{value}}` or `(#{key}=#{value})`", else: "use `#{key}=#{value}`"
  end

  defp entries(tokens, kind, comma, line, acc, mode) do
    case skip(tokens) do
      [] ->
        {kind, Enum.reverse(acc)}

      [:comma | _] ->
        invalid(line, "expected an entry before the comma")

      tokens ->
        {value, rest, mode} =
          case kind do
            :list ->
              {value, rest} = entry(tokens, kind, comma, line)
              if match?([:colon | _], rest), do: invalid(line, @list_colon)
              {value, rest, nil}

            :map ->
              member(tokens, comma, line, acc)

            :arguments ->
              argument(tokens, comma, line, mode)
          end

        case skip(rest) do
          [] ->
            {kind, Enum.reverse([value | acc])}

          [:comma] ->
            invalid(line, "remove the trailing comma or add an entry after it")

          [:comma | tail] when comma ->
            case skip(tail) do
              [] -> invalid(line, "remove the trailing comma or add an entry after it")
              next when next != tail -> entries(next, kind, comma, line, [value | acc], mode)
              _ -> invalid(line, @comma_space)
            end

          next when not comma and next != rest ->
            entries(next, kind, comma, line, [value | acc], mode)

          [punctuation | _] when kind == :map and punctuation in [:colon, :equals] ->
            if not comma and missing_comma?(value), do: invalid(line, @comma_space)
            invalid(line, @map_colon_value)

          _ ->
            invalid(line, "expected a separator between entries")
        end
    end
  end

  defp missing_comma?({_key, {:scalar, token}}) do
    not String.starts_with?(token, "\"") and String.contains?(token, ",")
  end

  defp missing_comma?(_), do: false

  defp member([separator | _], _, line, _) when separator in [:colon, :equals],
    do: invalid(line, "expected a map key before the separator")

  defp member([token | rest], comma, line, acc) when is_binary(token) do
    key = key(token, line)
    if List.keymember?(acc, key, 0), do: invalid(line, "duplicate map key")

    case skip(rest) do
      [:colon | tail] ->
        values = skip(tail)
        if values == [] or match?([:comma | _], values), do: invalid(line, @map_value)
        if values == tail, do: invalid(line, pair_hint(token, tail, comma, true))
        {value, remaining} = entry(values, :map, comma, line)
        {{key, value}, remaining, nil}

      [:equals | tail] ->
        invalid(line, pair_hint(token, tail, comma, true))

      [":" | _] ->
        invalid(line, @map_colon)

      _ ->
        invalid(line, if(acc == [], do: @map_colon, else: @map_spaces))
    end
  end

  defp member(_, _, line, _), do: invalid(line, "expected a map key")

  defp argument([token | rest] = tokens, comma, line, named) do
    case skip(rest) do
      [:equals | _] when token == :equals ->
        invalid(line, "expected an argument key before the separator")

      [:equals | values] when is_binary(token) ->
        if rest != skip(rest) or values != skip(values), do: invalid(line, @equals_hint)
        {value, remaining} = entry(values, :arguments, comma, line)
        {{key(token, line), value}, remaining, true}

      [:colon | tail] when is_binary(token) ->
        invalid(line, pair_hint(token, tail, comma, false))

      _ ->
        if named, do: invalid(line, "positional argument after a named argument")
        {value, remaining} = entry(tokens, :arguments, comma, line)
        {{nil, value}, remaining, nil}
    end
  end

  defp key(token, line) do
    case Parser.quoted(token) do
      {:ok, name} -> name
      :bare -> token
      :error -> invalid(line, "invalid quoted key")
    end
  end

  defp entry([{:nested, value, _raw} | rest], _, _, _), do: {value, rest}

  defp entry([:colon | _], kind, _, line),
    do: invalid(line, if(kind == :list, do: @list_colon, else: @map_value))

  defp entry([token | rest], kind, comma, line) when is_binary(token) do
    if comma and not String.starts_with?(token, "\"") do
      {tail, remaining} = Enum.split_while(rest, &(&1 != :comma))

      cond do
        :colon in tail and kind == :list ->
          invalid(line, @list_colon)

        :colon in tail and kind == :arguments ->
          invalid(line, @argument_colon)

        :colon in tail and missing_comma?({nil, {:scalar, token}}) ->
          invalid(line, @comma_space)

        :colon in tail ->
          invalid(line, @map_colon_value)

        Enum.any?(tail, &(not is_binary(&1) or String.starts_with?(&1, "\""))) ->
          invalid(line, "expected a separator between entries")

        true ->
          {{:scalar,
            [token | tail]
            |> Enum.join()
            |> String.replace("\n", " ")
            |> String.trim_trailing(" ")}, remaining}
      end
    else
      {{:scalar, token}, rest}
    end
  end

  defp entry(_, _, _, line), do: invalid(line, "expected an entry")

  defp space?(value), do: is_binary(value) and String.starts_with?(value, [" ", "\n"])
  defp skip([head | rest] = tokens), do: if(space?(head), do: rest, else: tokens)
  defp skip([]), do: []

  @spec invalid(pos_integer(), String.t()) :: no_return()
  @spec invalid(pos_integer(), String.t(), pos_integer() | nil) :: no_return()
  defp invalid(line, detail, column \\ nil),
    do: Error.syntax!(line, "invalid bracketed Tacit: " <> detail, column)
end
