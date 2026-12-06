defmodule Tacit.Writer do
  @moduledoc false
  alias Tacit.{Chars, DisplayWidth, Error, FormatConfig, JSON, Number, Object, Schema}

  def encode!(value, schema, options) do
    options = schema |> FormatConfig.resolve!(options) |> resolve_paths(value)
    schema = Schema.root(schema, options)
    validate!(value, schema, options)

    body =
      cond do
        rows = table_rows(value, schema, 0, options) -> rows
        is_list(value) and prefer_markers?(schema, options) -> write(value, schema, 0, options)
        text = bracketed(value, schema, options, "") -> [text]
        true -> value |> write(schema, 0, options) |> root_layout(value, schema)
      end

    Enum.join(schema_header(schema, options) ++ notes(schema, 0, options) ++ body, "\n") <> "\n"
  end

  defp schema_header(schema, options) do
    reference = options[:schema_ref]

    if is_binary(reference) and
         not Schema.header_is_data?(schema) do
      key = if options[:key_colon] == :prefer, do: "$schema:", else: "$schema"

      token =
        if reference == "" or String.starts_with?(reference, "\"") or
             Chars.any?(reference, &(Chars.space_or_bom?(&1) or Chars.control?(&1))),
           do: JSON.encode!(reference),
           else: reference

      [key <> " " <> token]
    else
      []
    end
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
        "" -> pad(indent, "#")
        content -> pad(indent, "# " <> content)
      end
    end)
  end

  defp root_layout(lines, value, schema) when is_binary(value) do
    cond do
      json?(value) or String.starts_with?(value, ["$schema ", "$schema: "]) ->
        [JSON.encode!(value)]

      text_block?(value, schema) ->
        String.split(value, "\n")

      true ->
        lines
    end
  end

  defp root_layout(lines, value, schema) do
    if nonempty_container?(value) and ambiguous_root?(lines, schema) do
      [bracket_form(value, schema)]
    else
      lines
    end
  end

  defp ambiguous_root?([line], schema) do
    json?(line) or boolean_alias?(line, schema) or String.starts_with?(line, ["[", "{"])
  end

  defp ambiguous_root?(lines, _) do
    body = Enum.join(lines, "\n")

    if json?(body) do
      is_list(JSON.decode!(body)) or match?(%Object{}, JSON.decode!(body))
    else
      false
    end
  end

  defp json?(text) do
    _ = JSON.decode!(text)
    true
  rescue
    [ArgumentError, ErlangError] -> false
  end

  defp boolean_alias?(value, schema) do
    value in ~w(yes no on off) and Schema.allows?(schema, "boolean") and
      not Schema.allows?(schema, "string")
  end

  defp bracket_form(list, schema) when is_list(list) do
    "[" <> Enum.map_join(list, " ", &bracket_form(&1, Schema.item(schema))) <> "]"
  end

  defp bracket_form(%Object{entries: pairs}, schema) do
    "{" <>
      Enum.map_join(pairs, " ", fn {key, value} ->
        bracket_key(key) <> "=" <> bracket_form(value, Schema.property(schema, key))
      end) <> "}"
  end

  defp bracket_form(value, schema) when is_binary(value) do
    if Number.token?(value) or value in ~w(true false null) or
         leading_zero?(value),
       do: JSON.encode!(value),
       else: scalar(value, schema, [], :bracket_token)
  end

  defp bracket_form(value, schema), do: scalar(value, schema, [], :bracket_token)

  defp bracket_start_at_boundary?(value) do
    String.starts_with?(value, ["[", "{"]) or String.contains?(value, [" [", " {", "=[", "={"])
  end

  defp leading_zero?("-" <> rest), do: leading_unsigned_zero?(rest)
  defp leading_zero?(value), do: leading_unsigned_zero?(value)
  defp leading_unsigned_zero?(<<"0", digit, _::binary>>) when digit in ?0..?9, do: true
  defp leading_unsigned_zero?(_), do: false

  defp bracket_key(key) do
    if Chars.any?(key, &(Chars.space_or_bom?(&1) or &1 in ~c( []{}=,:" ) or &1 == 127)),
      do: JSON.encode!(key),
      else: render_key(key)
  end

  defp compact?(schema),
    do: Schema.allows?(schema, "object") and not Schema.allows?(schema, "string")

  defp validate!(value, schema, options) do
    if options[:schema_format] == true and options[:path] != nil do
      FormatConfig.validate_local!(Schema.local_format_nodes(schema), options[:path])
    end

    kind = Schema.kind(value)

    if kind != "string" and not Schema.allows?(schema, kind) do
      Error.type!(1, kind <> " is not a valid " <> Enum.join(Schema.types(schema), "|"))
    end

    case value do
      %Object{entries: entries} ->
        keys = Enum.map(entries, &elem(&1, 0))
        if length(keys) != MapSet.size(MapSet.new(keys)), do: Error.syntax!(1, "duplicate key")

        Enum.each(entries, fn {key, child} ->
          validate!(child, Schema.property(schema, key), descend(options, key))
        end)

      children when is_list(children) ->
        item = Schema.item(schema)

        children
        |> Enum.with_index()
        |> Enum.each(fn {child, index} -> validate!(child, item, descend(options, index)) end)

      _ ->
        :ok
    end
  end

  defp write_fields(entries, schema, indent, options) do
    entries
    |> Enum.map(fn {key, child} ->
      field = Schema.property(schema, key)

      name =
        cond do
          key == "$schema" and indent == 0 and options[:compact] == true and
              Schema.header_is_data?(schema) ->
            key

          literal?(key, schema) or boolean_alias?(key, schema) ->
            JSON.encode!(key)

          true ->
            render_key(key)
        end

      name =
        name <>
          if(
            key != "$schema" and
              (options[:key_colon] == :prefer or
                 (options[:key_colon] == :maps and not Schema.declared_property?(schema, key))),
            do: ":",
            else: ""
          )

      annotations = notes(field, indent, options)
      lines = annotations ++ member(name, child, field, indent, descend(options, key))

      token =
        if annotations == [] and render_key(key) == key and scalar?(child) and
             not comment_before?(descend(options, key)),
           do: key <> "=" <> scalar(child, field, options, :assignment)

      {token, lines}
    end)
    |> pack_fields(indent, options)
  end

  defp write(%Object{entries: []}, _, indent, _), do: [pad(indent, "{}")]

  defp write(%Object{entries: entries} = value, schema, indent, options) do
    case bracketed(value, schema, options, pad(indent, "")) do
      nil ->
        write_fields(entries, schema, indent, options)

      bracket ->
        [pad(indent, bracket)]
    end
  end

  defp write([], _, indent, _), do: [pad(indent, "[]")]

  defp write(list, schema, indent, options) when is_list(list) do
    item = Schema.item(schema)

    cond do
      rows = table_rows(list, schema, indent, options) ->
        rows

      prefer_markers?(schema, options) ->
        marked(list, item, indent, options)

      bracket = bracketed(list, schema, options, pad(indent, "")) ->
        [pad(indent, bracket)]

      not Schema.allows?(schema, "object") and Schema.only?(item, "object") and
          Enum.all?(list, &nonempty_object?/1) ->
        list
        |> Enum.with_index()
        |> Enum.map(fn {row, index} ->
          row_options = options |> descend(index) |> Keyword.put(:record, true)

          row_options =
            if index > 0, do: Keyword.put(row_options, :comments, false), else: row_options

          case write(row, item, indent, row_options) do
            [first | rest] = lines ->
              if Tacit.Parser.packed_assignment?(String.trim_leading(first, " ")),
                do: [first | Enum.map(rest, &if(&1 == "", do: "", else: "  " <> &1))],
                else: lines
          end
        end)
        |> Enum.intersperse([""])
        |> Enum.concat()

      not Schema.allows?(schema, "object") and Schema.only?(item, "array") and
          rowable?(list, item) ->
        cell = Schema.item(item)

        Enum.map(list, fn row ->
          [first | rest] =
            row
            |> Enum.with_index()
            |> Enum.map(fn {value, index} ->
              context = if index == 0, do: :first_cell, else: :cell
              scalar(value, cell, options, context)
            end)

          first =
            if String.starts_with?(first <> " ", ["$schema ", "$schema: "]),
              do: JSON.encode!(hd(row)),
              else: first

          pad(indent, Enum.join([first | rest], "  "))
        end)

      not Schema.allows?(schema, "object") and not Schema.only?(item, "object") and
          Enum.all?(list, &scalar?/1) ->
        words = Enum.map(list, &scalar(&1, item, options, :line))

        if options[:list_width] != nil and not commented_children?(options) and
             not Schema.allows?(item, "string") and
             not Schema.container?(item) and Enum.all?(words, &simple_word?/1),
           do: wrap_words(words, indent, options[:list_width]),
           else: Enum.map(words, &pad(indent, &1))

      true ->
        marked(list, item, indent, options)
    end
  end

  defp write(value, schema, indent, options) do
    token =
      if is_binary(value) and Schema.container?(schema),
        do: JSON.encode!(value),
        else: scalar(value, schema, options, :line)

    [pad(indent, token)]
  end

  defp member(name, value, field, indent, options) do
    head = pad(indent, name <> " ")

    cond do
      lines = schema_shorthand(value, field, indent, head, options) ->
        lines

      lines = positional_lines(value, field, indent, head, options) ->
        lines

      rows = table_rows(value, field, indent + 2, options) ->
        [pad(indent, name) | rows]

      is_list(value) and nonempty_container?(value) and prefer_markers?(field, options) ->
        [pad(indent, name) | marked(value, Schema.item(field), indent + 2, options)]

      text = bracketed(value, field, options, head) ->
        [pad(indent, name <> " " <> text)]

      text = inline(value, field, options, head) ->
        [pad(indent, name <> " " <> text)]

      is_binary(value) and text_block?(value, field) ->
        [pad(indent, name) | Enum.map(String.split(value, "\n"), &block_line(indent + 2, &1))]

      nonempty_container?(value) ->
        lines = write(value, field, indent + 2, Keyword.put(options, :block_current, true))

        if is_struct(value, Object),
          do: member_block(name, lines, indent, options),
          else: [pad(indent, name) | lines]

      implicit_empty?(value, field) and
          (not container_value?(value) or not explicit_empty?(options)) ->
        [pad(indent, name)]

      true ->
        [pad(indent, name <> " " <> scalar(value, field, options, :value))]
    end
  end

  @schema_types Tacit.GeneratedSyntax.schema_types()
  defp type_words(value) when is_list(value) do
    if length(value) > 1 and Enum.all?(value, &(&1 in @schema_types)) do
      Enum.map_join(value, " ", &if(&1 == "null", do: JSON.encode!(&1), else: &1))
    end
  end

  defp type_words(_), do: nil

  defp enum_words([_ | _] = values) do
    if Enum.all?(values, &scalar?/1) do
      untyped = Schema.root(nil)
      Enum.map_join(values, " ", &map_token(&1, untyped, []))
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
              else: [head <> words | write_fields(rest, schema, indent + 2, options)]
          end

        {"subschema", %Object{entries: [{"enum", values} | rest]}} ->
          words = enum_words(values)

          if (words && notes(Schema.property(schema, "enum"), 0, options) == []) and
               layout(descend(options, "enum")) != "block" and
               not commented_children?(descend(options, "enum")) and
               fits?(head <> "enum " <> words, options),
             do: [head <> "enum " <> words | write_fields(rest, schema, indent + 2, options)]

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
         key != "type" and bare_assignment_key?(key) and scalar?(value) and
           notes(Schema.property(schema, key), 0, options) == []
       end) do
      Enum.map_join(pairs, fn {key, value} ->
        " " <> key <> "=" <> map_token(value, Schema.property(schema, key), options)
      end)
    end
  end

  defp marked_schema_ref(%Object{entries: [{"$ref", ref}]}, schema, indent, options)
       when is_binary(ref) do
    line = pad(indent, "- " <> ref)

    if options[:compact] == true and schema_syntax(schema) == "subschema" and
         layout(options) != "block" and not commented_children?(options) and simple_word?(ref) and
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
          plain = scalar(value, field, options, :value)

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
        [head <> text | write_fields(rest, schema, indent + 2, options)]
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
      collision or String.contains?(token, "=") or bracket_start_at_boundary?(token) or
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
             scalar?(value) and notes(Schema.property(schema, key), 0, options) == [] and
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

  defp marked(list, item, indent, options) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%Object{entries: [_ | _]} = object, index} ->
        options = options |> descend(index) |> Keyword.put(:record, true)

        case marked_schema_ref(object, item, indent, options) do
          nil -> marked_object(object, item, indent, options)
          ref -> [ref]
        end

      {value, index} ->
        options = descend(options, index)

        cond do
          text = bracketed(value, item, options, pad(indent, "- ")) ->
            [pad(indent, "- " <> text)]

          nonempty_container?(value) ->
            [pad(indent, "-") | write(value, item, indent + 2, options)]

          implicit_empty?(value, item) ->
            [pad(indent, "-")]

          true ->
            [pad(indent, "- " <> scalar(value, item, options, :marker))]
        end
    end)
  end

  defp marked_object(object, item, indent, options) do
    lines = write(object, item, indent + 2, options)

    {annotations, [first | rest]} =
      Enum.split_while(lines, &String.starts_with?(String.trim_leading(&1, " "), "#"))

    text = String.trim_leading(first, " ")

    if compact?(item) and not (rest == [] and String.starts_with?(text, "\"") and json?(text)),
      do: annotations ++ [pad(indent, "- " <> text) | rest],
      else: [pad(indent, "-") | lines]
  end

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
    do: [pad(indent, Enum.map_join(Enum.reverse(fields), " ", &elem(&1, 0)))]

  defp member_block(name, [first | rest] = lines, indent, options) do
    first = String.trim_leading(first, " ")
    head = pad(indent, name <> " " <> first)

    if options[:compact] == true and options[:inline_maps] != false and layout(options) != "block" and
         not commented_children?(options) and
         rest != [] and Tacit.Parser.packed_assignment?(first) and fits?(head, options),
       do: [head | rest],
       else: [pad(indent, name) | lines]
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
    if bracket_word?(value) and not Number.token?(value) and not leading_zero?(value) and
         value not in ~w(true false null),
       do: value,
       else: JSON.encode!(value)
  end

  defp nested_bracket(value, _), do: JSON.encode!(value)

  defp bracket_word?(text) do
    text != "" and
      not Chars.any?(text, &(Chars.space_or_bom?(&1) or Chars.control?(&1) or &1 in ~c([]{}=,:")))
  end

  defp bracketed(value, schema, opts, head) when is_list(value) or is_struct(value, Object) do
    if opts[:source_comments] != true and
         (opts[:flat_brackets] == true or nested_brackets?(value, opts)) and
         opts[:block_current] != true and layout(opts) in ~w(auto inline) and
         not descendant_layout?(opts, ~w(auto inline)) and
         not positional_descendant?(value, schema, opts) do
      text =
        if nested_brackets?(value, opts),
          do: nested_bracket(value, opts),
          else: flat_bracketed(value, schema, opts)

      width = Keyword.get(opts, :line_width, 100)
      if text && length(String.codepoints(head <> text)) <= width, do: text
    end
  end

  defp bracketed(_, _, _, _), do: nil

  defp flat_bracketed(value, schema, options) do
    if options[:flat_brackets] do
      case value do
        [_ | _] = list ->
          if Enum.all?(list, &bracket_scalar?(&1, Schema.item(schema))) do
            "[" <>
              Enum.map_join(list, " ", &scalar(&1, Schema.item(schema), options, :bracket_token)) <>
              "]"
          end

        %Object{entries: [_ | _] = pairs} ->
          if flat_map?(pairs, schema) do
            "{" <>
              Enum.map_join(pairs, " ", fn {key, child} ->
                bracket_key(key) <>
                  "=" <> scalar(child, Schema.property(schema, key), options, :bracket_token)
              end) <> "}"
          end

        _ ->
          nil
      end
    end
  end

  defp inline([_ | _] = list, schema, options, head) do
    item = Schema.item(schema)

    if inline_enabled?(options, :inline_lists) and Schema.allows?(schema, "array") and
         not Schema.allows?(schema, "object") and not Schema.allows?(schema, "string") and
         not Schema.container?(item) and Enum.all?(list, &scalar?/1) do
      words = Enum.map(list, &{&1, scalar(&1, item, options, :inline_token)})

      auto_comma =
        Enum.any?(words, fn {value, token} ->
          is_binary(value) and value == token and String.contains?(value, " ") and
            comma_word?(value) and not open_bracket_token?(value)
        end) and
          not Enum.any?(list, &(is_binary(&1) and String.contains?(&1, ", ")))

      separator = Keyword.get(options, :list_separator, :auto)
      comma? = length(words) > 1 and (separator == :comma or (separator == :auto and auto_comma))
      comma = if comma?, do: Enum.map_join(words, ", ", &inline_word(&1, :comma))
      space = Enum.map_join(words, " ", &inline_word(&1, :space))

      cond do
        comma && list_fits?(head <> comma, options) ->
          comma

        (length(words) > 1 or not String.starts_with?(space, "\"")) and
          not literal?(space, schema) and list_fits?(head <> space, options) ->
          space

        true ->
          nil
      end
    end
  end

  defp inline(%Object{entries: [_ | _] = pairs}, schema, options, head) do
    if inline_enabled?(options, :inline_maps) and Schema.allows?(schema, "object") and
         (compact?(schema) or length(pairs) > 1) and
         (options[:packing] != :records or layout(options) == "inline" or
            options[:inline_maps] == true) and
         Enum.all?(pairs, fn {key, value} ->
           scalar?(value) and notes(Schema.property(schema, key), 0, options) == []
         end) do
      {first, _} = hd(pairs)

      explicit =
        options[:assignment_separator] == :equals or
          (options[:compact] == true and options[:configured] != true) or
          not compact?(schema) or
          (Schema.positional_fields(schema) != nil and
             not Schema.declared_property?(schema, first)) or
          Enum.any?(pairs, fn {key, _} ->
            not bare_assignment_key?(key) or
              (schema_syntax(schema) == "subschema" and not Schema.declared_property?(schema, key))
          end)

      text =
        Enum.map_join(pairs, " ", fn {key, value} ->
          name = if bare_assignment_key?(key), do: key, else: JSON.encode!(key)
          field = Schema.property(schema, key)
          token = map_token(value, field, options)

          if explicit,
            do: name <> "=" <> token,
            else:
              name <>
                " " <>
                if(is_binary(value) and token == value and String.contains?(value, "="),
                  do: JSON.encode!(value),
                  else: token
                )
        end)

      if fits?(head <> text, options), do: text
    end
  end

  defp inline(_, _, _, _), do: nil

  defp map_token(value, field, options) do
    token = scalar(value, field, options, :inline_token)

    if is_binary(value) and token == value and
         (not simple_word?(token) or open_bracket_token?(token)),
       do: JSON.encode!(value),
       else: token
  end

  defp inline_word({value, token}, mode) when is_binary(value) and value == token do
    safe =
      case mode do
        :space ->
          simple_word?(token) and not String.starts_with?(token, ",") and
            not String.ends_with?(token, ",")

        :comma ->
          comma_word?(token)
      end

    if safe and not open_bracket_token?(token), do: token, else: JSON.encode!(value)
  end

  defp inline_word({_, token}, _), do: token

  defp simple_word?(text) do
    text != "" and not String.starts_with?(text, ["\"", "[", "{"]) and
      not String.contains?(text, " ") and not Chars.any?(text, &Chars.control?/1)
  end

  defp comma_word?(text) do
    not Chars.space_at_edge?(text) and not String.starts_with?(text, ",") and
      not String.ends_with?(text, ",") and not String.contains?(text, [", ", "\""]) and
      simple_word?(String.replace(text, " ", ""))
  end

  defp bare_assignment_key?(text), do: render_key(text) == text and simple_word?(text)

  defp open_bracket_token?(text) do
    ~r/(?:^|[ =])(?=[\[{])/u
    |> Regex.scan(text, return: :index)
    |> Enum.any?(fn [{offset, size}] ->
      start = offset + size
      is_nil(Tacit.Lexer.bracket_boundary(binary_part(text, start, byte_size(text) - start)))
    end)
  end

  defp wrap_words(words, indent, width) do
    {lines, pending, _} =
      Enum.reduce(words, {[], [], indent}, fn word, {lines, pending, used} ->
        size = DisplayWidth.measure(word)
        next = used + size + if(pending == [], do: 0, else: 1)

        if pending != [] and next > width,
          do:
            {[pad(indent, Enum.join(Enum.reverse(pending), " ")) | lines], [word], indent + size},
          else: {lines, [word | pending], next}
      end)

    Enum.reverse([pad(indent, Enum.join(Enum.reverse(pending), " ")) | lines])
  end

  defp list_fits?(text, options) do
    fits?(text, options) and
      (is_nil(options[:list_width]) or DisplayWidth.measure(text) <= options[:list_width])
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

  defp flat_map?(pairs, schema) do
    Enum.all?(pairs, fn {key, value} ->
      render_key(key) == key and not String.contains?(key, [",", ":"]) and
        bracket_scalar?(value, Schema.property(schema, key))
    end)
  end

  defp bracket_scalar?(value, schema),
    do: scalar?(value) and Schema.allows?(schema, Schema.kind(value))

  defp scalar?(%Object{}), do: false
  defp scalar?(value), do: not is_list(value)

  defp prefer_markers?(schema, options) do
    (layout(options) == "markers" or
       (layout(options) not in ~w(block groups table nested-table) and options[:markers] == true)) and
      Schema.only?(Schema.item(schema), "object")
  end

  defp table_rows([_ | _] = list, schema, indent, options) do
    item = Schema.item(schema)
    layout = layout(options)

    requested =
      layout in ~w(table nested-table) or
        (layout == "auto" and options[:tables] == true)

    if requested and Schema.only?(schema, "array") and Schema.only?(item, "object") and
         Enum.all?(list, &nonempty_object?/1) and not row_layout_override?(list, options) do
      rows =
        cond do
          layout != "nested-table" and flat_table?(list) ->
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

  defp flat_table?(list) do
    keys = list |> hd() |> Map.fetch!(:entries) |> Enum.map(&elem(&1, 0))

    valid_heading?(keys) and
      Enum.all?(list, fn %Object{entries: entries} ->
        Enum.map(entries, &elem(&1, 0)) == keys and
          Enum.all?(entries, fn {_, value} -> scalar?(value) end)
      end)
  end

  defp valid_heading?(keys) do
    length(keys) > 1 and Enum.all?(keys, &(render_key(&1) == &1)) and
      Tacit.Lexer.table_header?(Enum.join(keys, "  "))
  end

  defp flat_table([%Object{entries: head} | _] = list, item, indent, options) do
    keys = Enum.map(head, &elem(&1, 0))

    rows =
      Enum.map(list, fn %Object{entries: entries} ->
        table_tokens(entries, item, options, false)
      end)

    column_notes(keys, item, indent, options) ++ align_rows([keys | rows], indent)
  end

  defp nested_table(list, item, indent, options) do
    parts =
      Enum.map(list, fn %Object{entries: entries} ->
        Enum.split_while(entries, fn {key, value} -> render_key(key) == key and scalar?(value) end)
      end)

    keys =
      parts
      |> Enum.max_by(fn {prefix, _} -> length(prefix) end)
      |> elem(0)
      |> Enum.map(&elem(&1, 0))

    if valid_heading?(keys) and Enum.any?(parts, fn {_, rest} -> rest != [] end) and
         Enum.all?(parts, fn {prefix, _} ->
           prefix != [] and Enum.map(prefix, &elem(&1, 0)) == Enum.take(keys, length(prefix))
         end) do
      cells = Enum.map(parts, fn {prefix, _} -> table_tokens(prefix, item, options, true) end)
      [heading | rows] = align_rows([keys | cells], indent)

      lines =
        Enum.zip(rows, parts)
        |> Enum.with_index()
        |> Enum.flat_map(fn {{line, {_, rest}}, index} ->
          row_options = descend(options, index)

          row_options =
            if index > 0, do: Keyword.put(row_options, :comments, false), else: row_options

          separator = if index == 0, do: [], else: [""]
          separator ++ [line | write_fields(rest, item, indent + 2, row_options)]
        end)

      column_notes(keys, item, indent, options) ++ [heading | lines]
    end
  end

  defp table_tokens(entries, item, options, nested?) do
    Enum.with_index(entries, fn {key, value}, index ->
      context = if index == 0, do: :first_cell, else: :cell
      token = scalar(value, Schema.property(item, key), options, context)

      if nested? and is_binary(value) and token == value and
           (String.contains?(value, [" ", "\""]) or bracket_start_at_boundary?(value)),
         do: JSON.encode!(value),
         else: token
    end)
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
          else: [pad(indent, "# " <> key <> ": " <> Enum.join(annotations, " - "))]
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

      pad(indent, Enum.join(text, "  "))
    end)
  end

  defp scalar(value, schema, options, _) when is_boolean(value) do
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

  defp scalar(value, schema, _, context) when is_binary(value) do
    quote? =
      value == "" or value == "-" or Chars.space_at_edge?(value) or
        String.starts_with?(value, ["\"", "="]) or
        (Schema.container?(schema) and String.starts_with?(value, ["[", "{"])) or
        (context == :value and open_bracket_token?(value)) or
        Chars.any?(value, &Chars.control?/1) or not Schema.allows?(schema, "string") or
        literal?(value, schema) or
        (context in [:line, :first_cell, :inline_token] and
           String.starts_with?(value, ["#", "- "])) or
        (context == :line and String.starts_with?(value, ["$schema ", "$schema: "])) or
        (Schema.allows?(schema, "object") and Tacit.Parser.packed_assignment?(value)) or
        (context in [:cell, :first_cell] and
           (String.contains?(value, "  ") or bracket_start_at_boundary?(value))) or
        (context == :comma_item and
           (String.starts_with?(value, ",") or String.ends_with?(value, ",") or
              String.contains?(value, [", ", "=", "\""]))) or
        (context in [:token, :bracket_token] and
           Chars.any?(value, &(&1 in ~c( []{}=,:" )))) or
        (context == :bracket_token and Chars.any?(value, &Chars.space_or_bom?/1)) or
        (context == :assignment and
           (String.contains?(value, [" ", "\""]) or bracket_start_at_boundary?(value)))

    if quote?, do: JSON.encode!(value), else: value
  end

  defp scalar(value, _, _, _), do: JSON.encode!(value)

  defp literal?(text, schema) do
    (Number.token?(text) and Schema.allows?(schema, "integer")) or
      (text == "null" and Schema.allows?(schema, "null")) or
      (text in ~w(true false) and Schema.allows?(schema, "boolean"))
  end

  defp text_block?(value, schema) do
    lines = String.split(value, "\n")

    case lines do
      [_, _ | _] ->
        Schema.only?(schema, "string") and
          not Chars.space_at_edge?(value) and
          not String.starts_with?(hd(lines), "#") and
          not String.starts_with?(List.last(lines), "#") and
          hd(lines) != "" and List.last(lines) != "" and
          Enum.all?(lines, &(&1 == String.trim_trailing(&1, " "))) and
          not String.contains?(value, "\r")

      _ ->
        false
    end
  end

  defp block_line(_, ""), do: ""
  defp block_line(indent, text), do: pad(indent, text)

  defp nonempty_object?(%Object{entries: entries}), do: entries != []
  defp nonempty_object?(_), do: false

  defp rowable?(list, item) do
    not Schema.container?(Schema.item(item)) and
      Enum.all?(list, fn row -> is_list(row) and row != [] and Enum.all?(row, &scalar?/1) end)
  end

  defp implicit_empty?(value, schema) do
    cond do
      Schema.allows?(schema, "object") -> value == %Object{}
      Schema.allows?(schema, "array") -> value == []
      Schema.allows?(schema, "string") -> value == ""
      true -> false
    end
  end

  defp explicit_empty?(options) do
    Keyword.get(
      options,
      :empty_collections,
      options[:compact] == true or options[:configured] == true
    )
  end

  defp container_value?(value), do: is_list(value) or is_struct(value, Object)

  defp nonempty_container?(%Object{entries: entries}), do: entries != []
  defp nonempty_container?(list) when is_list(list), do: list != []
  defp nonempty_container?(_), do: false
  defp pad(indent, text), do: String.duplicate(" ", indent) <> text

  defp render_key(key) do
    if key in ["", "-", "$schema"] or String.starts_with?(key, ["#", "\"", "[", "{"]) or
         String.ends_with?(key, ":") or
         Chars.any?(key, &(Chars.space_or_bom?(&1) or Chars.control?(&1) or &1 == ?=)) do
      JSON.encode!(key)
    else
      key
    end
  end
end
