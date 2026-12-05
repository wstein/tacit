defmodule Tacit.Bracketed do
  @moduledoc false
  alias Tacit.{Error, JSON}

  # Whitespace and punctuation become tokens only at their own bracket level.
  @token ~r/\A(?: +|"(?:[^"\\\x00-\x1f]|\\.)*"|[\[\]{}=]|[,:](?= |[\]}]|\z)|(?:[^\s"\[\]{}=,:\x00-\x1f\x7f]|[,:](?! |[\]}]|\z))+)/u
  @equals_hint "remove the spaces around `=` or use `: `"
  @list_colon ~s(use `{a: 1}` for a map or quote `"a: 1"`)
  @map_colon "use `a: 1` or `a=1`"
  @map_value "expected a value after the map key"
  @map_spaces "quote values containing spaces or use comma-space between map entries"
  @map_colon_value "quote values containing colon-space or use comma-space between map entries"
  @comma_space "use `, ` between entries."

  def boundary(<<open, _::binary>> = source) when open in [?[, ?{] do
    tokens = Regex.scan(~r/"(?:[^"\\\x00-\x1f]|\\.)*"|["[\]{}\r\n]/u, source, return: :index)

    Enum.reduce_while(tokens, [], fn [{offset, length}], stack ->
      case binary_part(source, offset, length) do
        "[" ->
          {:cont, ["]" | stack]}

        "{" ->
          {:cont, ["}" | stack]}

        token when token in ["]", "}"] ->
          case stack do
            [^token] -> {:halt, offset + length}
            [^token | tail] -> {:cont, tail}
            _ -> {:halt, nil}
          end

        token when token in ["\"", "\r", "\n"] ->
          {:halt, nil}

        _ ->
          {:cont, stack}
      end
    end)
    |> case do
      length when is_integer(length) -> length
      _ -> nil
    end
  end

  def boundary(_), do: nil

  def parse!(<<open, rest::binary>>, line) when open in [?[, ?{] do
    {tree, remainder} = container(rest, if(open == ?[, do: :list, else: :map), line)
    if remainder != "", do: invalid(line, "unexpected text after closing bracket")
    tree
  end

  defp container(source, kind, line) do
    close = if kind == :list, do: "]", else: "}"
    {reversed, remaining} = parts(source, close, line, [])
    tokens = Enum.reverse(reversed)

    comma =
      Enum.any?(Enum.chunk_every(tokens, 2, 1, :discard), fn [a, b] -> a == "," and space?(b) end)

    {entries(tokens, kind, comma, line, [], nil), remaining}
  end

  defp parts(source, close, line, acc) do
    case Regex.run(@token, source) do
      [token] ->
        rest = binary_part(source, byte_size(token), byte_size(source) - byte_size(token))

        cond do
          token == close ->
            {acc, rest}

          token in ["]", "}"] ->
            invalid(line, "unexpected closing bracket")

          token in ["[", "{"] ->
            {value, tail} = container(rest, if(token == "[", do: :list, else: :map), line)
            parts(tail, close, line, [{:nested, value} | acc])

          true ->
            parts(rest, close, line, [token | acc])
        end

      nil ->
        invalid(line, "invalid or incomplete token")
    end
  end

  defp entries(tokens, kind, comma, line, acc, mode) do
    case skip(tokens) do
      [] ->
        {kind, Enum.reverse(acc)}

      ["," | _] ->
        invalid(line, "expected an entry before the comma")

      tokens ->
        {value, rest, mode} =
          if kind == :list do
            {value, rest} = entry(tokens, kind, comma, line)
            if match?([":" | _], rest), do: invalid(line, @list_colon)
            {value, rest, nil}
          else
            member(tokens, comma, line, mode, acc)
          end

        case skip(rest) do
          [] ->
            {kind, Enum.reverse([value | acc])}

          [","] ->
            invalid(line, "remove the trailing comma or add an entry after it")

          ["," | tail] when comma ->
            case skip(tail) do
              [] -> invalid(line, "remove the trailing comma or add an entry after it")
              next when next != tail -> entries(next, kind, comma, line, [value | acc], mode)
              _ -> invalid(line, @comma_space)
            end

          next when not comma and next != rest ->
            entries(next, kind, comma, line, [value | acc], mode)

          [punctuation | _] when kind == :map and punctuation in [":", "="] ->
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

  defp member([separator | _], _, line, _, _) when separator in [":", "="],
    do: invalid(line, "expected a map key before the separator")

  defp member([token | rest], comma, line, mode, acc) when is_binary(token) do
    key = if String.starts_with?(token, "\""), do: JSON.decode!(token), else: token
    if List.keymember?(acc, key, 0), do: invalid(line, "duplicate map key")
    after_space = skip(rest)
    spaced = rest != after_space

    {style, values} =
      case after_space do
        ["=" | tail] ->
          if spaced or skip(tail) != tail, do: invalid(line, @equals_hint)
          {:explicit, tail}

        [":" | tail] ->
          if tail == [], do: invalid(line, @map_value)
          if skip(tail) == tail, do: invalid(line, @map_colon)
          {:explicit, skip(tail)}

        _ when not spaced ->
          invalid(
            line,
            if(mode == :explicit and after_space == [], do: @map_spaces, else: @map_colon)
          )

        _ ->
          {:implicit, after_space}
      end

    if mode && style != mode, do: invalid(line, @map_spaces)
    if values == [] or match?(["," | _], values), do: invalid(line, @map_value)
    {value, remaining} = entry(values, :map, comma, line)
    {{key, value}, remaining, style}
  end

  defp member(_, _, line, _, _), do: invalid(line, "expected a map key")

  defp entry([{:nested, value} | rest], _, _, _), do: {value, rest}

  defp entry([":" | _], kind, _, line),
    do: invalid(line, if(kind == :list, do: @list_colon, else: @map_value))

  defp entry([token | rest], kind, comma, line)
       when is_binary(token) and token not in ["=", ","] do
    if comma and not String.starts_with?(token, "\"") do
      {tail, remaining} = Enum.split_while(rest, &(&1 != ","))

      cond do
        ":" in tail and kind == :list ->
          invalid(line, @list_colon)

        ":" in tail and missing_comma?({nil, {:scalar, token}}) ->
          invalid(line, @comma_space)

        ":" in tail ->
          invalid(line, @map_colon_value)

        Enum.any?(tail, &(not is_binary(&1) or &1 == "=" or String.starts_with?(&1, "\""))) ->
          invalid(line, "expected a separator between entries")

        true ->
          {{:scalar, String.trim_trailing(Enum.join([token | tail]), " ")}, remaining}
      end
    else
      {{:scalar, token}, rest}
    end
  end

  defp entry(_, _, _, line), do: invalid(line, "expected an entry")

  defp space?(value), do: is_binary(value) and String.starts_with?(value, " ")
  defp skip([head | rest] = tokens), do: if(space?(head), do: rest, else: tokens)
  defp skip([]), do: []
  defp invalid(line, detail), do: Error.syntax!(line, "invalid bracketed Tacit: " <> detail)
end
