defmodule Tacit.Writer do
  @moduledoc false
  alias Tacit.{Chars, Error, FormatConfig, JSON, Number, Object, Schema}

  def encode!(value, schema, options) do
    options = schema |> FormatConfig.resolve!(options) |> resolve_paths(value)
    schema = Schema.root(schema, options)
    validate!(value, schema)

    body =
      case bracketed(value, schema, options, "") do
        nil -> value |> write(schema, 0, options) |> root_layout(value, schema)
        text -> [text]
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

  defp validate!(value, schema) do
    kind = Schema.kind(value)

    if kind != "string" and not Schema.allows?(schema, kind) do
      Error.type!(1, kind <> " is not a valid " <> Enum.join(Schema.types(schema), "|"))
    end

    case value do
      %Object{entries: entries} ->
        keys = Enum.map(entries, &elem(&1, 0))
        if length(keys) != MapSet.size(MapSet.new(keys)), do: Error.syntax!(1, "duplicate key")
        Enum.each(entries, fn {key, child} -> validate!(child, Schema.property(schema, key)) end)

      children when is_list(children) ->
        item = Schema.item(schema)
        Enum.each(children, &validate!(&1, item))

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
        name <> if(key != "$schema" and options[:key_colon] == :prefer, do: ":", else: "")

      annotations = notes(field, indent, options)
      lines = annotations ++ member(name, child, field, indent, descend(options, key))

      token =
        if annotations == [] and render_key(key) == key and scalar?(child),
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

      (layout(options) == "markers" or
         (layout(options) not in ~w(block groups table) and options[:markers] == true)) and
          Schema.only?(item, "object") ->
        marked(list, item, indent, options)

      bracket = bracketed(list, schema, options, pad(indent, "")) ->
        [pad(indent, bracket)]

      not Schema.allows?(schema, "object") and Schema.only?(item, "object") and
          Enum.all?(list, &nonempty_object?/1) ->
        list
        |> Enum.with_index()
        |> Enum.map(fn {row, index} ->
          row_options = options |> descend(index) |> Keyword.put(:record, true)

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
        Enum.map(list, &pad(indent, scalar(&1, item, options, :line)))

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
      lines = positional_lines(value, field, indent, head, options) ->
        lines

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

      implicit_empty?(value, field) ->
        [pad(indent, name)]

      true ->
        [pad(indent, name <> " " <> scalar(value, field, options, :value))]
    end
  end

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
             scalar?(value) and notes(Schema.property(schema, key), 0, options) == []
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

        if compact?(item) do
          [first | rest] = write(object, item, indent + 2, options)
          text = String.trim_leading(first, " ")

          if rest == [] and String.starts_with?(text, "\"") and json?(text),
            do: [pad(indent, "-"), first],
            else: [pad(indent, "- " <> text) | rest]
        else
          [pad(indent, "-") | write(object, item, indent + 2, options)]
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

  defp layout(options), do: Map.get(options[:paths], Keyword.get(options, :path, []), "auto")

  defp descendant_layout?(options, compatible \\ ["auto"]) do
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
      options[:compact] == true and layout(options) not in ~w(block named positional) and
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
    if opts[:block_current] != true and layout(opts) in ~w(auto inline) and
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

    if inline_enabled?(options, :inline_lists) and Schema.only?(schema, "array") and
         not Schema.container?(item) and
         Enum.all?(list, &scalar?/1) do
      # A lone quoted token is read as a scalar. A single scalar that
      # could itself match the array schema also needs a block.
      comma? = options[:list_separator] == :comma and length(list) > 1

      words =
        Enum.map(list, &scalar(&1, item, options, if(comma?, do: :comma_item, else: :token)))

      if not (length(words) == 1 and
                (String.starts_with?(hd(words), "\"") or literal?(hd(words), schema))) do
        separator = if comma?, do: ", ", else: " "
        text = Enum.join(words, separator)
        if fits?(head <> text, options), do: text
      end
    end
  end

  defp inline(%Object{entries: [_ | _] = pairs}, schema, options, head) do
    if inline_enabled?(options, :inline_maps) and Schema.only?(schema, "object") and
         is_nil(Schema.get(schema, "x-tacit-positional")) and flat_map?(pairs, schema) and
         Enum.all?(pairs, fn {key, _} -> notes(Schema.property(schema, key), 0, options) == [] end) do
      separator =
        if options[:compact] == true and options[:configured] != true, do: "=", else: " "

      text =
        Enum.map_join(pairs, " ", fn {key, value} ->
          key <> separator <> scalar(value, Schema.property(schema, key), options, :token)
        end)

      if fits?(head <> text, options), do: text
    end
  end

  defp inline(_, _, _, _), do: nil

  defp inline_enabled?(options, flag) do
    layout(options) == "inline" or
      (layout(options) == "auto" and Keyword.get(options, flag, options[:compact]) == true)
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

  defp table_rows(list, schema, indent, options) do
    if tableable?(list, schema, options) and not descendant_layout?(options) do
      rows = unaligned_table(list, Schema.item(schema), indent, options)
      if Enum.all?(rows, &fits?(&1, options)), do: rows
    end
  end

  defp tableable?(list, schema, options) do
    item = Schema.item(schema)

    with true <-
           (layout(options) == "table" or (layout(options) == "auto" and options[:tables] == true)) and
             Schema.only?(schema, "array") and Schema.only?(item, "object"),
         [%Object{entries: head} | _] <- list,
         true <- length(head) > 1 and flat_map?(head, item) do
      keys = Enum.map(head, &elem(&1, 0))

      Enum.all?(list, fn
        %Object{entries: entries} ->
          Enum.map(entries, &elem(&1, 0)) == keys and flat_map?(entries, item)

        _ ->
          false
      end)
    else
      _ -> false
    end
  end

  defp unaligned_table([%Object{entries: entries} | _] = list, item, indent, options) do
    heading = Enum.map_join(entries, "  ", &elem(&1, 0))

    [
      pad(indent, heading)
      | Enum.map(list, fn %Object{entries: pairs} ->
          row =
            pairs
            |> Enum.with_index()
            |> Enum.map_join("  ", fn {{key, value}, index} ->
              context = if index == 0, do: :first_cell, else: :cell
              scalar(value, Schema.property(item, key), options, context)
            end)

          pad(indent, row)
        end)
    ]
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
        (context == :value and String.starts_with?(value, ["[", "{"]) and
           is_nil(Tacit.Lexer.bracket_boundary(value))) or
        Chars.any?(value, &Chars.control?/1) or not Schema.allows?(schema, "string") or
        literal?(value, schema) or
        (context in [:line, :first_cell] and String.starts_with?(value, ["#", "- "])) or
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
