defmodule Tacit.Writer do
  @moduledoc false
  alias Tacit.{Error, JSON, Number, Object, Schema}

  def encode!(value, schema, options) do
    schema = Schema.root(schema, options)
    validate!(value, schema)

    write(value, schema, 0, options)
    |> Enum.join("\n")
    |> Kernel.<>("\n")
  end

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

  defp write(%Object{entries: []}, _, indent, _), do: [pad(indent, "{}")]

  defp write(%Object{entries: entries} = value, schema, indent, options) do
    case bracketed(value, schema, options) do
      nil ->
        Enum.flat_map(entries, fn {key, child} ->
          field = Schema.property(schema, key)
          name = render_key(key) <> if(options[:key_colon] == :prefer, do: ":", else: "")
          member(name, child, field, indent, options)
        end)

      bracket ->
        [pad(indent, bracket)]
    end
  end

  defp write([], _, indent, _), do: [pad(indent, "[]")]

  defp write(list, schema, indent, options) when is_list(list) do
    item = Schema.item(schema)

    cond do
      tableable?(list, schema, options) ->
        unaligned_table(list, item, indent, options)

      options[:markers] == true and Schema.only?(item, "object") ->
        marked(list, item, indent, options)

      bracket = bracketed(list, schema, options) ->
        [pad(indent, bracket)]

      Schema.only?(schema, "array") and length(list) > 1 and Enum.all?(list, &scalar?/1) ->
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
    cond do
      text = bracketed(value, field, options) ->
        [pad(indent, name <> " " <> text)]

      text = inline(value, field, options) ->
        [pad(indent, name <> " " <> text)]

      is_binary(value) and text_block?(value, field) ->
        [pad(indent, name) | Enum.map(String.split(value, "\n"), &block_line(indent + 2, &1))]

      nonempty_container?(value) ->
        [pad(indent, name) | write(value, field, indent + 2, options)]

      true ->
        [pad(indent, name <> " " <> scalar(value, field, options, :value))]
    end
  end

  defp marked(list, item, indent, options) do
    Enum.flat_map(list, fn
      %Object{entries: [_ | _]} = object ->
        if Schema.only?(item, "object") do
          [first | rest] = write(object, item, indent + 2, options)
          [pad(indent, "- " <> String.trim_leading(first, " ")) | rest]
        else
          [pad(indent, "-") | write(object, item, indent + 2, options)]
        end

      value ->
        cond do
          text = bracketed(value, item, options) ->
            [pad(indent, "- " <> text)]

          nonempty_container?(value) ->
            [pad(indent, "-") | write(value, item, indent + 2, options)]

          true ->
            [pad(indent, "- " <> scalar(value, item, options, :marker))]
        end
    end)
  end

  defp bracketed(value, schema, options) do
    if options[:flat_brackets] do
      case value do
        [_ | _] = list ->
          if Enum.all?(list, &bracket_scalar?(&1, Schema.item(schema))) do
            "[" <>
              Enum.map_join(list, " ", &scalar(&1, Schema.item(schema), options, :token)) <> "]"
          end

        %Object{entries: [_ | _] = pairs} ->
          if flat_map?(pairs, schema) do
            "{" <>
              Enum.map_join(pairs, " ", fn {key, child} ->
                key <> "=" <> scalar(child, Schema.property(schema, key), options, :token)
              end) <> "}"
          end

        _ ->
          nil
      end
    end
  end

  defp inline([_ | _] = list, schema, options) do
    item = Schema.item(schema)

    if options[:inline_lists] == true and Schema.only?(schema, "array") and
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
        Enum.join(words, separator)
      end
    end
  end

  defp inline(%Object{entries: [_ | _] = pairs}, schema, options) do
    if options[:inline_maps] == true and Schema.only?(schema, "object") and
         is_nil(Schema.get(schema, "x-tacit-positional")) and flat_map?(pairs, schema) do
      Enum.map_join(pairs, " ", fn {key, value} ->
        key <> " " <> scalar(value, Schema.property(schema, key), options, :token)
      end)
    end
  end

  defp inline(_, _, _), do: nil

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

  defp tableable?(list, schema, options) do
    item = Schema.item(schema)

    with true <-
           !!options[:tables] and Schema.only?(schema, "array") and Schema.only?(item, "object"),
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
      value == "" or value == "-" or String.trim(value) != value or
        String.starts_with?(value, ["\"", "=", "[", "{"]) or
        Regex.match?(~r/[\x00-\x1f\x7f]/u, value) or not Schema.allows?(schema, "string") or
        literal?(value, schema) or
        (context in [:line, :first_cell] and String.starts_with?(value, ["#", "- "])) or
        (context == :line and String.starts_with?(value, ["$schema ", "$schema: "])) or
        (Schema.allows?(schema, "object") and String.contains?(value, "=")) or
        (context in [:cell, :first_cell] and String.contains?(value, "  ")) or
        (context == :comma_item and
           (String.starts_with?(value, ",") or String.ends_with?(value, ",") or
              String.contains?(value, [", ", "=", "\""]) or
              Regex.match?(~r/\A\x{FEFF}|\x{FEFF}\z/u, value))) or
        (context == :token and Regex.match?(~r/(*UCP)[\s\[\]{}=,:\x{FEFF}"]/u, value))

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
          not String.starts_with?(hd(lines), ["#", " "]) and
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

  defp nonempty_container?(%Object{entries: entries}), do: entries != []
  defp nonempty_container?(list) when is_list(list), do: list != []
  defp nonempty_container?(_), do: false
  defp pad(indent, text), do: String.duplicate(" ", indent) <> text

  defp render_key(key) do
    if key in ["", "-", "$schema"] or String.starts_with?(key, ["#", "\"", "[", "{"]) or
         String.ends_with?(key, ":") or Regex.match?(~r/[\s=\x00-\x1f]/u, key) do
      JSON.encode!(key)
    else
      key
    end
  end
end
