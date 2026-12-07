defmodule Tacit.Typer do
  @moduledoc false

  alias Tacit.{Chars, Error, FormatComments, JSON, Lexer, Number, Object, Parser, Schema}
  alias Tacit.Lexer.Line
  alias Tacit.Parser.{Bracketed, Node}

  import Tacit.Parser,
    only: [
      assignments: 1,
      bracket?: 1,
      cells: 2,
      check_tab!: 3,
      positional_comma_mode?: 1,
      inline_list: 2,
      inline_list: 3,
      key_line: 2,
      marker?: 1,
      quoted: 1,
      require_row!: 2,
      trivia?: 1
    ]

  @equals_hint "remove the spaces around `=` or use `: `"

  def decode!(%Parser.Document{control: nil, nodes: lines}, schema),
    do: decode_nodes(lines, schema)

  def decode!(%Parser.Document{control: control, nodes: lines}, schema) do
    diagnostic =
      try do
        decode_nodes(lines, schema)
        control
      rescue
        error in Error ->
          cond do
            error.line == control.line and error.column == control.column and
                String.starts_with?(error.detail, "control character U+") ->
              error

            error.detail == "Tab is not allowed here. Use a space." and
                {error.line, error.column} < {control.line, control.column} ->
              error

            true ->
              control
          end
      end

    raise diagnostic
  end

  defp decode_nodes(lines, schema) do
    Schema.positional_fields(schema)

    lines =
      lines |> Enum.drop_while(&trivia?/1) |> drop_header(schema) |> Enum.drop_while(&trivia?/1)

    case lines |> Enum.reverse() |> Enum.drop_while(&trivia?/1) |> Enum.reverse() do
      [] ->
        empty(schema, 1)

      [%Node{line: %Line{number: n, indent: indent, text: text} = source, children: []}] = single ->
        Parser.check_tabs!(source)

        cond do
          Schema.only?(schema, "array") and Schema.only?(Schema.item(schema), "array") and
              length(cells(text, 2)) > 1 ->
            unmarked_array(single, indent, Schema.item(schema))

          source.physical != nil and not Schema.container?(schema) ->
            block(single, schema)

          bracket?(text) or not Schema.container?(schema) or scalar_root?(text, schema) ->
            inline(text, schema, n, indent + 1)

          true ->
            block(single, schema)
        end

      [%Node{line: %Line{number: line, text: text}} | _] = content ->
        if bracket?(text) and Schema.container?(schema) and json_block?(content),
          do:
            Error.syntax!(
              line,
              "JSON input is not supported; convert with `tacit encode SCHEMA data.json`"
            )

        if bracket?(text) and Schema.container?(schema) and is_nil(Bracketed.boundary(text)),
          do: Error.syntax!(line, "invalid or unclosed multiline container")

        if not Schema.container?(schema) and not Schema.allows?(schema, "string"),
          do: Error.syntax!(line, "block is not a valid " <> Enum.join(Schema.types(schema), "|"))

        block(content, schema)
    end
  end

  defp drop_header(
         [%Node{line: %Line{number: n, indent: 0, text: text}, children: nested} | rest] = lines,
         schema
       ) do
    if Lexer.header?(text) and not Schema.header_is_data?(schema) and
         Schema.profile_selection?(schema) do
      [_, token] = String.split(text, " ", parts: 2)
      token = String.trim_leading(token, " ")
      reference = if String.starts_with?(token, "\""), do: Tacit.JSON.decode!(token), else: token
      Schema.assert_profile_selection!(schema, reference)
    end

    if Lexer.header?(text) and
         not Schema.header_is_data?(schema) do
      check_tab!(text, n, 0)
      FormatComments.anchor(schema, n, :header)
      nested ++ rest
    else
      lines
    end
  end

  defp drop_header(lines, _), do: lines

  defp scalar_root?(text, schema) do
    match?({:ok, _}, quoted(text)) or Number.token?(text) or text in ~w(true false null) or
      (Schema.allows?(schema, "boolean") and not Schema.allows?(schema, "string") and
         text in ~w(yes no on off))
  end

  defp json_block?(nodes) do
    lines = Parser.lines(nodes)

    source =
      Enum.map_join(lines, "\n", fn %Line{indent: spaces, text: text} ->
        String.duplicate(" ", spaces) <> text
      end)

    if json_document?(source) do
      Enum.each(lines, fn %Line{number: line, indent: indent, text: text} ->
        check_tab!(text, line, indent)
      end)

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

  defp inline(text, schema, line, column \\ nil) do
    FormatComments.anchor(schema, line)

    if bracket?(text) and Schema.container?(schema) do
      normalized = String.replace(text, "\n", " ")
      if text != normalized, do: FormatComments.multiline(schema, line)
      type_tree(Bracketed.parse!(text, line, column), schema, line)
    else
      scalar(text, schema, line)
    end
  end

  defp type_tree({:arguments, arguments}, schema, line) do
    fields = Schema.positional_fields(schema)

    {entries, _, _} =
      Enum.reduce(arguments, {[], fields || [], MapSet.new()}, fn {name, value},
                                                                  {entries, fields_left, seen} ->
        {key, next_fields} =
          case {name, fields_left} do
            {nil, [field | rest]} ->
              {field, rest}

            {nil, []} ->
              Error.syntax!(
                line,
                if(fields,
                  do: "too many positional arguments",
                  else: "positional arguments require x-tacit-positional"
                )
              )

            {key, _} ->
              {key, fields_left}
          end

        if MapSet.member?(seen, key),
          do: Error.syntax!(line, "duplicate argument " <> JSON.encode!(key))

        {[{key, value} | entries], next_fields, MapSet.put(seen, key)}
      end)

    type_tree({:map, Enum.reverse(entries)}, schema, line)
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

  defp scalar(text, schema, line) do
    if String.contains?(text, "\n"), do: Error.syntax!(line, "value and indented block")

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
        Error.syntax!(line, "missing value")
    end
  end

  defp block([%Node{line: %Line{number: n, indent: indent, text: text}} | _] = rows, schema) do
    if Schema.container?(schema) or not Schema.allows?(schema, "string"),
      do: check_tab!(text, n, indent)

    cond do
      Schema.allows?(schema, "array") and
          (marker?(text) or not Schema.allows?(schema, "object")) ->
        item = Schema.item(schema)

        if marker?(text),
          do: array(rows, indent, item, true),
          else: unmarked_array(rows, indent, item)

      Schema.allows?(schema, "object") ->
        %Object{entries: object(rows, indent, schema, [])}

      Schema.allows?(schema, "string") ->
        text_block(rows, indent, schema)

      true ->
        Error.type!(n, "block is not a valid " <> Enum.join(Schema.types(schema), "|"))
    end
  end

  defp text_block(rows, indent, schema) do
    rows
    |> Parser.lines()
    |> Enum.flat_map(&(&1.physical || [&1]))
    |> Enum.reverse()
    |> Enum.drop_while(&trivia?/1)
    |> Enum.reverse()
    |> Enum.flat_map(fn
      %Line{text: ""} ->
        [""]

      %Line{indent: spaces, text: "#" <> _} when spaces < indent ->
        []

      %Line{number: number, indent: spaces} when spaces < indent ->
        Error.syntax!(number, "text block dedented")

      %Line{indent: spaces, text: text, number: line} = source ->
        FormatComments.anchor(schema, line)

        if source.inline_comment != nil or String.starts_with?(text, "#"),
          do: FormatComments.literal(schema, line)

        content = String.duplicate(" ", spaces) <> (source.literal_text || text)
        if error = Lexer.first_line_control(content, line, true), do: raise(error)
        [String.duplicate(" ", spaces - indent) <> (source.literal_text || text)]
    end)
    |> Enum.join("\n")
  end

  defp object(rows, indent, schema, result, record \\ false) do
    seen = MapSet.new(result, &elem(&1, 0))
    {entries, _} = object(rows, indent, schema, result, record, seen)
    Enum.reverse(entries)
  end

  defp object(rows, indent, schema, result, record, seen) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] ->
        {result, seen}

      [
        %Node{line: %Line{number: n, indent: spaces, text: text} = source, children: nested}
        | rest
      ] ->
        Parser.check_tabs!(source)
        if spaces != indent, do: Error.syntax!(n, "unexpected indentation")
        if marker?(text), do: Error.syntax!(n, "list item in object")

        {pairs, continuation} =
          case assignments(text) do
            {:ok, pairs} ->
              decoded =
                Enum.map(pairs, fn {key, token} ->
                  {key, assignment_value(token, Schema.property(schema, key), n)}
                end)

              case Enum.drop_while(nested, &trivia?/1) do
                [] ->
                  {decoded, []}

                rows when record ->
                  {decoded, rows}

                _ ->
                  Error.syntax!(n, "value and indented block")
              end

            :spaced ->
              Error.syntax!(n, @equals_hint)

            :no ->
              {key, token} = key_line(text, n)

              if token && bracket?(token) && is_nil(Bracketed.boundary(token)) do
                case nested ++ rest do
                  [%Node{line: %Line{number: number, indent: spaces, text: "\t" <> _ = next}} | _] ->
                    check_tab!(next, number, spaces)

                  _ ->
                    :ok
                end
              end

              if entries = record_pairs(text, schema, key, token, n) do
                continuation = Enum.drop_while(nested, &trivia?/1)

                if continuation != [] and not record,
                  do: Error.syntax!(n, "value and indented block")

                {entries, continuation}
              else
                property = Schema.property(schema, key)

                if is_nil(token) and source.inline_comment != nil and
                     not Schema.container?(property) and Enum.all?(nested, &trivia?/1) do
                  hint =
                    if Schema.allows?(property, "string"),
                      do: "value starts a comment; quote it",
                      else: "missing value; # starts a comment"

                  Error.syntax!(n, hint)
                end

                {[{key, member(token, nested, property, n, spaces)}], []}
              end
          end

        {result, seen} =
          Enum.reduce(pairs, {result, seen}, fn {key, _} = pair, {acc, keys} ->
            if MapSet.member?(keys, key), do: Error.syntax!(n, "duplicate key")
            {[pair | acc], MapSet.put(keys, key)}
          end)

        case continuation do
          [] ->
            object(rest, indent, schema, result, record, seen)

          [%Node{line: %Line{indent: child_indent}} | _] ->
            {entries, keys} = object(continuation, child_indent, schema, result, false, seen)
            object(rest, indent, schema, entries, record, keys)
        end
    end
  end

  defp record_pairs(text, schema, key, token, line) do
    property = Schema.property(schema, key)

    if not is_nil(token) and Schema.declared_property?(schema, key) and
         not Schema.allows?(property, "string") and not Schema.container?(property) and
         not String.starts_with?(text, "\"") and not Lexer.table_header?(text) and
         length(cells(text, 1)) >= 4 do
      entries = bare_pairs(text, schema, line)

      if Enum.all?(entries, fn {name, _} -> Schema.declared_property?(schema, name) end),
        do: entries
    end
  end

  defp member(token, rows, schema, n, indent \\ 0)

  defp member(nil, rows, schema, n, indent) do
    Schema.positional_fields(schema)
    FormatComments.anchor(schema, n)

    literal = Schema.allows?(schema, "string") and not Schema.container?(schema)

    case Enum.drop_while(rows, fn %Node{line: line} ->
           trivia?(line) and (not literal or line.text == "" or line.indent <= indent)
         end) do
      [] ->
        empty(schema, n)

      content ->
        if not literal and not Schema.container?(schema),
          do: Error.syntax!(n, "block is not a valid " <> Enum.join(Schema.types(schema), "|"))

        block(content, schema)
    end
  end

  defp member(text, rows, schema, n, _indent) do
    positions = Schema.positional_fields(schema)
    FormatComments.anchor(schema, n)
    nested = Enum.drop_while(rows, &trivia?/1)

    result =
      cond do
        bracket?(text) or literal?(text, schema) ->
          inline(text, schema, n)

        Schema.syntax(schema) == "type" and schema_types(cells(text, 1)) ->
          schema_types(cells(text, 1))

        Schema.syntax(schema) == "enum" ->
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
              if Schema.syntax(schema) == "subschema" do
                schema_head(text, schema, n) || positional_or_inline(text, schema, n, positions)
              else
                positional_or_inline(text, schema, n, positions)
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

      {%Object{entries: entries}, [%Node{line: %Line{indent: indent}} | _] = rows} ->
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

  @schema_types Tacit.GeneratedSyntax.schema_types()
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

    named = Lexer.assignment_offset(text)

    {prefix, pairs} =
      case named do
        index when is_integer(index) ->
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
            String.contains?(prefix, ["#", "/", ":"]) ->
          {"$ref", prefix}

        pairs != [] and match?([_], words) ->
          Error.syntax!(n, JSON.encode!(prefix) <> " is not a JSON Schema type")

        true ->
          nil
      end

    if head do
      %Object{entries: [head | decode_pairs(pairs, schema, n, elem(head, 0))]}
    end
  end

  defp marked_schema_head(text, schema, line) do
    [prefix | _] = String.split(text, " ", parts: 2)

    if assignments(text) == :no and not String.starts_with?(prefix, <<34>>) and
         not String.ends_with?(prefix, ":") and
         (prefix in @schema_types or String.contains?(prefix, ["#", "/", ":"])) do
      schema_head(text, schema, line) || Error.syntax!(line, "invalid marked subschema shorthand")
    end
  end

  defp assignment_value(token, schema, line) do
    if Schema.syntax(schema) == "subschema" and not String.starts_with?(token, <<34>>) and
         not bracket?(token) do
      cond do
        token in @schema_types and not literal?(token, schema) ->
          %Object{entries: [{"type", token}]}

        String.contains?(token, ["#", "/", ":"]) ->
          %Object{entries: [{"$ref", token}]}

        true ->
          inline(token, schema, line)
      end
    else
      inline(token, schema, line)
    end
  end

  defp decode_pairs(pairs, schema, n, head_key \\ nil) do
    keys = MapSet.new(pairs, &elem(&1, 0))
    if MapSet.member?(keys, head_key), do: Error.syntax!(n, "duplicate schema keyword")
    if length(pairs) != MapSet.size(keys), do: Error.syntax!(n, "duplicate key")

    Enum.map(pairs, fn {key, token} ->
      property = Schema.property(schema, key)

      result =
        if Schema.syntax(property) == "subschema" and
             not literal?(token, property) do
          schema_head(token, property, n) || inline(token, property, n)
        else
          inline(token, property, n)
        end

      {key, result}
    end)
  end

  defp positional_or_inline(text, schema, n, positions) do
    [first | _] = cells(text, 1)
    keys = positions

    cond do
      keys && not Schema.declared_property?(schema, Parser.bare_key(first)) ->
        %Object{entries: positional(text, keys, schema, n)}

      String.contains?(text, " ") ->
        %Object{entries: bare_pairs(text, schema, n)}

      true ->
        inline(text, schema, n)
    end
  end

  defp positional(text, keys, schema, n) do
    comma? = positional_comma_mode?(text)

    {positions, named} =
      if comma? do
        tokens = inline_list(text, n, true)

        if Enum.any?(tokens, fn token ->
             not String.starts_with?(token, "\"") and String.contains?(token, "=")
           end) do
          Error.syntax!(n, "comma positional values cannot use named assignments")
        end

        {tokens, nil}
      else
        {tokens, named} = Parser.positional_tokens(text)

        if Enum.any?(tokens, fn token ->
             String.starts_with?(token, ["[", "{", "("]) or
               (not String.starts_with?(token, <<34>>) and String.contains?(token, "="))
           end) do
          Error.syntax!(n, "invalid bare positional value")
        end

        {tokens, named}
      end

    if positions == [] or length(positions) > length(keys),
      do: Error.syntax!(n, "invalid number of positional values")

    pairs =
      if named do
        case assignments(named) do
          {:ok, pairs} -> pairs
          _ -> Error.syntax!(n, "positional value after a named value")
        end
      else
        []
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

              if Chars.any?(key, &Chars.space_or_bom?/1),
                do: Error.syntax!(n, "invalid inline map pair")

              Parser.bare_key(key)
          end

        if not String.starts_with?(token, "\"") and String.contains?(token, "="),
          do: Error.syntax!(n, "quote values containing = in an inline map")

        if Schema.syntax(schema) == "subschema" and
             Schema.get(Schema.get(schema, "properties"), key, :absent) == :absent,
           do: Error.syntax!(n, "unknown schema keyword")

        {key, token}
      end)

    decode_pairs(pairs, schema, n)
  end

  defp unmarked_array([%Node{line: %Line{text: first}} | _] = rows, indent, item) do
    scalar_lines =
      not Schema.container?(item) or
        (Schema.only?(item, "array") and not Schema.container?(Schema.item(item)))

    rows =
      if scalar_lines do
        Enum.flat_map(rows, fn
          %Node{line: %Line{physical: lines}, children: []} when is_list(lines) ->
            Enum.map(lines, &%Node{line: &1})

          row ->
            [row]
        end)
      else
        rows
      end

    cond do
      Schema.only?(item, "object") and Lexer.table_header?(first) ->
        table(rows, indent, item)

      Schema.only?(item, "object") ->
        rows
        |> Parser.records(indent, fn text, line ->
          {key, token} = key_line(text, line)

          case record_pairs(text, item, key, token, line) do
            nil -> [key]
            pairs -> Enum.map(pairs, &elem(&1, 0))
          end
        end)
        |> Enum.with_index()
        |> Enum.map(fn {record, index} ->
          row = Schema.data_child(item, index)
          first = Enum.find(record, &(not trivia?(&1)))
          FormatComments.anchor(row, first.line.number)
          %Object{entries: object(record, indent, row, [], true)}
        end)

      Schema.only?(item, "array") ->
        rows
        |> Parser.lines()
        |> Enum.reject(&trivia?/1)
        |> Enum.with_index()
        |> Enum.map(fn {%Line{number: line, text: text} = row, index} ->
          require_row!(row, indent)
          row_schema = Schema.data_child(item, index)
          FormatComments.anchor(row_schema, line)
          Enum.map(cells(text, 2), &inline(&1, Schema.item(row_schema), line))
        end)

      not Schema.container?(item) and not Schema.allows?(item, "string") ->
        rows
        |> Parser.lines()
        |> Enum.reject(&trivia?/1)
        |> Enum.flat_map(fn %Line{number: line, text: text} = row ->
          require_row!(row, indent)
          tokens = if bracket?(text), do: [text], else: cells(text, 1)
          Enum.map(tokens, &{&1, line})
        end)
        |> Enum.with_index()
        |> Enum.map(fn {{token, line}, index} ->
          inline(token, Schema.data_child(item, index), line)
        end)

      true ->
        array(rows, indent, item, false)
    end
  end

  defp table(
         [%Node{line: %Line{number: line, text: heading}, children: nested} | rest],
         indent,
         item
       ) do
    FormatComments.anchor(item, line, :table_header)
    keys = cells(heading, 2) |> Enum.map(&cell_key(&1, line))

    if length(keys) != MapSet.size(MapSet.new(keys)),
      do: Error.syntax!(line, "duplicate table column")

    rows = nested ++ rest
    nested? = Enum.any?(Parser.lines(rows), &(&1.indent > indent and not trivia?(&1)))
    table_rows(rows, indent, item, keys, nested?, [], 0)
  end

  defp table_rows(rows, indent, item, keys, nested?, records, index) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] ->
        Enum.reverse(records)

      [%Node{line: %Line{number: line, text: text} = row, children: nested} | rest] ->
        require_row!(row, indent)
        tokens = cells(text, if(nested?, do: 1, else: 2))

        if length(tokens) > length(keys) or (not nested? and length(tokens) != length(keys)),
          do: Error.syntax!(line, "incorrect number of cells")

        row_schema = Schema.data_child(item, index)
        FormatComments.anchor(row_schema, line)

        pairs =
          Enum.zip_with(keys, tokens, fn key, token ->
            {key, inline(token, Schema.property(row_schema, key), line)}
          end)

        entries =
          case Enum.drop_while(nested, &trivia?/1) do
            [] ->
              pairs

            [%Node{line: %Line{indent: child_indent}} | _] = rows ->
              object(rows, child_indent, row_schema, Enum.reverse(pairs), true)
          end

        table_rows(
          rest,
          indent,
          item,
          keys,
          nested?,
          [%Object{entries: entries} | records],
          index + 1
        )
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

  defp array(rows, indent, item, marked, index \\ 0) do
    case Enum.drop_while(rows, &trivia?/1) do
      [] ->
        []

      [%Node{line: %Line{number: n, indent: spaces, text: text} = line, children: nested} | rest] ->
        Parser.check_tabs!(line)
        if spaces != indent, do: Error.syntax!(n, "unexpected indentation")
        if marker?(text) != marked, do: Error.syntax!(n, "mixed marked and unmarked list")

        schema = Schema.data_child(item, index)

        if not marked and not Schema.container?(schema) do
          case Enum.find(nested, &(not trivia?(&1))) do
            nil -> :ok
            child -> Error.syntax!(child.line.number, "unexpected indentation")
          end
        end

        FormatComments.anchor(schema, n)

        value =
          cond do
            text == "-" ->
              member(nil, nested, schema, n, spaces)

            marked ->
              token = text |> String.replace_prefix("- ", "") |> String.trim_leading(" ")

              cond do
                Schema.syntax(schema) == "subschema" and
                  not literal?(token, schema) and not bracket?(token) ->
                  case marked_schema_head(token, schema, n) do
                    %Object{entries: entries} ->
                      case Enum.drop_while(nested, &trivia?/1) do
                        [] ->
                          %Object{entries: entries}

                        [%Node{line: %Line{indent: child_indent}} | _] = rows ->
                          %Object{
                            entries:
                              object(rows, child_indent, schema, Enum.reverse(entries), true)
                          }
                      end

                    nil ->
                      if assignments(token) == :no do
                        {key, value} = key_line(token, n)

                        if is_nil(value) and not Schema.declared_property?(schema, key),
                          do: Error.syntax!(n, "unknown schema keyword")
                      end

                      %Object{
                        entries:
                          object(
                            Parser.marked_record(line, token, nested),
                            indent + 2,
                            schema,
                            [],
                            true
                          )
                      }
                  end

                Schema.allows?(schema, "object") and not Schema.allows?(schema, "string") and
                  not literal?(token, schema) and not bracket?(token) ->
                  %Object{
                    entries:
                      object(
                        Parser.marked_record(line, token, nested),
                        indent + 2,
                        schema,
                        [],
                        true
                      )
                  }

                true ->
                  if Enum.any?(nested, &(not trivia?(&1))),
                    do: Error.syntax!(n, "value and indented block")

                  inline(token, schema, n)
              end

            true ->
              member(text, nested, schema, n)
          end

        [value | array(rest, indent, item, marked, index + 1)]
    end
  end
end
