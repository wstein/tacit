defmodule Tacit.Formatter do
  @moduledoc false
  alias Tacit.{
    Chars,
    DisplayWidth,
    FormatComments,
    FormatConfig,
    JSON,
    Lexer,
    Number,
    Object,
    Parser,
    Render,
    Schema,
    Writer
  }

  def encode!(value, schema, options) do
    options = schema |> FormatConfig.resolve!(options) |> resolve_paths(value)
    Writer.encode!(value, schema, Keyword.put(options, :formatter, &layout_feature/2))
  end

  defp layout_feature(:validate_local, [schema, options]) do
    if options[:schema_format] == true and options[:path] != nil,
      do: FormatConfig.validate_local!(Schema.local_format_nodes(schema), options[:path])
  end

  defp layout_feature(:member, [value, schema, indent, head, options]),
    do:
      schema_shorthand(value, schema, indent, head, options) ||
        positional_lines(value, schema, indent, head, options)

  defp layout_feature(:wrap, [words, item, indent, options]) do
    if options[:list_width] != nil and not commented_children?(options) and
         not Schema.allows?(item, "string") and not Schema.container?(item) and
         Enum.all?(words, &Render.simple_word?/1),
       do: wrap_words(words, indent, options[:list_width])
  end

  defp layout_feature(:pack_fields, [fields, indent, options]),
    do: pack_fields(fields, indent, options)

  defp layout_feature(:notes, [schema, indent, options]), do: notes(schema, indent, options)

  defp layout_feature(:member_block, [name, lines, indent, options]),
    do: member_block(name, lines, indent, options)

  defp layout_feature(:marked_ref, [value, schema, indent, options]),
    do: marked_schema_ref(value, schema, indent, options)

  defp layout_feature(:explicit_empty, [options]), do: explicit_empty?(options)

  defp layout_feature(:brackets, [value, schema, options, head]),
    do: bracketed(value, schema, options, head)

  defp layout_feature(:inline_enabled, [flag, options]), do: inline_enabled?(options, flag)
  defp layout_feature(:fits, [text, options]), do: fits?(text, options)
  defp layout_feature(:list_fits, [text, options]), do: list_fits?(text, options)
  defp layout_feature(:layout, [options]), do: layout(options)
  defp layout_feature(:descend, [options, segment]), do: descend(options, segment)

  defp layout_feature(:table_rows, [value, schema, indent, options]),
    do: table_rows(value, schema, indent, options)

  defp layout_feature(:bare_schema_key, [options]), do: options[:compact] == true

  defp layout_feature(:inline_map_allowed, [options]),
    do:
      options[:packing] != :records or layout(options) == "inline" or
        options[:inline_maps] == true

  defp layout_feature(:explicit_assignments, [options]),
    do:
      options[:assignment_separator] == :equals or
        (options[:compact] == true and options[:configured] != true)

  defp layout_feature(:record_options, [options, index, grouped?]) do
    options = Keyword.put(options, :record, true)
    if grouped? and index > 0, do: Keyword.put(options, :comments, false), else: options
  end

  defp layout_feature(:record_lines, [[first | rest] = lines]) do
    if Tacit.Parser.packed_assignment?(String.trim_leading(first, " ")),
      do: [first | Enum.map(rest, &if(&1 == "", do: "", else: "  " <> &1))],
      else: lines
  end

  defp notes(schema, indent, options) do
    if options[:comments] do
      ["title", "description"]
      |> Enum.flat_map(fn key ->
        case Schema.get(schema, key) do
          text when is_binary(text) ->
            text
            |> String.replace("\r\n", "\n")
            |> String.replace("\r", "\n")
            |> String.trim()
            |> comment_lines(indent)

          _ ->
            []
        end
      end)
    else
      []
    end
  end

  defp comment_lines("", _), do: []

  defp comment_lines(text, indent) do
    text
    |> String.split("\n")
    |> Enum.map(fn line ->
      case String.trim_trailing(line) do
        "" -> Render.pad(indent, "#")
        content -> Render.pad(indent, "# " <> content)
      end
    end)
  end

  @schema_types Tacit.GeneratedSyntax.schema_types()
  defp type_words(value) when is_list(value) do
    if length(value) > 1 and Enum.all?(value, &(&1 in @schema_types)) do
      Enum.map_join(value, " ", &if(&1 == "null", do: JSON.encode!(&1), else: &1))
    end
  end

  defp type_words(_), do: nil

  defp enum_words([_ | _] = values) do
    if Enum.all?(values, &Render.scalar?/1) do
      untyped = Schema.root(nil)
      Enum.map_join(values, " ", &Render.map_token(&1, untyped, []))
    end
  end

  defp enum_words(_), do: nil

  defp schema_shorthand(value, schema, indent, head, options) do
    if options[:compact] == true and layout(options) != "block" and
         not commented_children?(options) do
      case {schema_syntax(schema), value} do
        {"subschema", %Object{entries: [{"type", type} | rest]}} ->
          words = if type in @schema_types, do: type, else: type_words(type)

          if (words && notes(Schema.property(schema, "type"), 0, options) == []) and
               layout(descend(options, "type")) != "block" and
               not commented_children?(descend(options, "type")) and fits?(head <> words, options) do
            suffix =
              if options[:schema_keyword_packing] == :inline,
                do: schema_keyword_assignments(rest, schema, options)

            if suffix && fits?(head <> words <> suffix, options),
              do: [head <> words <> suffix],
              else: [head <> words | Writer.write_fields(rest, schema, indent + 2, options)]
          end

        {"subschema", %Object{entries: [{"enum", values} | rest]}} ->
          words = enum_words(values)

          if (words && notes(Schema.property(schema, "enum"), 0, options) == []) and
               layout(descend(options, "enum")) != "block" and
               not commented_children?(descend(options, "enum")) and
               fits?(head <> "enum " <> words, options),
             do: [
               head <> "enum " <> words | Writer.write_fields(rest, schema, indent + 2, options)
             ]

        {"enum", list} ->
          words = enum_words(list)
          if words && fits?(head <> words, options), do: [head <> words]

        {"type", list} ->
          words = type_words(list)
          if words && fits?(head <> words, options), do: [head <> words]

        _ ->
          nil
      end
    end
  end

  defp schema_keyword_assignments(pairs, schema, options) do
    if Enum.all?(pairs, fn {key, value} ->
         key != "type" and Render.bare_assignment_key?(key) and Render.scalar?(value) and
           notes(Schema.property(schema, key), 0, options) == []
       end) do
      Enum.map_join(pairs, fn {key, value} ->
        " " <> key <> "=" <> Render.map_token(value, Schema.property(schema, key), options)
      end)
    end
  end

  defp marked_schema_ref(%Object{entries: [{"$ref", ref}]}, schema, indent, options)
       when is_binary(ref) do
    line = Render.pad(indent, "- " <> ref)

    if options[:compact] == true and schema_syntax(schema) == "subschema" and
         layout(options) != "block" and not commented_children?(options) and
         Render.simple_word?(ref) and
         String.contains?(ref, ["#", "/", ":"]) and not String.ends_with?(ref, ":") and
         not String.contains?(ref, "=") and
         notes(Schema.property(schema, "$ref"), 0, options) == [] and
         fits?(line, options),
       do: line
  end

  defp marked_schema_ref(_, _, _, _), do: nil

  defp positional_lines(%Object{entries: entries} = value, schema, indent, head, options) do
    fields = positional_prefix(value, schema, options)

    if fields do
      {pairs, rest} = Enum.split(entries, length(fields))

      tokens =
        Enum.with_index(pairs, fn {key, value}, index ->
          field = Schema.property(schema, key)
          plain = Render.scalar(value, field, options, :value)

          collision =
            index == 0 and
              Schema.declared_property?(schema, String.replace_suffix(plain, ":", ""))

          space = positional_token(value, plain, :space, collision)
          comma_collision = index == 0 and positional_key_collision?(plain <> ",", schema)
          comma = positional_token(value, plain, :comma, collision or comma_collision)
          {space, comma, value}
        end)

      comma = Enum.map_join(tokens, ", ", &elem(&1, 1))
      space = Enum.map_join(tokens, " ", &elem(&1, 0))

      auto_comma =
        Enum.any?(tokens, fn {plain, comma, value} ->
          is_binary(value) and String.contains?(value, " ") and comma == value and plain != value
        end) and
          not Enum.any?(tokens, fn {_, _, value} ->
            is_binary(value) and String.contains?(value, ", ")
          end)

      separator =
        local_positional(schema, "positionalSeparator", options, options[:positional_separator])

      use_comma = separator in [:comma, "comma"] or (separator in [:auto, "auto"] and auto_comma)
      text = if use_comma and fits?(head <> comma, options), do: comma, else: space

      if not positional_key_collision?(text, schema) and fits?(head <> text, options) do
        [head <> text | Writer.write_fields(rest, schema, indent + 2, options)]
      end
    end
  end

  defp positional_lines(_, _, _, _, _), do: nil

  defp positional_key_collision?(text, schema) do
    first = text |> String.split(" ", parts: 2) |> hd() |> String.replace_suffix(":", "")
    Schema.declared_property?(schema, first)
  end

  defp positional_token(value, token, mode, collision) when is_binary(value) do
    quote? =
      collision or String.contains?(token, "=") or Render.bracket_start_at_boundary?(token) or
        String.starts_with?(token, ",") or String.ends_with?(token, ",") or
        (mode == :space and String.contains?(token, " ")) or
        (mode == :comma and String.contains?(token, [", ", "\""]))

    if token == value and quote?, do: JSON.encode!(value), else: token
  end

  defp positional_token(_, token, _, _), do: token

  defp positional_prefix(%Object{entries: entries}, schema, options) do
    local = local_positional(schema, "positional", options, options[:positional_default])
    enabled = Keyword.get(options, :positional, layout(options) == "positional" or local == true)

    with true <- enabled and layout(options) not in ~w(named block),
         [_ | _] = fields <- Schema.positional_fields(schema),
         {prefix, _} <- Enum.split(entries, length(fields)),
         true <- Enum.map(prefix, &elem(&1, 0)) == fields,
         true <-
           Enum.all?(prefix, fn {key, value} ->
             Render.scalar?(value) and notes(Schema.property(schema, key), 0, options) == [] and
               not comment_before?(descend(options, key))
           end) do
      fields
    else
      _ -> nil
    end
  end

  defp local_positional(schema, key, options, fallback) do
    case options[:schema_format] == true && Schema.positional_format(schema, key) do
      {:setting, value} -> value
      _ -> fallback
    end
  end

  defp positional_descendant?(%Object{entries: entries}, schema, options) do
    Enum.any?(entries, fn {key, value} ->
      field = Schema.property(schema, key)
      child = descend(options, key)

      (is_struct(value, Object) and positional_prefix(value, field, child) != nil) or
        positional_descendant?(value, field, child)
    end)
  end

  defp positional_descendant?(values, schema, options) when is_list(values) do
    values
    |> Enum.with_index()
    |> Enum.any?(fn {value, index} ->
      positional_descendant?(value, Schema.item(schema), descend(options, index))
    end)
  end

  defp positional_descendant?(_, _, _), do: false

  defp resolve_paths(options, value) do
    paths = Map.filter(options[:paths], fn {segments, _} -> container_at?(value, segments) end)
    Keyword.put(options, :paths, paths)
  end

  defp container_at?(value, []), do: is_list(value) or is_struct(value, Object)

  defp container_at?(%Object{} = value, [key | rest]),
    do: container_at?(Object.get(value, key, nil), rest)

  defp container_at?(value, [segment | rest]) when is_list(value) do
    case Integer.parse(segment) do
      {index, ""} when index >= 0 ->
        Integer.to_string(index) == segment and container_at?(Enum.at(value, index), rest)

      _ ->
        false
    end
  end

  defp container_at?(_, _), do: false

  defp descend(options, segment) do
    path = Keyword.get(options, :path, [])

    options
    |> Keyword.put(:path, path ++ [to_string(segment)])
    |> Keyword.drop([:record, :block_current])
  end

  defp comment_before?(options) do
    case options[:comment_boundaries] do
      nil -> false
      paths -> MapSet.member?(paths, Keyword.get(options, :path, []))
    end
  end

  defp commented_children?(options) do
    case options[:comment_boundaries] do
      nil ->
        false

      paths ->
        path = Keyword.get(options, :path, [])

        Enum.any?(paths, fn child ->
          length(child) == length(path) + 1 and List.starts_with?(child, path)
        end)
    end
  end

  defp layout(options), do: Map.get(options[:paths], Keyword.get(options, :path, []), "auto")

  defp descendant_layout?(options, compatible) do
    path = Keyword.get(options, :path, [])

    Enum.any?(options[:paths], fn {target, layout} ->
      layout not in compatible and target != path and List.starts_with?(target, path)
    end)
  end

  defp fits?(text, options) do
    is_nil(options[:line_width]) or length(String.codepoints(text)) <= options[:line_width]
  end

  defp pack_fields(fields, indent, options) do
    fields =
      Enum.map(fields, fn {key, child, field, annotations, lines} ->
        token =
          if annotations == [] and Render.render_key(key) == key and Render.scalar?(child) and
               not comment_before?(descend(options, key)),
             do: key <> "=" <> Render.scalar(child, field, options, :assignment)

        {token, lines}
      end)

    pack? =
      (options[:compact] == true or (options[:record] == true and options[:inline_maps] == true)) and
        layout(options) not in ~w(block named positional) and
        (options[:packing] != :records or options[:record] == true)

    if pack? do
      {chunks, pending, _width} =
        Enum.reduce(fields, {[], [], indent}, fn
          {nil, ordinary}, {chunks, pending, _} ->
            {[ordinary, flush_fields(pending, indent) | chunks], [], indent}

          {token, _} = field, {chunks, pending, width} ->
            size = length(String.codepoints(token))
            next_width = width + size + if(pending == [], do: 0, else: 1)

            if (pending != [] and options[:line_width]) && next_width > options[:line_width],
              do: {[flush_fields(pending, indent) | chunks], [field], indent + size},
              else: {chunks, [field | pending], next_width}
        end)

      [flush_fields(pending, indent) | chunks] |> Enum.reverse() |> Enum.concat()
    else
      Enum.flat_map(fields, &elem(&1, 1))
    end
  end

  defp flush_fields([], _), do: []
  defp flush_fields([{_, ordinary}], _), do: ordinary

  defp flush_fields(fields, indent),
    do: [Render.pad(indent, Enum.map_join(Enum.reverse(fields), " ", &elem(&1, 0)))]

  defp member_block(name, [first | rest] = lines, indent, options) do
    first = String.trim_leading(first, " ")
    head = Render.pad(indent, name <> " " <> first)

    if options[:compact] == true and options[:inline_maps] != false and layout(options) != "block" and
         not commented_children?(options) and
         rest != [] and Tacit.Parser.packed_assignment?(first) and fits?(head, options),
       do: [head | rest],
       else: [Render.pad(indent, name) | lines]
  end

  defp nested_brackets?(value, options) do
    options[:nested_brackets] == true and options[:comments] != true and
      (is_list(value) or is_struct(value, Object))
  end

  defp nested_bracket(list, options) when is_list(list) do
    separator = if options[:list_separator] == :comma, do: ", ", else: " "
    "[" <> Enum.map_join(list, separator, &nested_bracket(&1, options)) <> "]"
  end

  defp nested_bracket(%Object{entries: pairs}, options) do
    separator =
      cond do
        options[:key_colon] == :prefer -> ": "
        options[:inline_map_separator] == :space -> " "
        true -> "="
      end

    "{" <>
      Enum.map_join(pairs, " ", fn {key, value} ->
        token = if bracket_word?(key), do: key, else: JSON.encode!(key)
        token <> separator <> nested_bracket(value, options)
      end) <> "}"
  end

  defp nested_bracket(value, _) when is_binary(value) do
    if bracket_word?(value) and not Number.token?(value) and not Render.leading_zero?(value) and
         value not in ~w(true false null),
       do: value,
       else: JSON.encode!(value)
  end

  defp nested_bracket(value, _), do: JSON.encode!(value)

  defp bracket_word?(text) do
    text != "" and
      not Chars.any?(text, &(Chars.space_or_bom?(&1) or Chars.control?(&1) or &1 in ~c([]{}=,:")))
  end

  defp wrap_words(words, indent, width) do
    {lines, pending, _} =
      Enum.reduce(words, {[], [], indent}, fn word, {lines, pending, used} ->
        size = DisplayWidth.measure(word)
        next = used + size + if(pending == [], do: 0, else: 1)

        if pending != [] and next > width,
          do:
            {[Render.pad(indent, Enum.join(Enum.reverse(pending), " ")) | lines], [word],
             indent + size},
          else: {lines, [word | pending], next}
      end)

    Enum.reverse([Render.pad(indent, Enum.join(Enum.reverse(pending), " ")) | lines])
  end

  defp list_fits?(text, options) do
    fits?(text, options) and
      (is_nil(options[:list_width]) or DisplayWidth.measure(text) <= options[:list_width])
  end

  defp nested_table(list, item, indent, options) do
    parts =
      Enum.map(list, fn %Object{entries: entries} ->
        Enum.split_while(entries, fn {key, value} ->
          Render.render_key(key) == key and Render.scalar?(value)
        end)
      end)

    keys =
      parts
      |> Enum.max_by(fn {prefix, _} -> length(prefix) end)
      |> elem(0)
      |> Enum.map(&elem(&1, 0))

    if Writer.valid_heading?(keys) and Enum.any?(parts, fn {_, rest} -> rest != [] end) and
         Enum.all?(parts, fn {prefix, _} ->
           prefix != [] and Enum.map(prefix, &elem(&1, 0)) == Enum.take(keys, length(prefix))
         end) do
      cells =
        Enum.map(parts, fn {prefix, _} -> Writer.table_tokens(prefix, item, options, true) end)

      [heading | rows] = align_rows([keys | cells], indent)

      lines =
        Enum.zip(rows, parts)
        |> Enum.with_index()
        |> Enum.flat_map(fn {{line, {_, rest}}, index} ->
          row_options = descend(options, index)

          row_options =
            if index > 0, do: Keyword.put(row_options, :comments, false), else: row_options

          separator = if index == 0, do: [], else: [""]
          separator ++ [line | Writer.write_fields(rest, item, indent + 2, row_options)]
        end)

      column_notes(keys, item, indent, options) ++ [heading | lines]
    end
  end

  defp column_notes(keys, item, indent, options) do
    if options[:comments] do
      Enum.flat_map(keys, fn key ->
        field = Schema.property(item, key)

        annotations =
          for setting <- ~w(title description),
              text = Schema.get(field, setting),
              is_binary(text),
              text = text |> String.trim() |> String.replace(~r/\s+/u, " "),
              text != "",
              do: text

        if annotations == [],
          do: [],
          else: [Render.pad(indent, "# " <> key <> ": " <> Enum.join(annotations, " - "))]
      end)
    else
      []
    end
  end

  defp align_rows(rows, indent) do
    measured = Enum.map(rows, fn row -> Enum.map(row, &{&1, DisplayWidth.measure(&1)}) end)

    widths =
      Enum.reduce(measured, %{}, fn row, widths ->
        row
        |> Enum.with_index()
        |> Enum.reduce(widths, fn {{_, width}, index}, maxima ->
          Map.update(maxima, index, width, &max(&1, width))
        end)
      end)

    Enum.map(measured, fn row ->
      last = length(row) - 1

      text =
        Enum.with_index(row, fn {token, width}, index ->
          if index == last, do: token, else: token <> String.duplicate(" ", widths[index] - width)
        end)

      Render.pad(indent, Enum.join(text, "  "))
    end)
  end

  defp explicit_empty?(options) do
    Keyword.get(
      options,
      :empty_collections,
      options[:compact] == true or options[:configured] == true
    )
  end

  defp schema_syntax(schema) do
    value = Schema.get(schema, "x-tacit-schema-syntax")
    if value in Tacit.GeneratedSyntax.schema_forms(), do: value
  end

  defp inline_enabled?(options, flag) do
    not commented_children?(options) and
      (layout(options) == "inline" or
         (layout(options) == "auto" and Keyword.get(options, flag, options[:compact]) == true))
  end

  defp table_rows([_ | _] = list, schema, indent, options) do
    item = Schema.item(schema)
    layout = layout(options)

    requested =
      layout in ~w(table nested-table) or
        (layout == "auto" and options[:tables] == true)

    if requested and Schema.only?(schema, "array") and Schema.only?(item, "object") and
         Enum.all?(list, &Writer.nonempty_object?/1) and not row_layout_override?(list, options) do
      rows =
        cond do
          layout != "nested-table" and Writer.flat_table?(list) ->
            flat_table(list, item, indent, options)

          layout != "auto" or options[:markers] != true ->
            nested_table(list, item, indent, options)

          true ->
            nil
        end

      if rows && Enum.all?(rows, &fits?(&1, options)), do: rows
    end
  end

  defp table_rows(_, _, _, _), do: nil

  defp row_layout_override?(list, options) do
    list
    |> Enum.with_index()
    |> Enum.any?(fn {_, index} ->
      row = descend(options, index)
      layout(row) in ~w(named positional block) or commented_children?(row)
    end)
  end

  defp flat_table(list, item, indent, options) do
    [keys | _] = rows = Writer.flat_table_cells(list, item, options)
    column_notes(keys, item, indent, options) ++ align_rows(rows, indent)
  end

  defp bracketed(value, schema, opts, head) do
    if opts[:source_comments] != true and
         (opts[:flat_brackets] == true or nested_brackets?(value, opts)) and
         opts[:block_current] != true and layout(opts) in ~w(auto inline) and
         not descendant_layout?(opts, ~w(auto inline)) and
         not positional_descendant?(value, schema, opts) do
      text =
        if nested_brackets?(value, opts),
          do: nested_bracket(value, opts),
          else: Writer.flat_bracketed(value, schema, opts)

      width = Keyword.get(opts, :line_width, 100)
      if text && length(String.codepoints(head <> text)) <= width, do: text
    end
  end

  def format!(source, schema, options) when is_binary(source) do
    effective = Schema.root(schema, options)
    {value, layout} = FormatComments.decode!(source, effective)

    options =
      if Schema.header_is_data?(effective),
        do: options,
        else: Keyword.put_new_lazy(options, :schema_ref, fn -> schema_reference(source) end)

    case layout.comments do
      [] ->
        encode!(value, schema, options)

      _ ->
        options =
          options
          |> Keyword.put(:source_comments, true)
          |> Keyword.put(:comment_boundaries, FormatComments.boundaries(layout))

        output = encode!(value, schema, options)
        FormatComments.restore(output, value, layout, effective) || source
    end
  end

  defp schema_reference(source) do
    case Enum.drop_while(Lexer.lines(source), &Parser.trivia?/1) do
      [%Lexer.Line{indent: 0, text: text} | _] ->
        if Lexer.header?(text) do
          [_, token] = String.split(text, " ", parts: 2)
          token = String.trim_leading(token, " ")
          if String.starts_with?(token, "\""), do: JSON.decode!(token), else: token
        end

      _ ->
        nil
    end
  end
end
