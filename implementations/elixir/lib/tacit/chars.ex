defmodule Tacit.Chars do
  @moduledoc false

  @doc "C0 control characters and DEL."
  def control?(point), do: point in 0..31 or point == 127

  # Preserve the character set used by the original OTP regex, including
  # U+180E. It is not in the current Unicode White_Space property.
  def space?(point) do
    point in 9..13 or point in [32, 0x85, 0xA0, 0x1680, 0x180E] or
      point in 0x2000..0x200A or point in [0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
  end

  def space_or_bom?(point), do: point == 0xFEFF or space?(point)

  def any?(<<>>, _), do: false

  def any?(<<point::utf8, rest::binary>>, predicate),
    do: predicate.(point) or any?(rest, predicate)

  def space_at_edge?(""), do: false

  def space_at_edge?(text) do
    space_or_bom?(text |> String.first() |> edge_point(:first)) or
      space_or_bom?(text |> String.last() |> edge_point(:last))
  end

  defp edge_point(grapheme, :first), do: grapheme |> String.next_codepoint() |> elem(0) |> point()
  defp edge_point(grapheme, :last), do: grapheme |> String.codepoints() |> List.last() |> point()
  defp point(<<point::utf8>>), do: point
end
