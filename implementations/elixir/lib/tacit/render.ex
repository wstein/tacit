defmodule Tacit.Render do
  @moduledoc false
  alias Tacit.{Chars, JSON, Number, Object, Schema}

  def bracket_start_at_boundary?(value) do
    String.starts_with?(value, ["[", "{", "("]) or
      String.contains?(value, [" [", " {", " (", "=[", "={", "=("])
  end

  def leading_zero?("-" <> rest), do: leading_unsigned_zero?(rest)
  def leading_zero?(value), do: leading_unsigned_zero?(value)
  defp leading_unsigned_zero?(<<"0", digit, _::binary>>) when digit in ?0..?9, do: true
  defp leading_unsigned_zero?(_), do: false

  def map_token(value, field, options) do
    token = scalar(value, field, options, :inline_token)

    if is_binary(value) and token == value and
         (not simple_word?(token) or open_bracket_token?(token)),
       do: JSON.encode!(value),
       else: token
  end

  def simple_word?(text) do
    text != "" and not String.starts_with?(text, ["\"", "[", "{", "("]) and
      not String.contains?(text, " ") and not Chars.any?(text, &Chars.control?/1)
  end

  def bare_assignment_key?(text), do: render_key(text) == text and simple_word?(text)

  def open_bracket_token?(text) do
    ~r/(?:^|[ =])(?=[\[{(])/u
    |> Regex.scan(text, return: :index)
    |> Enum.any?(fn [{offset, size}] ->
      start = offset + size
      is_nil(Tacit.Lexer.bracket_boundary(binary_part(text, start, byte_size(text) - start)))
    end)
  end

  def bracket_quote(value), do: value |> JSON.encode!() |> String.replace(<<127>>, "\\u007f")

  def scalar?(%Object{}), do: false
  def scalar?(value), do: not is_list(value)

  def scalar(value, schema, options, _) when is_boolean(value) do
    if Schema.allows?(schema, "string") do
      JSON.encode!(value)
    else
      case options[:boolean_style] do
        :yes_no -> if value, do: "yes", else: "no"
        :on_off -> if value, do: "on", else: "off"
        _ -> JSON.encode!(value)
      end
    end
  end

  def scalar(value, schema, options, context) when is_binary(value) do
    quote? =
      value == "" or value == "-" or Chars.space_at_edge?(value) or
        String.starts_with?(value, ["\"", "=", "#"]) or String.contains?(value, " #") or
        (Schema.container?(schema) and String.starts_with?(value, ["[", "{", "("])) or
        (context == :value and open_bracket_token?(value)) or
        Chars.any?(value, &Chars.control?/1) or not Schema.allows?(schema, "string") or
        literal?(value, schema) or
        (context in [:line, :first_cell, :inline_token] and
           String.starts_with?(value, ["#", "- "])) or
        (context == :line and String.starts_with?(value, ["$schema ", "$schema: "])) or
        (Schema.allows?(schema, "object") and Tacit.Parser.packed_assignment?(value)) or
        (context in [:cell, :first_cell] and
           (String.contains?(value, if(options[:compact], do: " ", else: "  ")) or
              bracket_start_at_boundary?(value))) or
        (context == :comma_item and
           (String.starts_with?(value, ",") or String.ends_with?(value, ",") or
              String.contains?(value, [", ", "=", "\""]))) or
        (context in [:token, :bracket_token] and
           Chars.any?(value, &(&1 in ~c| []{}()=,:" |))) or
        (context == :bracket_token and Chars.any?(value, &Chars.space_or_bom?/1)) or
        (context == :assignment and
           (String.contains?(value, [" ", "\""]) or bracket_start_at_boundary?(value)))

    cond do
      quote? and context == :bracket_token -> bracket_quote(value)
      quote? -> JSON.encode!(value)
      true -> value
    end
  end

  def scalar(value, _, _, _), do: JSON.encode!(value)

  def literal?(text, schema) do
    (Number.token?(text) and Schema.allows?(schema, "integer")) or
      (text == "null" and Schema.allows?(schema, "null")) or
      (text in ~w(true false) and Schema.allows?(schema, "boolean"))
  end

  def pad(indent, text), do: String.duplicate(" ", indent) <> text

  def render_key(key) do
    if key in ["", "-", "$schema"] or String.starts_with?(key, ["#", "\"", "[", "{", "("]) or
         (key != ":" and String.ends_with?(key, ":")) or
         Chars.any?(key, &(Chars.space_or_bom?(&1) or Chars.control?(&1) or &1 == ?=)) do
      JSON.encode!(key)
    else
      key
    end
  end
end
