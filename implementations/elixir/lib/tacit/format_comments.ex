defmodule Tacit.FormatComments do
  @moduledoc false

  alias Tacit.{Error, Lexer, Parser, Typer}

  def anchor(schema, line, kind \\ :value)
  def anchor(%{format_trace: nil}, _, _), do: :ok

  def anchor(%{format_trace: trace, data_path: path}, line, kind) do
    :ets.insert_new(trace, {{:anchor, kind, path}, line})
  end

  def literal(%{format_trace: nil}, _), do: :ok
  def literal(%{format_trace: trace}, line), do: :ets.insert(trace, {{:literal, line}, true})

  def decode!(source, schema, trace? \\ false) do
    document = Parser.document(source)
    raw = Lexer.lines(source)

    if trace? or Enum.any?(raw, &String.starts_with?(&1.text, "#")) do
      trace = :ets.new(__MODULE__, [:private])

      try do
        value = Typer.decode!(document, %{schema | format_trace: trace})

        anchors =
          for {{:anchor, kind, path}, line} <- :ets.tab2list(trace), do: {{kind, path}, line}

        physical = Map.new(raw, &{&1.number, &1})
        original = source |> String.split("\n") |> List.to_tuple()

        comments =
          for line <- raw,
              String.starts_with?(line.text, "#"),
              not :ets.member(trace, {:literal, line.number}) do
            text = original |> elem(line.number - 1) |> String.trim_trailing("\r")
            {line.number, line.indent, String.trim_leading(text, " ")}
          end

        {value,
         %{
           comments: attach(comments, anchors),
           anchors: Map.new(anchors),
           lines: physical,
           comment_lines: Map.new(comments, fn {line, _, text} -> {line, text} end)
         }}
      after
        :ets.delete(trace)
      end
    else
      {Typer.decode!(document, schema), %{comments: []}}
    end
  end

  def boundaries(layout) do
    Enum.reduce(layout.comments, MapSet.new(), fn
      {{:value, path}, _, _}, acc -> MapSet.put(acc, Enum.reverse(Enum.map(path, &to_string/1)))
      _, acc -> acc
    end)
  end

  def restore(output, value, %{comments: comments}, schema) do
    {_, target} = decode!(output, schema, true)
    lines = String.split(output, "\n")
    reusable = Enum.frequencies_by(target.comments, fn {anchor, _, text} -> {anchor, text} end)

    with {:ok, insertions} <- insertions(comments, target, reusable, length(lines)) do
      {candidate, expected} =
        lines
        |> Enum.with_index(1)
        |> Enum.map_reduce([], fn {line, offset}, expected ->
          added = Enum.reverse(Map.get(insertions, offset, []))
          expected = Enum.reduce(added, expected, &[String.trim_leading(&1, " ") | &2])

          expected =
            case Map.fetch(target.comment_lines, offset) do
              {:ok, text} -> [text | expected]
              :error -> expected
            end

          {added ++ [line], expected}
        end)

      candidate = candidate |> List.flatten() |> Enum.join("\n")
      {decoded, actual} = decode!(candidate, schema)
      texts = Enum.map(actual.comments, fn {_, _, text} -> text end)

      if decoded == value and texts == Enum.reverse(expected), do: candidate
    end
  rescue
    Error -> nil
  end

  defp attach(comments, anchors) do
    ordered =
      Enum.sort_by(anchors, fn {{kind, path}, line} ->
        {line, if(kind == :value, do: 1, else: 0), length(path), path}
      end)

    Enum.map_reduce(comments, ordered, fn {number, indent, text}, remaining ->
      next = Enum.drop_while(remaining, fn {_, line} -> line <= number end)

      key =
        case next do
          [{anchor, _} | _] -> anchor
          [] -> :eof
        end

      {{key, indent, text}, next}
    end)
    |> elem(0)
  end

  defp insertions(comments, target, reusable, eof) do
    Enum.reduce_while(comments, {:ok, %{}, 0, reusable}, fn {key, indent, text},
                                                            {:ok, acc, previous, copies} ->
      case Map.get(copies, {key, text}, 0) do
        count when count > 0 ->
          {:cont, {:ok, acc, previous, Map.put(copies, {key, text}, count - 1)}}

        _ ->
          offset = nearest(key, target.anchors, eof)

          if offset && offset >= previous do
            spaces =
              case target.lines[offset] do
                nil -> indent
                line -> line.indent
              end

            comment = String.duplicate(" ", spaces) <> text
            {:cont, {:ok, Map.update(acc, offset, [comment], &[comment | &1]), offset, copies}}
          else
            {:halt, :error}
          end
      end
    end)
    |> case do
      {:ok, result, _, _} -> {:ok, result}
      :error -> :error
    end
  end

  defp nearest(:eof, _, eof), do: eof

  defp nearest({:header, _} = key, anchors, _) do
    Map.get(anchors, key) || anchors |> Map.values() |> Enum.min(fn -> nil end)
  end

  defp nearest({kind, path} = key, anchors, eof) do
    Map.get(anchors, key) ||
      case {kind, path} do
        {:table_header, path} -> nearest({:value, [0 | path]}, anchors, eof)
        {:value, [_ | parent]} -> nearest({:value, parent}, anchors, eof)
        _ -> anchors |> Map.values() |> Enum.min(fn -> nil end)
      end
  end
end
