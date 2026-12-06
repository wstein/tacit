defmodule Tacit.FormatConfig do
  @moduledoc false

  alias Tacit.{Number, Object}

  # BEGIN GENERATED OPTION DATA
  @booleans %{
    "inlineLists" => :inline_lists,
    "inlineMaps" => :inline_maps,
    "markers" => :markers,
    "tables" => :tables,
    "comments" => :comments,
    "positional" => :positional
  }
  @layouts ~w(auto inline block groups table nested-table markers rows positional named)
  @profiles ~w(default compact)
  @local_options ~w(positional positionalSeparator)
  @maximum_line_width 9_007_199_254_740_991
  @positional_fallback false
  @configured_defaults [
    compact: false,
    assignment_separator: :auto,
    packing: :all,
    boolean_style: :true_false,
    list_separator: :auto,
    markers: false,
    tables: false,
    comments: false,
    positional_separator: :space,
    nested_brackets: false,
    inline_map_separator: :equals,
    schema_keyword_packing: :block,
    key_colon: :omit,
    empty_collections: true
  ]
  @choices %{
    "assignmentSeparator" => {:assignment_separator, %{"auto" => :auto, "equals" => :equals}},
    "packing" => {:packing, %{"all" => :all, "records" => :records}},
    "booleanStyle" =>
      {:boolean_style, %{"true-false" => :true_false, "yes-no" => :yes_no, "on-off" => :on_off}},
    "listSeparator" =>
      {:list_separator, %{"auto" => :auto, "space" => :space, "comma" => :comma}},
    "positionalSeparator" =>
      {:positional_separator, %{"auto" => :auto, "space" => :space, "comma" => :comma}},
    "inlineContainers" => {:nested_brackets, %{"block" => false, "bracketed" => true}},
    "inlineMapSeparator" => {:inline_map_separator, %{"equals" => :equals, "space" => :space}},
    "schemaKeywordPacking" =>
      {:schema_keyword_packing, %{"block" => :block, "inline" => :inline}},
    "keyColon" => {:key_colon, %{"omit" => :omit, "prefer" => :prefer, "maps" => :maps}},
    "emptyCollections" =>
      {:empty_collections, %{"explicit" => true, "implicit-when-safe" => false}}
  }
  # END GENERATED OPTION DATA
  def resolve!(schema, options) do
    has_schema_config = options[:schema_format] == true and has_key?(schema, "x-tacit-format")

    defaults =
      if has_schema_config,
        do: defaults!(Object.get(schema, "x-tacit-format", nil)),
        else: []

    sidecar =
      case Keyword.fetch(options, :format_config) do
        {:ok, config} -> defaults!(config)
        :error -> []
      end

    if Keyword.has_key?(options, :list_width) and
         (not is_integer(options[:list_width]) or options[:list_width] < 1),
       do: invalid!("list width must be a positive integer")

    paths = Map.merge(Keyword.get(defaults, :paths, %{}), Keyword.get(sidecar, :paths, %{}))

    configured = has_schema_config or Keyword.has_key?(options, :format_config)
    default_options = if configured, do: @configured_defaults, else: []

    default_options
    |> Keyword.merge(defaults)
    |> Keyword.put(
      :positional_default,
      Keyword.get(sidecar, :positional, Keyword.get(defaults, :positional, @positional_fallback))
    )
    |> Keyword.delete(:positional)
    |> Keyword.merge(Keyword.delete(sidecar, :positional))
    |> Keyword.merge(options)
    |> Keyword.put(:paths, paths)
    |> Keyword.put(:configured, configured)
  end

  def validate_local!(nodes, path) do
    Enum.each(nodes, fn node ->
      entries = entries!(node, "nested x-tacit-format")

      settings =
        case entries do
          [{"defaults", value}] ->
            entries!(value, "nested x-tacit-format defaults")

          entries ->
            if List.keymember?(entries, "defaults", 0),
              do: invalid!("nested x-tacit-format must use either direct settings or defaults")

            entries
        end

      Enum.each(settings, fn
        {key, _} = setting when key in @local_options -> default!(setting)
        {key, _} -> invalid!("unknown nested x-tacit-format key #{inspect(key)}")
      end)
    end)
  rescue
    error in ArgumentError ->
      pointer =
        Enum.map_join(path, fn segment ->
          "/" <> (segment |> String.replace("~", "~0") |> String.replace("/", "~1"))
        end)

      invalid!(
        String.replace_prefix(error.message, "format config: ", "") <>
          " at data JSON Pointer " <> inspect(pointer)
      )
  end

  defp has_key?(%Object{entries: entries}, key), do: List.keymember?(entries, key, 0)
  defp has_key?(map, key) when is_map(map), do: Map.has_key?(map, key)
  defp has_key?(_, _), do: false

  defp defaults!(config) do
    Enum.flat_map(entries!(config, "root"), fn
      {"defaults", value} ->
        Enum.map(entries!(value, "defaults"), &default!/1)

      {"profile", value} when value in @profiles ->
        [compact: value == "compact"]

      {"profile", value} ->
        invalid!("unsupported profile #{inspect(value)}")

      {"paths", value} ->
        [paths: Map.new(entries!(value, "paths"), &path!/1)]

      {key, _} ->
        invalid!("unsupported root key #{inspect(key)}")
    end)
  end

  defp path!({pointer, layout}) do
    unless is_binary(pointer) and
             (pointer == "" or String.starts_with?(pointer, "/")) and
             not Regex.match?(~r/~(?![01])/, pointer) do
      invalid!("invalid JSON Pointer #{inspect(pointer)}")
    end

    unless layout in @layouts, do: invalid!("unsupported layout at #{inspect(pointer)}")

    segments =
      case pointer do
        "" ->
          []

        "/" <> tail ->
          tail
          |> String.split("/")
          |> Enum.map(&(&1 |> String.replace("~1", "/") |> String.replace("~0", "~")))
      end

    {segments, layout}
  end

  defp default!({"lineWidth", value}) do
    width =
      case value do
        %Number{source: source} ->
          case Integer.parse(source) do
            {integer, ""} -> integer
            _ -> nil
          end

        integer ->
          integer
      end

    unless is_integer(width) and width > 0 and width <= @maximum_line_width,
      do: invalid!("lineWidth must be a positive safe integer")

    {:line_width, width}
  end

  defp default!({key, value}) when is_map_key(@booleans, key) do
    unless is_boolean(value), do: invalid!("#{key} must be a boolean")
    {Map.fetch!(@booleans, key), value}
  end

  defp default!({key, value}) when is_map_key(@choices, key) do
    {option, choices} = Map.fetch!(@choices, key)

    case Map.fetch(choices, value) do
      {:ok, native} ->
        {option, native}

      :error ->
        invalid!(
          "#{key} must be one of #{choices |> Map.keys() |> Enum.sort() |> Enum.join(", ")}"
        )
    end
  end

  defp default!({key, _}), do: invalid!("unsupported defaults key #{inspect(key)}")

  defp entries!(%Object{entries: entries}, _), do: entries
  defp entries!(map, _) when is_map(map) and not is_struct(map), do: Map.to_list(map)
  defp entries!(_, field), do: invalid!("#{field} must be an object")

  defp invalid!(message), do: raise(ArgumentError, "format config: " <> message)
end
