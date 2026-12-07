defmodule Tacit.PatternProperties do
  @moduledoc false

  @space "\\x{9}-\\x{d}\\x{20}\\x{a0}\\x{1680}\\x{2000}-\\x{200a}\\x{2028}\\x{2029}\\x{202f}\\x{205f}\\x{3000}\\x{feff}"
  @word "a-zA-Z0-9_"
  @sets %{"d" => "0-9", "w" => @word, "s" => @space}
  @boundary "(?:(?<![#{@word}])(?=[#{@word}])|(?<=[#{@word}])(?![#{@word}]))"
  @any "[\\s\\S]"

  def compile!(pattern, pointer) do
    try do
      chars = String.to_charlist(pattern)
      if length(chars) > 4096, do: throw(:unsupported)
      {output, tail} = expression(chars, 0, [])
      if tail != [], do: throw(:invalid)

      case Regex.compile(IO.iodata_to_binary(output), "u") do
        {:ok, expression} -> expression
        {:error, {~c"regular expression is too large", _}} -> throw(:unsupported)
        {:error, _} -> throw(:invalid)
      end
    catch
      kind when kind in [:invalid, :unsupported] ->
        Tacit.Error.schema!(pointer, "#{kind} patternProperties expression #{inspect(pattern)}")
    end
  end

  def match?(pattern, pointer, key) do
    compiled = pattern |> compile!(pointer) |> Regex.re_pattern()

    case :re.run(key, compiled, [{:capture, :none}, :report_errors]) do
      :match ->
        true

      :nomatch ->
        false

      {:error, reason} ->
        Tacit.Error.schema!(
          pointer,
          "cannot evaluate patternProperties expression #{inspect(pattern)}: #{reason}"
        )
    end
  end

  defp expression(_chars, depth, _parts) when depth > 64, do: throw(:unsupported)

  defp expression([?| | rest], depth, parts), do: expression(rest, depth, ["|" | parts])

  defp expression([char | _] = chars, depth, parts) when char != ?) do
    {atom, assertion?, rest} = atom(chars, depth)
    {suffix, tail} = quantifier(rest)
    if assertion? and suffix != "", do: throw(:invalid)
    expression(tail, depth, [[atom, suffix] | parts])
  end

  defp expression(rest, _depth, parts), do: {Enum.reverse(parts), rest}

  defp atom([?^ | rest], _), do: {"\\A", true, rest}
  defp atom([?$ | rest], _), do: {"\\z", true, rest}
  defp atom([?. | rest], _), do: {"[^\\r\\n\\x{2028}\\x{2029}]", false, rest}
  defp atom([?\\, ?b | rest], _), do: {@boundary, true, rest}
  defp atom([?\\, ?B | rest], _), do: {["(?!", @boundary, ")"], true, rest}

  defp atom([?\\ | rest], _) do
    {token, _, tail} = escaped(rest, false)
    {token, false, tail}
  end

  defp atom([?[, ?^ | rest], _), do: character_class(rest, true)
  defp atom([?[ | rest], _), do: character_class(rest, false)
  defp atom([?(, ??, ?: | rest], depth), do: group(rest, depth)
  defp atom([?(, ?? | _], _), do: throw(:unsupported)
  defp atom([?( | rest], depth), do: group(rest, depth)
  defp atom([char | _], _) when char in ~c"*+?{}]", do: throw(:invalid)
  defp atom([char | rest], _), do: {scalar(char), false, rest}

  defp group(chars, depth) do
    case expression(chars, depth + 1, []) do
      {body, [?) | rest]} -> {["(?:", body, ")"], false, rest}
      _ -> throw(:invalid)
    end
  end

  defp quantifier([char | rest]) when char in ~c"*+?", do: lazy(<<char>>, rest)

  defp quantifier([?{ | rest]) do
    {lower, tail} = Enum.split_while(rest, &(&1 in ?0..?9))
    if lower == [], do: throw(:invalid)
    if List.to_integer(lower) > 65535, do: throw(:unsupported)

    case tail do
      [?} | more] ->
        lazy(["{", lower, "}"], more)

      [?, | more] ->
        {upper, tail} = Enum.split_while(more, &(&1 in ?0..?9))
        if upper != [] and List.to_integer(upper) < List.to_integer(lower), do: throw(:invalid)
        if upper != [] and List.to_integer(upper) > 65535, do: throw(:unsupported)

        case tail do
          [?} | rest] -> lazy(["{", lower, ",", upper, "}"], rest)
          _ -> throw(:invalid)
        end

      _ ->
        throw(:invalid)
    end
  end

  defp quantifier(rest), do: {"", rest}
  defp lazy(suffix, [?? | rest]), do: {[suffix, "?"], rest}
  defp lazy(suffix, rest), do: {suffix, rest}

  defp character_class(chars, negated?) do
    {members, rest} = class_members(chars, [])

    token =
      case members do
        [] ->
          if negated?, do: @any, else: "(?!)"

        _ ->
          alternatives = ["(?:", Enum.intersperse(members, "|"), ")"]
          if negated?, do: ["(?:(?!", alternatives, ")", @any, ")"], else: alternatives
      end

    {token, false, rest}
  end

  defp class_members([?] | rest], members), do: {Enum.reverse(members), rest}

  defp class_members(chars, members) do
    {first, lower, rest} = class_member(chars)

    case rest do
      [?-, next | tail] when next != ?] ->
        {last, upper, tail} = class_member([next | tail])
        if is_nil(lower) or is_nil(upper) or lower > upper, do: throw(:invalid)
        class_members(tail, [["[", first, "-", last, "]"] | members])

      _ ->
        class_members(rest, [first | members])
    end
  end

  defp class_member([]), do: throw(:invalid)
  defp class_member([?\\ | rest]), do: escaped(rest, true)
  defp class_member([char | rest]), do: {scalar(char), char, rest}

  defp escaped([char | rest], _) when char in ~c"dDwWsS" do
    lower = String.downcase(<<char>>)
    complement = if <<char>> == lower, do: "", else: "^"
    {["[", complement, Map.fetch!(@sets, lower), "]"], nil, rest}
  end

  defp escaped([char | _], _) when char in ~c"123456789pkP", do: throw(:unsupported)
  defp escaped([?b | rest], true), do: {scalar(8), 8, rest}

  defp escaped([?0, next | _], _) when next in ?0..?9, do: throw(:invalid)
  defp escaped([?0 | rest], _), do: {scalar(0), 0, rest}

  defp escaped([char | rest], _) when char in ~c"tnvfr" do
    point = %{?t => 9, ?n => 10, ?v => 11, ?f => 12, ?r => 13}[char]
    {scalar(point), point, rest}
  end

  defp escaped([?c, letter | rest], _) when letter in ?a..?z or letter in ?A..?Z do
    point = rem(letter, 32)
    {scalar(point), point, rest}
  end

  defp escaped([?x | rest], _), do: hex(rest, 2)

  defp escaped([?u, ?{ | rest], _) do
    case Enum.split_while(rest, &hex?/1) do
      {[_ | _] = digits, [?} | tail]} -> hex_result(digits, tail)
      _ -> throw(:invalid)
    end
  end

  defp escaped([?u | rest], _), do: hex(rest, 4)

  defp escaped([char | rest], in_class)
       when char in ~c"^$\\.*+?()[]{}|/" or (in_class and char == ?-) do
    {scalar(char), char, rest}
  end

  defp escaped(_, _), do: throw(:invalid)

  defp hex(chars, count) do
    {digits, tail} = Enum.split(chars, count)
    if length(digits) != count or not Enum.all?(digits, &hex?/1), do: throw(:invalid)
    hex_result(digits, tail)
  end

  defp hex?(char), do: char in ?0..?9 or char in ?a..?f or char in ?A..?F

  defp hex_result(digits, tail) do
    point = List.to_integer(digits, 16)
    {scalar(point), point, tail}
  end

  defp scalar(point) when point > 0x10FFFF, do: throw(:invalid)
  defp scalar(point) when point in 0xD800..0xDFFF, do: throw(:unsupported)
  defp scalar(point), do: ["\\x{", Integer.to_string(point, 16), "}"]
end
