defmodule Tacit do
  @moduledoc "Native Tacit Draft 0.10 codec. See the Elixir README for the implemented conformance surface."

  alias Tacit.{Bracketed, Error, JSON, Number, Object, Schema}

  @equals_hint "remove the spaces around `=` or use `: `"
  @tab_hint "Tab is not allowed here. Use a space."
  @quoted ~S/"(?:[^"\\\x00-\x1f]|\\.)*"/

  @doc "Decode Tacit text using the supplied schema."
  def decode!(source, schema \\ nil, options \\ []) when is_binary(source) do
    schema = Schema.root(schema, options)
    lines = source |> String.split("\n") |> Enum.with_index(1) |> Enum.map(&line/1)

    lines =
      lines |> Enum.drop_while(&trivia?/1) |> drop_header(schema) |> Enum.drop_while(&trivia?/1)

    case lines |> Enum.reverse() |> Enum.drop_while(&trivia?/1) |> Enum.reverse() do
      [] ->
        empty(schema, 1)

      [{n, indent, text}] = single ->
        check_tab!(text, n)

        cond do
          Schema.only?(schema, "array") and Schema.only?(Schema.item(schema), "array") and
              length(cells(text, 2)) > 1 ->
            unmarked_array(single, indent, Schema.item(schema))

          bracket?(text) or not Schema.container?(schema) or scalar_root?(text, schema) ->
            inline(text, schema, n)

          true ->
            block(single, schema)
        end

      [{line, _, text} | _] = content ->
        if bracket?(text) and Schema.container?(schema) and json_block?(content),
          do:
            Error.syntax!(
              line,
              "JSON input is not supported; convert with `tacit encode SCHEMA data.json`"
            )

        block(content, schema)
    end
  end

  @doc "Encode an ordered JSON value using the lossless base layout."
  defdelegate encode!(value, schema \\ nil, options \\ []), to: Tacit.Writer

  defp line({raw, number}) do
    stripped = Regex.replace(~r/[ \r]+$/, raw, "")
    text = String.trim_leading(stripped, " ")
    {number, byte_size(stripped) - byte_size(text), text}
  end

  defp trivia?({_, _, ""}), do: true
  defp trivia?({_, _, "#" <> _}), do: true
  defp trivia?(_), do: false

  defp drop_header([{n, 0, text} | rest] = lines, schema) do
    if Regex.match?(~r/^\$schema:? /, text) and
         Schema.get(Schema.get(schema, "properties"), "$schema", :absent) == :absent do
      check_tab!(text, n)
      rest
    else
      lines
    end
  end

  defp drop_header(lines, _), do: lines

  defp check_tab!(text, line) do
    if String.contains?(text, "\t"), do: Error.syntax!(line, @tab_hint)
  end

  defp scalar_root?(text, schema) do
    match?({:ok, _}, quoted(text)) or Number.token?(text) or text in ~w(true false null) or
      (Schema.allows?(schema, "boolean") and not Schema.allows?(schema, "string") and
         text in ~w(yes no on off))
  end

  defp json_block?(lines) do
    source =
      Enum.map_join(lines, "\n", fn {_, spaces, text} -> String.duplicate(" ", spaces) <> text end)

    if json_document?(source) do
      Enum.each(lines, fn {line, _, text} -> check_tab!(text, line) end)
      true
    else
      false
    end
  end

  defp json_document?(source) do
    _ = JSON.decode!(source)
    true
  rescue
    [ArgumentError, ErlangError] -> false
  end

  defp bracket?(<<"[", _::binary>>), do: true
  defp bracket?(<<"{", _::binary>>), do: true
  defp bracket?(_), do: false

  defp inline(text, schema, line) do
    if bracket?(text) and Schema.container?(schema) do
      type_tree(Bracketed.parse!(text, line), schema, line)
    else
      scalar(text, schema, line)
    end
  end

  defp type_tree({:map, entries}, schema, line) do
    require_type!("object", schema, line)

    %Object{
      entries:
        Enum.map(entries, fn {key, value} ->
          {key, type_tree(value, Schema.property(schema, key), line)}
        end)
    }
  end

  defp type_tree({:list, entries}, schema, line) do
    require_type!("array", schema, line)
    item = Schema.item(schema)
    Enum.map(entries, &type_tree(&1, item, line))
  end

  defp type_tree({:scalar, token}, schema, line) do
    value = scalar(token, schema, line)
    require_type!(Schema.kind(value), schema, line)
    value
  end

  defp quoted(<<"\"", _::binary>> = text) do
    try do
      case JSON.decode!(text) do
        value when is_binary(value) -> {:ok, value}
        _ -> :error
      end
    rescue
      [ArgumentError, ErlangError] -> :error
    end
  end

  defp quoted(_), do: :bare

  defp scalar(text, schema, line) do
    case quoted(text) do
      {:ok, value} ->
        value

      :error ->
        Error.syntax!(line, "invalid quoted string")

      :bare ->
        number? = Number.token?(text)
        number = %Number{source: text}

        cond do
          text == "null" and Schema.allows?(schema, "null") ->
            nil

          text in ~w(true false) and Schema.allows?(schema, "boolean") ->
            text == "true"

          text in ~w(yes no on off) and Schema.allows?(schema, "boolean") and
              not Schema.allows?(schema, "string") ->
            text in ~w(yes on)

          number? and
              (Schema.allows?(schema, "number") or
                 (Schema.allows?(schema, "integer") and Number.integral?(number))) ->
            number

          Schema.allows?(schema, "string") ->
            text

          true ->
            hint =
              if Schema.allows?(schema, "integer") and String.contains?(text, ","),
                do: "; use `, ` between entries",
                else: ""

            Error.type!(
              line,
              JSON.encode!(text) <>
                " is not a valid " <> Enum.join(Schema.types(schema), "|") <> hint
            )
        end
    end
  end

  defp require_type!(kind, schema, line) do
    if not Schema.allows?(schema, kind),
      do: Error.type!(line, kind <> " is not a valid " <> Enum.join(Schema.types(schema), "|"))
  end

  defp empty(schema, line) do
    cond do
      Schema.allows?(schema, "object") ->
        %Object{}

      Schema.allows?(schema, "array") ->
        []

      Schema.allows?(schema, "string") ->
        ""

      true ->
        Error.type!(line, "empty value is not a valid " <> Enum.join(Schema.types(schema), "|"))
    end
  end

  defp block([{n, indent, text} | _] = rows, schema) do
    unless Schema.only?(schema, "string"), do: check_tab!(text, n)

    cond do
      Schema.only?(schema, "string") ->
        text_block(rows, indent)

      Schema.allows?(schema, "array") and
          (marker?(text) or not Schema.allows?(schema, "object")) ->
        item = Schema.item(schema)

        if marker?(text),
          do: array(rows, indent, item, true),
          else: unmarked_array(rows, indent, item)

      Schema.allows?(schema, "object") ->
        %Object{entries: object(rows, indent, schema, [])}

      true ->
        Error.type!(n, "block is not a valid " <> Enum.join(Schema.types(schema), "|"))
    end
  end

  defp marker?(text), do: text == "-" or String.starts_with?(text, "- ")

  defp text_block(rows, indent) do
    rows
    |> Enum.reverse()
    |> Enum.drop_while(&trivia?/1)
    |> Enum.reverse()
    |> Enum.flat_map(fn
      {_, _, ""} -> [""]
      {_, spaces, "#" <> _} when spaces < indent -> []
      {number, spaces, _} when spaces < indent -> Error.syntax!(number, "text block dedented")
      {_, spaces, text} -> [String.duplicate(" ", spaces - indent) <> text]
    end)
    |> Enum.join("\n")
  end

  defp children(rows, indent) do
    Enum.split_while(rows, fn {_, spaces, _} = row -> spaces > indent or trivia?(row) end)
  end

  defp object(rows, indent, schema, result, record \\ false) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] ->
        Enum.reverse(result)

      [{n, spaces, text} | tail] ->
        check_tab!(text, n)
        if spaces != indent, do: Error.syntax!(n, "unexpected indentation")
        if marker?(text), do: Error.syntax!(n, "list item in object")
        {nested, rest} = children(tail, indent)

        pairs =
          case assignments(text) do
            {:ok, pairs} ->
              decoded =
                Enum.map(pairs, fn {key, token} ->
                  {key, inline(token, Schema.property(schema, key), n)}
                end)

              case Enum.drop_while(nested, &trivia?/1) do
                [] ->
                  decoded

                [{_, child_indent, _} | _] = rows when record ->
                  object(rows, child_indent, schema, Enum.reverse(decoded), true)

                _ ->
                  Error.syntax!(n, "value and indented block")
              end

            :spaced ->
              Error.syntax!(n, @equals_hint)

            :no ->
              {key, token} = key_line(text, n)

              if token && bracket?(token) && is_nil(Bracketed.boundary(token)) do
                case tail do
                  [{number, _, "\t" <> _ = next} | _] -> check_tab!(next, number)
                  _ -> :ok
                end
              end

              if record and record_pairs?(text, schema, key, token, n) do
                entries = bare_pairs(text, schema, n)

                case Enum.drop_while(nested, &trivia?/1) do
                  [] ->
                    entries

                  [{_, child_indent, _} | _] = rows ->
                    object(rows, child_indent, schema, Enum.reverse(entries), true)
                end
              else
                [{key, member(token, nested, Schema.property(schema, key), n)}]
              end
          end

        result =
          Enum.reduce(pairs, result, fn {key, value}, acc ->
            if List.keymember?(acc, key, 0), do: Error.syntax!(n, "duplicate key")
            [{key, value} | acc]
          end)

        object(rest, indent, schema, result, record)
    end
  end

  defp record_pairs?(text, schema, key, token, line) do
    property = Schema.property(schema, key)

    if not is_nil(token) and not Schema.allows?(property, "string") and
         not Schema.container?(property) and
         length(cells(text, 1)) >= 4 do
      try do
        _ = bare_pairs(text, schema, line)
        true
      rescue
        Error -> false
      end
    else
      false
    end
  end

  defp key_line(text, n) do
    case Regex.run(~r/^(#{@quoted})(.*)$/u, text) do
      [_, key, rest] ->
        {JSON.decode!(key), after_key(rest, n)}

      _ ->
        [key | tail] = String.split(text, " ", parts: 2)

        rest =
          case tail do
            [value] -> " " <> value
            [] -> ""
          end

        if String.ends_with?(key, "=") and rest != "", do: Error.syntax!(n, @equals_hint)
        if String.contains?(key, "="), do: Error.syntax!(n, "quote object keys containing =")

        {if(byte_size(key) > 1, do: String.replace_suffix(key, ":", ""), else: key),
         after_key(rest, n)}
    end
  end

  defp after_key("", _), do: nil
  defp after_key(":", _), do: nil
  defp after_key(": " <> rest, n), do: after_key(" " <> rest, n)

  defp after_key(" " <> _ = text, n) do
    value = String.trim_leading(text, " ")
    if String.starts_with?(value, "="), do: Error.syntax!(n, @equals_hint)
    if value == "", do: nil, else: value
  end

  defp after_key(_, n), do: Error.syntax!(n, "expected space after key")

  defp member(nil, rows, schema, n) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] -> empty(schema, n)
      content -> block(content, schema)
    end
  end

  defp member(text, rows, schema, n) do
    nested = Enum.drop_while(rows, &trivia?/1)

    result =
      cond do
        bracket?(text) or literal?(text, schema) ->
          inline(text, schema, n)

        Schema.get(schema, "x-tacit-schema-syntax") == "type" and schema_types(cells(text, 1)) ->
          schema_types(cells(text, 1))

        Schema.get(schema, "x-tacit-schema-syntax") == "enum" ->
          Enum.map(cells(text, 1), &scalar(&1, Schema.root(nil), n))

        Schema.allows?(schema, "array") and not Schema.container?(Schema.item(schema)) and
          not Schema.allows?(schema, "object") and not Schema.allows?(schema, "string") ->
          Enum.map(inline_list(text, n), &scalar(&1, Schema.item(schema), n))

        Schema.allows?(schema, "object") ->
          compact? = not Schema.allows?(schema, "string")

          case assignments(text) do
            {:ok, pairs} when compact? or length(pairs) > 1 ->
              %Object{entries: decode_pairs(pairs, schema, n)}

            :spaced when compact? ->
              Error.syntax!(n, @equals_hint)

            _ when compact? ->
              if Schema.get(schema, "x-tacit-schema-syntax") == "subschema" do
                schema_head(text, schema, n) || positional_or_inline(text, schema, n)
              else
                positional_or_inline(text, schema, n)
              end

            _ ->
              inline(text, schema, n)
          end

        true ->
          inline(text, schema, n)
      end

    case {result, nested} do
      {result, []} ->
        result

      {%Object{entries: entries}, [{_, indent, _} | _] = rows} ->
        if bracket?(text), do: Error.syntax!(n, "value and indented block")
        %Object{entries: object(rows, indent, schema, Enum.reverse(entries), true)}

      _ ->
        Error.syntax!(n, "value and indented block")
    end
  end

  defp literal?(text, schema) do
    match?({:ok, _}, quoted(text)) or
      (Number.token?(text) and Schema.allows?(schema, "integer")) or
      (text == "null" and Schema.allows?(schema, "null")) or
      (text in ~w(true false) and Schema.allows?(schema, "boolean")) or
      (text in ~w(yes no on off) and Schema.allows?(schema, "boolean") and
         not Schema.allows?(schema, "string"))
  end

  @schema_types ~w(array boolean integer null number object string)
  defp schema_types(tokens) do
    names =
      Enum.map(tokens, fn token ->
        case quoted(token) do
          {:ok, name} -> name
          _ -> token
        end
      end)

    if names != [] and Enum.all?(names, &(&1 in @schema_types)) do
      case {tokens, names} do
        {["\"" <> _], [_]} -> nil
        {_, [name]} -> name
        {_, names} -> names
      end
    end
  end

  defp schema_head("enum " <> rest, schema, n) do
    %Object{
      entries: [
        {"enum", member(String.trim_leading(rest, " "), [], Schema.property(schema, "enum"), n)}
      ]
    }
  end

  defp schema_head(text, schema, n) do
    text = String.replace_prefix(text, "type ", "")

    named =
      Regex.run(~r/(?:\A| )\K(?:#{@quoted}|[^ ="[\]{}]+)=/u, text, return: :index)

    {prefix, pairs} =
      case named do
        [{index, _}] ->
          rest = binary_part(text, index, byte_size(text) - index)

          case assignments(rest) do
            {:ok, fields} -> {String.trim_trailing(binary_part(text, 0, index), " "), fields}
            _ -> {text, []}
          end

        _ ->
          {text, []}
      end

    words = cells(prefix, 1)
    type = schema_types(words)

    head =
      cond do
        type ->
          {"type", type}

        match?([_], words) and not String.starts_with?(prefix, ["\"", "[", "{"]) and
            Regex.match?(~r/[\#\/:]/, prefix) ->
          {"$ref", prefix}

        pairs != [] and match?([_], words) ->
          Error.syntax!(n, JSON.encode!(prefix) <> " is not a JSON Schema type")

        true ->
          nil
      end

    if head do
      if List.keymember?(pairs, elem(head, 0), 0),
        do: Error.syntax!(n, "duplicate schema keyword")

      %Object{entries: [head | decode_pairs(pairs, schema, n)]}
    end
  end

  defp decode_pairs(pairs, schema, n) do
    keys = Enum.map(pairs, &elem(&1, 0))
    if length(keys) != MapSet.size(MapSet.new(keys)), do: Error.syntax!(n, "duplicate key")

    Enum.map(pairs, fn {key, token} ->
      property = Schema.property(schema, key)

      result =
        if Schema.get(property, "x-tacit-schema-syntax") == "subschema" and
             not literal?(token, property) do
          schema_head(token, property, n) || inline(token, property, n)
        else
          inline(token, property, n)
        end

      {key, result}
    end)
  end

  defp positional_or_inline(text, schema, n) do
    [first | _] = cells(text, 1)
    keys = Schema.get(schema, "x-tacit-positional")
    declared = Schema.get(schema, "properties")

    if is_list(keys) and
         Schema.get(declared, String.replace_suffix(first, ":", ""), :absent) == :absent do
      %Object{entries: positional(text, keys, schema, n)}
    else
      %Object{entries: bare_pairs(text, schema, n)}
    end
  end

  defp positional(text, keys, schema, n) do
    comma? = comma_mode?(text)
    tokens = if comma?, do: inline_list(text, n), else: cells(text, 1)

    {positions, named} =
      Enum.split_while(tokens, fn token ->
        String.starts_with?(token, "\"") or not String.contains?(token, "=")
      end)

    if comma? and named != [],
      do: Error.syntax!(n, "comma positional values cannot use named assignments")

    if positions == [] or length(positions) > length(keys),
      do: Error.syntax!(n, "invalid number of positional values")

    pairs =
      case named do
        [] ->
          []

        _ ->
          case assignments(Enum.join(named, " ")) do
            {:ok, pairs} -> pairs
            _ -> Error.syntax!(n, "positional value after a named value")
          end
      end

    decode_pairs(Enum.zip(keys, positions) ++ pairs, schema, n)
  end

  defp bare_pairs(text, schema, n) do
    tokens = cells(text, 1)

    if length(tokens) < 2 or rem(length(tokens), 2) != 0,
      do: Error.syntax!(n, "expected inline map pairs")

    pairs =
      Enum.map(Enum.chunk_every(tokens, 2), fn [key, token] ->
        key =
          case quoted(key) do
            {:ok, name} ->
              name

            :error ->
              Error.syntax!(n, "invalid quoted map key")

            :bare ->
              if String.contains?(key, "="),
                do: Error.syntax!(n, "quote object keys containing =")

              String.replace_suffix(key, ":", "")
          end

        if not String.starts_with?(token, "\"") and String.contains?(token, "="),
          do: Error.syntax!(n, "quote values containing = in an inline map")

        if Schema.get(schema, "x-tacit-schema-syntax") == "subschema" and
             Schema.get(Schema.get(schema, "properties"), key, :absent) == :absent,
           do: Error.syntax!(n, "unknown schema keyword")

        {key, token}
      end)

    decode_pairs(pairs, schema, n)
  end

  defp comma_mode?(text), do: comma_offsets(text) != []

  defp comma_offsets(text) do
    Regex.scan(~r/(?<![^ =])#{@quoted}|, /u, text, return: :index)
    |> Enum.flat_map(fn [{start, count}] ->
      if count == 2 and binary_part(text, start, count) == ", ", do: [start], else: []
    end)
  end

  @doc false
  def packed_assignment?(text), do: match?({:ok, [_, _ | _]}, assignments(text))

  defp assignments(text), do: assignments(text, [])
  defp assignments("", []), do: :no
  defp assignments("", pairs), do: {:ok, Enum.reverse(pairs)}

  defp assignments(text, pairs) do
    case Regex.run(~r/\A(#{@quoted}|[^ ="[\]{}]+)( *)=( *)(.*)\z/u, text) do
      [_, _, left, right, _] when left != "" or right != "" ->
        :spaced

      [_, key, "", "", rest] ->
        boundary = cell_boundary(rest, 1)

        if boundary == 0 do
          :no
        else
          <<token::binary-size(boundary), tail::binary>> = rest

          key =
            case quoted(key) do
              {:ok, name} -> name
              _ -> key
            end

          assignments(String.trim_leading(tail, " "), [{key, token} | pairs])
        end

      _ ->
        :no
    end
  end

  defp inline_list(text, line) do
    offsets = comma_offsets(text)

    tokens =
      case offsets do
        [] ->
          cells(text, 1)

        offsets ->
          {items, start} =
            Enum.map_reduce(offsets, 0, fn offset, start ->
              {binary_part(text, start, offset - start), offset + 2}
            end)

          items ++ [binary_part(text, start, byte_size(text) - start)]
      end

    Enum.each(tokens, fn token ->
      case quoted(token) do
        {:ok, _} ->
          :ok

        :error ->
          Error.syntax!(line, "invalid quoted list item")

        :bare ->
          if token == "" or String.starts_with?(token, [",", "[", "{"]) or
               String.ends_with?(token, ",") or Regex.match?(~r/[\x00-\x1f\x7f]/u, token),
             do: Error.syntax!(line, "invalid bare inline list item")

          if offsets != [] and
               (String.contains?(token, "\"") or
                  Regex.match?(~r/(*UCP)(?:\A[\s\x{FEFF}]|[\s\x{FEFF}]\z)/u, token)),
             do: Error.syntax!(line, "invalid comma-separated list item")
      end
    end)

    tokens
  end

  defp unmarked_array([{_, _, first} | _] = rows, indent, item) do
    cond do
      Schema.only?(item, "object") and Regex.match?(~r/\A[^\s"=]+ {2,}\S/u, first) ->
        table(rows, indent, item)

      Schema.only?(item, "object") ->
        groups(rows, indent, item, MapSet.new(), [], [])

      Schema.only?(item, "array") ->
        rows
        |> Enum.reject(&trivia?/1)
        |> Enum.map(fn {line, spaces, text} ->
          require_row!(line, spaces, text, indent)
          Enum.map(cells(text, 2), &inline(&1, Schema.item(item), line))
        end)

      not Schema.container?(item) and not Schema.allows?(item, "string") ->
        rows
        |> Enum.reject(&trivia?/1)
        |> Enum.flat_map(fn {line, spaces, text} ->
          require_row!(line, spaces, text, indent)
          tokens = if bracket?(text), do: [text], else: cells(text, 1)
          Enum.map(tokens, &inline(&1, item, line))
        end)

      true ->
        array(rows, indent, item, false)
    end
  end

  defp groups(rows, indent, item, keys, current, records) do
    case rows do
      [] ->
        Enum.reverse(add_group(current, indent, item, records))

      [{_, _, ""} | tail] ->
        groups(
          Enum.drop_while(tail, &trivia?/1),
          indent,
          item,
          MapSet.new(),
          [],
          add_group(current, indent, item, records)
        )

      [{_, _, "#" <> _} | tail] ->
        groups(tail, indent, item, keys, current, records)

      [{n, spaces, text} = row | tail] ->
        require_row!(n, spaces, text, indent)
        {nested, rest} = children(tail, indent)
        {boundary, nested} = Enum.split_while(Enum.reverse(nested), &trivia?/1)
        nested = Enum.reverse(nested)

        names =
          case assignments(text) do
            {:ok, pairs} -> Enum.map(pairs, &elem(&1, 0))
            :spaced -> Error.syntax!(n, @equals_hint)
            :no -> [elem(key_line(text, n), 0)]
          end

        names_set = MapSet.new(names)

        {keys, current, records} =
          if MapSet.disjoint?(keys, names_set) do
            {MapSet.union(keys, names_set), current, records}
          else
            {names_set, [], add_group(current, indent, item, records)}
          end

        groups(
          Enum.reverse(boundary) ++ rest,
          indent,
          item,
          keys,
          Enum.reverse([row | nested]) ++ current,
          records
        )
    end
  end

  defp add_group([], _, _, records), do: records

  defp add_group(rows, indent, item, records) do
    [%Object{entries: object(Enum.reverse(rows), indent, item, [], true)} | records]
  end

  defp table([{line, _, heading} | rest], indent, item) do
    keys = cells(heading, 2) |> Enum.map(&cell_key(&1, line))

    if length(keys) != MapSet.size(MapSet.new(keys)),
      do: Error.syntax!(line, "duplicate table column")

    nested? = Enum.any?(rest, fn {_, spaces, _} = row -> spaces > indent and not trivia?(row) end)
    table_rows(rest, indent, item, keys, nested?, [])
  end

  defp table_rows(rows, indent, item, keys, nested?, records) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] ->
        Enum.reverse(records)

      [{line, spaces, text} | tail] ->
        require_row!(line, spaces, text, indent)
        {nested, rest} = children(tail, indent)
        tokens = cells(text, if(nested?, do: 1, else: 2))

        if length(tokens) > length(keys) or (not nested? and length(tokens) != length(keys)),
          do: Error.syntax!(line, "incorrect number of cells")

        pairs =
          Enum.zip_with(keys, tokens, fn key, token ->
            {key, inline(token, Schema.property(item, key), line)}
          end)

        entries =
          case Enum.drop_while(nested, &trivia?/1) do
            [] ->
              pairs

            [{_, child_indent, _} | _] = rows ->
              object(rows, child_indent, item, Enum.reverse(pairs), true)
          end

        table_rows(rest, indent, item, keys, nested?, [%Object{entries: entries} | records])
    end
  end

  defp cell_key(text, line) do
    case quoted(text) do
      {:ok, value} ->
        value

      :error ->
        Error.syntax!(line, "invalid quoted table key")

      :bare ->
        if String.contains?(text, "="), do: Error.syntax!(line, "quote object keys containing =")
        text
    end
  end

  defp require_row!(line, spaces, text, indent) do
    check_tab!(text, line)
    if spaces != indent, do: Error.syntax!(line, "unexpected indentation")
    if marker?(text), do: Error.syntax!(line, "mixed marked and unmarked list")
  end

  defp cells("", _), do: []

  defp cells(text, width) do
    length = cell_boundary(text, width)
    <<token::binary-size(length), rest::binary>> = text
    [token | cells(String.trim_leading(rest, " "), width)]
  end

  defp cell_boundary(text, width) do
    quoted_end =
      case Regex.run(~r/\A#{@quoted}/u, text) do
        [value] -> byte_size(value)
        _ -> nil
      end

    boundary = quoted_end || Bracketed.boundary(text)

    if boundary &&
         (boundary == byte_size(text) or
            String.starts_with?(
              binary_part(text, boundary, byte_size(text) - boundary),
              String.duplicate(" ", width)
            )) do
      boundary
    else
      minimum = String.duplicate(" ", width)

      case :binary.match(text, minimum) do
        {index, _} -> index
        :nomatch -> byte_size(text)
      end
    end
  end

  defp array(rows, indent, schema, marked) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] ->
        []

      [{n, spaces, text} | tail] ->
        check_tab!(text, n)
        if spaces != indent, do: Error.syntax!(n, "unexpected indentation")
        if marker?(text) != marked, do: Error.syntax!(n, "mixed marked and unmarked list")
        {nested, rest} = children(tail, indent)

        value =
          cond do
            text == "-" ->
              member(nil, nested, schema, n)

            marked ->
              token = String.replace_prefix(text, "- ", "")

              cond do
                Schema.get(schema, "x-tacit-schema-syntax") == "subschema" and
                  not literal?(token, schema) and not bracket?(token) ->
                  case schema_head(token, schema, n) do
                    %Object{entries: entries} ->
                      case Enum.drop_while(nested, &trivia?/1) do
                        [] ->
                          %Object{entries: entries}

                        [{_, child_indent, _} | _] = rows ->
                          %Object{
                            entries:
                              object(rows, child_indent, schema, Enum.reverse(entries), true)
                          }
                      end

                    nil ->
                      [prefix | _] = cells(token, 1)
                      {key, _} = key_line(prefix, n)

                      if Schema.get(Schema.get(schema, "properties"), key, :absent) == :absent and
                           assignments(token) == :no,
                         do: Error.syntax!(n, "unknown schema keyword")

                      %Object{
                        entries:
                          object([{n, indent + 2, token} | nested], indent + 2, schema, [], true)
                      }
                  end

                Schema.allows?(schema, "object") and not Schema.allows?(schema, "string") and
                  not literal?(token, schema) and not bracket?(token) ->
                  %Object{
                    entries:
                      object([{n, indent + 2, token} | nested], indent + 2, schema, [], true)
                  }

                true ->
                  member(token, nested, schema, n)
              end

            true ->
              member(text, nested, schema, n)
          end

        [value | array(rest, indent, schema, marked)]
    end
  end
end
