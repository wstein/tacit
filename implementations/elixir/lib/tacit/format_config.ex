defmodule Tacit.FormatConfig do
  @moduledoc false

  alias Tacit.Object

  @booleans %{
    "comments" => :comments,
    "inlineLists" => :inline_lists,
    "inlineMaps" => :inline_maps,
    "markers" => :markers,
    "tables" => :tables
  }
  @choices %{
    "booleanStyle" =>
      {:boolean_style, %{"true-false" => :true_false, "yes-no" => :yes_no, "on-off" => :on_off}},
    "inlineContainers" => {:nested_brackets, %{"block" => false, "bracketed" => true}},
    "inlineMapSeparator" => {:inline_map_separator, %{"space" => :space, "equals" => :equals}},
    "keyColon" => {:key_colon, %{"omit" => :omit, "prefer" => :prefer}},
    "listSeparator" => {:list_separator, %{"space" => :space, "comma" => :comma}}
  }

  def resolve!(schema, options) do
    defaults =
      if options[:schema_format] == true and has_key?(schema, "x-tacit-format"),
        do: defaults!(Object.get(schema, "x-tacit-format", nil)),
        else: []

    sidecar =
      case Keyword.fetch(options, :format_config) do
        {:ok, config} -> defaults!(config)
        :error -> []
      end

    defaults |> Keyword.merge(sidecar) |> Keyword.merge(options)
  end

  defp has_key?(%Object{entries: entries}, key), do: List.keymember?(entries, key, 0)
  defp has_key?(map, key) when is_map(map), do: Map.has_key?(map, key)
  defp has_key?(_, _), do: false

  defp defaults!(config) do
    Enum.flat_map(entries!(config, "root"), fn
      {"defaults", value} ->
        Enum.map(entries!(value, "defaults"), &default!/1)

      {"profile", "default"} ->
        []

      {"profile", value} ->
        invalid!("unsupported profile #{inspect(value)}")

      {"paths", value} ->
        if entries!(value, "paths") == [],
          do: [],
          else: invalid!("path layouts are not supported yet")

      {key, _} ->
        invalid!("unsupported root key #{inspect(key)}")
    end)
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
