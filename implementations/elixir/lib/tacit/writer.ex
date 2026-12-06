defmodule Tacit.Writer do
  @moduledoc false
  alias Tacit.{Chars, Error, JSON, Number, Object, Schema}

  def encode!(value, schema, options) do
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

  def bracket_start_at_boundary?(value) do
    String.starts_with?(value, ["[", "{"]) or String.contains?(value, [" [", " {", "=[", "={"])
  end

  def leading_zero?("-" <> rest), do: leading_unsigned_zero?(rest)
  def leading_zero?(value), do: leading_unsigned_zero?(value)
  defp leading_unsigned_zero?(<<"0", digit, _::binary>>) when digit in ?0..?9, do: true
  defp leading_unsigned_zero?(_), do: false

  defp bracket_key(key) do
    if Chars.any?(key, &(Chars.space_or_bom?(&1) or &1 in ~c( []{}=,:" ) or &1 == 127)),
      do: JSON.encode!(key),
      else: render_key(key)
  end

  def compact?(schema),
    do: Schema.allows?(schema, "object") and not Schema.allows?(schema, "string")

  defp validate!(value, schema, options) do
    feature(options, :validate_local, [schema, options], :ok)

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

  def write_fields(entries, schema, indent, options) do
    fields =
      Enum.map(entries, fn {key, child} ->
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

        {key, child, field, annotations, lines}
      end)

    case options[:formatter] do
      nil -> Enum.flat_map(fields, &elem(&1, 4))
      callback -> callback.(:pack_fields, [fields, indent, options])
    end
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
          row_options = record_options(options, index, true)
          lines = write(row, item, indent, row_options)
          feature(row_options, :record_lines, [lines], lines)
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

        feature(options, :wrap, [words, item, indent, options], nil) ||
          Enum.map(words, &pad(indent, &1))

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
      lines = feature(options, :member, [value, field, indent, head, options], nil) ->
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
          do:
            feature(options, :member_block, [name, lines, indent, options], [
              pad(indent, name) | lines
            ]),
          else: [pad(indent, name) | lines]

      implicit_empty?(value, field) and
          (not container_value?(value) or not feature(options, :explicit_empty, [options], false)) ->
        [pad(indent, name)]

      true ->
        [pad(indent, name <> " " <> scalar(value, field, options, :value))]
    end
  end

  defp marked(list, item, indent, options) do
    list
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {%Object{entries: [_ | _]} = object, index} ->
        options = record_options(options, index, false)

        case feature(options, :marked_ref, [object, item, indent, options], nil) do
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

  defp bracketed(value, schema, options, head) when is_list(value) or is_struct(value, Object) do
    case options[:formatter] do
      nil ->
        if options[:flat_brackets] == true and options[:block_current] != true do
          text = flat_bracketed(value, schema, options)
          if text && length(String.codepoints(head <> text)) <= 100, do: text
        end

      callback ->
        callback.(:brackets, [value, schema, options, head])
    end
  end

  defp bracketed(_, _, _, _), do: nil

  def flat_bracketed(value, schema, options) do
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
        comma && feature(options, :list_fits, [head <> comma, options], true) ->
          comma

        (length(words) > 1 or not String.starts_with?(space, "\"")) and
          not literal?(space, schema) and
            feature(options, :list_fits, [head <> space, options], true) ->
          space

        true ->
          nil
      end
    end
  end

  defp inline(%Object{entries: [_ | _] = pairs}, schema, options, head) do
    if inline_enabled?(options, :inline_maps) and Schema.allows?(schema, "object") and
         (compact?(schema) or length(pairs) > 1) and
         feature(options, :inline_map_allowed, [options], true) and
         Enum.all?(pairs, fn {key, value} ->
           scalar?(value) and notes(Schema.property(schema, key), 0, options) == []
         end) do
      {first, _} = hd(pairs)

      explicit =
        feature(options, :explicit_assignments, [options], false) or
          not compact?(schema) or
          (Schema.positional_fields(schema) != nil and
             not Schema.declared_property?(schema, first)) or
          Enum.any?(pairs, fn {key, _} ->
            not bare_assignment_key?(key) or
              (Schema.get(schema, "x-tacit-schema-syntax") == "subschema" and
                 not Schema.declared_property?(schema, key))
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

      if feature(options, :fits, [head <> text, options], true), do: text
    end
  end

  defp inline(_, _, _, _), do: nil

  def map_token(value, field, options) do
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

  def simple_word?(text) do
    text != "" and not String.starts_with?(text, ["\"", "[", "{"]) and
      not String.contains?(text, " ") and not Chars.any?(text, &Chars.control?/1)
  end

  defp comma_word?(text) do
    not Chars.space_at_edge?(text) and not String.starts_with?(text, ",") and
      not String.ends_with?(text, ",") and not String.contains?(text, [", ", "\""]) and
      simple_word?(String.replace(text, " ", ""))
  end

  def bare_assignment_key?(text), do: render_key(text) == text and simple_word?(text)

  defp open_bracket_token?(text) do
    ~r/(?:^|[ =])(?=[\[{])/u
    |> Regex.scan(text, return: :index)
    |> Enum.any?(fn [{offset, size}] ->
      start = offset + size
      is_nil(Tacit.Lexer.bracket_boundary(binary_part(text, start, byte_size(text) - start)))
    end)
  end

  defp inline_enabled?(options, flag) do
    feature(options, :inline_enabled, [flag, options], options[flag] == true)
  end

  defp flat_map?(pairs, schema) do
    Enum.all?(pairs, fn {key, value} ->
      render_key(key) == key and not String.contains?(key, [",", ":"]) and
        bracket_scalar?(value, Schema.property(schema, key))
    end)
  end

  defp bracket_scalar?(value, schema),
    do: scalar?(value) and Schema.allows?(schema, Schema.kind(value))

  def scalar?(%Object{}), do: false
  def scalar?(value), do: not is_list(value)

  defp prefer_markers?(schema, options) do
    (layout(options) == "markers" or
       (layout(options) not in ~w(block groups table nested-table) and options[:markers] == true)) and
      Schema.only?(Schema.item(schema), "object")
  end

  defp table_rows(value, schema, indent, options) do
    case options[:formatter] do
      nil -> core_table_rows(value, schema, indent, options)
      callback -> callback.(:table_rows, [value, schema, indent, options])
    end
  end

  defp core_table_rows([_ | _] = rows, schema, indent, options) do
    item = Schema.item(schema)

    if options[:tables] == true and Schema.only?(schema, "array") and
         Schema.only?(item, "object") and Enum.all?(rows, &nonempty_object?/1) and
         flat_table?(rows) do
      rows
      |> flat_table_cells(item, options)
      |> Enum.map(&pad(indent, Enum.join(&1, "  ")))
    end
  end

  defp core_table_rows(_, _, _, _), do: nil

  def flat_table?(list) do
    keys = list |> hd() |> Map.fetch!(:entries) |> Enum.map(&elem(&1, 0))

    valid_heading?(keys) and
      Enum.all?(list, fn %Object{entries: entries} ->
        Enum.map(entries, &elem(&1, 0)) == keys and
          Enum.all?(entries, fn {_, value} -> scalar?(value) end)
      end)
  end

  def valid_heading?(keys) do
    length(keys) > 1 and Enum.all?(keys, &(render_key(&1) == &1)) and
      Tacit.Lexer.table_header?(Enum.join(keys, "  "))
  end

  def flat_table_cells([%Object{entries: head} | _] = list, item, options) do
    keys = Enum.map(head, &elem(&1, 0))

    [
      keys
      | Enum.map(list, fn %Object{entries: entries} ->
          table_tokens(entries, item, options, false)
        end)
    ]
  end

  def table_tokens(entries, item, options, nested?) do
    Enum.with_index(entries, fn {key, value}, index ->
      context = if index == 0, do: :first_cell, else: :cell
      token = scalar(value, Schema.property(item, key), options, context)

      if nested? and is_binary(value) and token == value and
           (String.contains?(value, [" ", "\""]) or bracket_start_at_boundary?(value)),
         do: JSON.encode!(value),
         else: token
    end)
  end

  def scalar(value, schema, options, _) when is_boolean(value) do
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

  def scalar(value, schema, _, context) when is_binary(value) do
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

  def scalar(value, _, _, _), do: JSON.encode!(value)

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

  def nonempty_object?(%Object{entries: entries}), do: entries != []
  def nonempty_object?(_), do: false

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

  defp container_value?(value), do: is_list(value) or is_struct(value, Object)

  defp nonempty_container?(%Object{entries: entries}), do: entries != []
  defp nonempty_container?(list) when is_list(list), do: list != []
  defp nonempty_container?(_), do: false
  def pad(indent, text), do: String.duplicate(" ", indent) <> text

  def render_key(key) do
    if key in ["", "-", "$schema"] or String.starts_with?(key, ["#", "\"", "[", "{"]) or
         String.ends_with?(key, ":") or
         Chars.any?(key, &(Chars.space_or_bom?(&1) or Chars.control?(&1) or &1 == ?=)) do
      JSON.encode!(key)
    else
      key
    end
  end

  defp feature(options, operation, arguments, fallback) do
    case options[:formatter] do
      nil -> fallback
      callback -> callback.(operation, arguments)
    end
  end

  defp notes(schema, indent, options),
    do: feature(options, :notes, [schema, indent, options], [])

  defp layout(options), do: feature(options, :layout, [options], "auto")

  defp record_options(options, index, grouped?) do
    child = descend(options, index)
    feature(child, :record_options, [child, index, grouped?], child)
  end

  defp descend(options, segment),
    do: feature(options, :descend, [options, segment], Keyword.delete(options, :block_current))
end
