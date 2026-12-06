defmodule Tacit.DisplayWidth do
  @moduledoc false

  alias Tacit.GeneratedWidth

  def measure(text), do: measure(text, 0, 0, nil, false, false)

  defp measure(<<>>, total, _, _, _, _), do: total

  defp measure(<<point::utf8, rest::binary>>, total, last, base, join_next, regional) do
    indicator = point in 0x1F1E6..0x1F1FF
    keycap = point == 0x20E3 and (base in [0x23, 0x2A] or base in 0x30..0x39)

    {total, last, base} =
      cond do
        point in [0xFE0E, 0xFE0F] or keycap ->
          if last > 0 do
            adjusted = if point == 0xFE0E, do: 1, else: 2
            {total + adjusted - last, adjusted, base}
          else
            {total, last, base}
          end

        contains?(GeneratedWidth.zero(), point) ->
          {total, last, base}

        true ->
          width =
            cond do
              (join_next and contains?(GeneratedWidth.pictographic(), point)) or
                  (regional and indicator) ->
                0

              contains?(GeneratedWidth.spacing(), point) ->
                1

              indicator or contains?(GeneratedWidth.emoji(), point) or
                  contains?(GeneratedWidth.wide(), point) ->
                2

              true ->
                1
            end

          {total + width, width, point}
      end

    measure(rest, total, last, base, point == 0x200D and base != nil, indicator and not regional)
  end

  defp contains?(ranges, point), do: search(ranges, point, 0, tuple_size(ranges) - 1)

  defp search(_, _, low, high) when low > high, do: false

  defp search(ranges, point, low, high) do
    mid = div(low + high, 2)
    {first, last} = elem(ranges, mid)

    cond do
      point < first -> search(ranges, point, low, mid - 1)
      point > last -> search(ranges, point, mid + 1, high)
      true -> true
    end
  end
end
