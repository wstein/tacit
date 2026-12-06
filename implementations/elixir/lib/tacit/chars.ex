defmodule Tacit.Chars do
  @moduledoc false

  import Tacit.GeneratedSyntax, only: [control: 1, white_space: 1, bom: 0]

  @doc "C0 control characters and DEL."
  def control?(point), do: control(point)

  @doc "Unicode White_Space. U+180E is a format character, not whitespace."
  def space?(point), do: white_space(point)

  def space_or_bom?(point), do: point == bom() or space?(point)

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
