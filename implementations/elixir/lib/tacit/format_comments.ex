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

  def multiline(%{format_trace: nil}, _), do: :ok
  def multiline(%{format_trace: trace}, line), do: :ets.insert(trace, {{:multiline, line}, true})

  def decode!(source, schema, trace? \\ false) do
    document = Parser.document(source)
    raw = Lexer.lines(source)

    if trace? or Enum.any?(raw, &(&1.inline_comment != nil or String.starts_with?(&1.text, "#"))) do
      trace = :ets.new(__MODULE__, [:private])

      try do
        value = Typer.decode!(document, %{schema | format_trace: trace})

        anchors =
          for {{:anchor, kind, path}, line} <- :ets.tab2list(trace), do: {{kind, path}, line}

        physical = Map.new(raw, &{&1.number, &1})
        original = source |> String.split("\n") |> List.to_tuple()

        comment_owners =
          for %Lexer.Line{number: number, physical: [_ | continuation]} <-
                Parser.lines(document.nodes),
              :ets.member(trace, {:multiline, number}),
              line <- continuation,
              into: %{},
              do: {line.number, number}

        comments =
          for line <- raw,
              line.inline_comment != nil or String.starts_with?(line.text, "#"),
              not :ets.member(trace, {:literal, line.number}) do
            text = original |> elem(line.number - 1) |> String.trim_trailing("\r")

            {line.number, line.indent, line.inline_comment || String.trim_leading(text, " "),
             line.inline_comment != nil}
          end

        {value,
         %{
           comments: attach(comments, anchors, comment_owners),
           anchors: Map.new(anchors),
           lines: physical,
           comment_lines: Map.new(comments, fn {line, _, text, _} -> {line, text} end)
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

    reusable =
      target.comment_lines
      |> Map.keys()
      |> Enum.sort()
      |> Enum.zip(target.comments)
      |> Enum.group_by(fn {_, {anchor, _, text}} -> {anchor, text} end, &elem(&1, 0))

    with {:ok, insertions, replaced} <- insertions(comments, target, reusable, length(lines)) do
      {candidate, expected} =
        lines
        |> Enum.with_index(1)
        |> Enum.map_reduce([], fn {line, offset}, expected ->
          added = Enum.reverse(Map.get(insertions, offset, []))
          expected = Enum.reduce(added, expected, &[String.trim_leading(&1, " ") | &2])

          if MapSet.member?(replaced, offset) do
            {added, expected}
          else
            expected =
              case Map.fetch(target.comment_lines, offset) do
                {:ok, text} -> [text | expected]
                :error -> expected
              end

            {added ++ [line], expected}
          end
        end)

      candidate = candidate |> List.flatten() |> Enum.join("\n")
      {decoded, actual} = decode!(candidate, schema)
      texts = Enum.map(actual.comments, fn {_, _, text} -> text end)

      if decoded == value and texts == Enum.reverse(expected), do: candidate
    end
  rescue
    Error -> nil
  end

  defp attach(comments, anchors, comment_owners) do
    ordered =
      Enum.sort_by(anchors, fn {{kind, path}, line} ->
        {line, if(kind == :value, do: 1, else: 0), length(path), path}
      end)

    Enum.map_reduce(comments, ordered, fn {number, indent, text, inline}, remaining ->
      minimum = Map.get(comment_owners, number, if(inline, do: number, else: number + 1))
      next = Enum.drop_while(remaining, fn {_, line} -> line < minimum end)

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
    Enum.reduce_while(comments, {:ok, %{}, 0, reusable, MapSet.new()}, fn
      {key, indent, text}, {:ok, acc, previous, copies, replaced} ->
        offset = nearest(key, target.anchors, eof)

        if offset && offset >= previous do
          spaces =
            case target.lines[offset] do
              nil -> indent
              line -> line.indent
            end

          {copies, replaced} =
            case Map.get(copies, {key, text}, []) do
              [line | remaining] ->
                {Map.put(copies, {key, text}, remaining), MapSet.put(replaced, line)}

              [] ->
                {copies, replaced}
            end

          comment = String.duplicate(" ", spaces) <> text

          {:cont,
           {:ok, Map.update(acc, offset, [comment], &[comment | &1]), offset, copies, replaced}}
        else
          {:halt, :error}
        end
    end)
    |> case do
      {:ok, result, _, _, replaced} -> {:ok, result, replaced}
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
