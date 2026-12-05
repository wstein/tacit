defmodule Tacit.Schema do
  @moduledoc false
  alias Tacit.{Number, Object}

  defstruct [:node, :root]

  @meta_source Path.expand("../../../ruby/lib/meta_light.schema.json", __DIR__)
  @external_resource @meta_source
  @meta_json File.read!(@meta_source)

  @types ~w(array boolean integer null number object string)
  def root("meta-light"), do: root(Tacit.JSON.decode!(@meta_json))
  def root(node), do: %__MODULE__{node: node, root: node}

  def get(value, key, default \\ nil)

  def get(%__MODULE__{} = schema, key, default) do
    schema
    |> sources()
    |> Enum.find_value(default, fn source ->
      case Object.get(source, key, :absent) do
        :absent -> nil
        value -> {:value, value}
      end
    end)
    |> case do
      {:value, value} -> value
      _ -> default
    end
  end

  def get(value, key, default), do: Object.get(value, key, default)

  def types(%__MODULE__{} = schema), do: types(schema, MapSet.new())

  defp types(schema, seen) do
    if MapSet.member?(seen, schema.node) do
      @types
    else
      narrow(schema, MapSet.put(seen, schema.node))
    end
  end

  defp narrow(schema, seen) do
    sources(schema)
    |> Enum.map(&source_types(&1, schema.root, seen))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] ->
        @types

      [one] ->
        one

      variants ->
        result =
          Enum.filter(@types, fn kind ->
            Enum.all?(variants, &(kind in &1 or (kind == "integer" and "number" in &1)))
          end)

        result =
          if "number" in result and Enum.any?(variants, &("integer" not in &1)),
            do: result -- ["integer"],
            else: result

        if result == [], do: @types, else: result
    end
  end

  defp source_types(node, root, seen) do
    case Object.get(node, "type", nil) do
      names when is_list(names) and names != [] ->
        names

      name when is_binary(name) ->
        [name]

      _ ->
        case Object.get(node, "const", :absent) do
          :absent ->
            values = Object.get(node, "enum", nil)
            variants = Object.get(node, "anyOf", Object.get(node, "oneOf", nil))

            cond do
              is_list(values) and values != [] ->
                values |> Enum.map(&kind/1) |> Enum.uniq()

              is_list(variants) and variants != [] ->
                Enum.flat_map(variants, &types(%__MODULE__{node: &1, root: root}, seen))
                |> Enum.uniq()

              true ->
                nil
            end

          value ->
            [kind(value)]
        end
    end
  end

  defp sources(%__MODULE__{node: node, root: root}), do: resolve(node, root, MapSet.new())

  defp resolve(node, root, seen) do
    if MapSet.member?(seen, node) do
      []
    else
      seen = MapSet.put(seen, node)

      inherited =
        case Object.get(node, "$ref", nil) do
          "#" <> pointer -> resolve(pointer(root, pointer), root, seen)
          _ -> []
        end

      [node | inherited ++ Enum.flat_map(Object.get(node, "allOf", []), &resolve(&1, root, seen))]
    end
  end

  defp pointer(root, ""), do: root

  defp pointer(root, "/" <> path) do
    path
    |> String.split("/")
    |> Enum.reduce(root, fn segment, current ->
      key = segment |> URI.decode() |> String.replace("~1", "/") |> String.replace("~0", "~")

      case current do
        values when is_list(values) ->
          case Integer.parse(key) do
            {index, ""} when index >= 0 -> Enum.at(values, index)
            _ -> nil
          end

        _ ->
          Object.get(current, key, nil)
      end
    end)
  end

  defp pointer(_, _), do: nil

  def allows?(schema, "integer"), do: Enum.any?(types(schema), &(&1 in ["integer", "number"]))
  def allows?(schema, kind), do: kind in types(schema)
  def only?(schema, kind), do: types(schema) == [kind]
  def container?(schema), do: allows?(schema, "object") || allows?(schema, "array")

  def property(%__MODULE__{} = schema, key) do
    sources = sources(schema)

    declared =
      for source <- sources,
          child = Object.get(Object.get(source, "properties", nil), key, nil),
          do: child

    patterns =
      if declared == [] do
        Enum.find_value(sources, [], fn source ->
          case Object.get(source, "patternProperties", nil) do
            %Object{entries: entries} ->
              Enum.find_value(entries, fn {pattern, child} ->
                case Regex.compile(pattern, "u") do
                  {:ok, expression} -> if Regex.match?(expression, key), do: [child]
                  _ -> nil
                end
              end)

            _ ->
              nil
          end
        end)
      else
        []
      end

    children =
      case declared ++ patterns do
        [] ->
          Enum.flat_map(sources, fn source ->
            List.wrap(Object.get(source, "additionalProperties", nil))
          end)

        list ->
          list
      end

    descend(schema, children)
  end

  def item(%__MODULE__{} = schema) do
    sources = structural_sources(schema, "array")

    if Enum.any?(sources, &Object.get(&1, "prefixItems", nil)) do
      descend(schema, [])
    else
      descend(
        schema,
        Enum.flat_map(sources, fn source -> List.wrap(Object.get(source, "items", nil)) end)
      )
    end
  end

  defp structural_sources(%__MODULE__{root: root} = schema, kind) do
    Enum.flat_map(sources(schema), fn source ->
      branches = Object.get(source, "anyOf", Object.get(source, "oneOf", []))
      matching = Enum.filter(branches, &allows?(%__MODULE__{root: root, node: &1}, kind))

      case matching do
        [one] -> [source | resolve(one, root, MapSet.new())]
        _ -> [source]
      end
    end)
  end

  defp descend(schema, []), do: %{schema | node: nil}
  defp descend(schema, [node]), do: %{schema | node: node}
  defp descend(schema, nodes), do: %{schema | node: %{"allOf" => nodes}}

  def kind(%Object{}), do: "object"
  def kind(%Number{} = value), do: if(Number.integral?(value), do: "integer", else: "number")
  def kind(value) when is_integer(value), do: "integer"
  def kind(value) when is_float(value), do: "number"
  def kind(value) when is_list(value), do: "array"
  def kind(value) when is_boolean(value), do: "boolean"
  def kind(nil), do: "null"
  def kind(value) when is_binary(value), do: "string"
  def kind(value) when is_map(value), do: "object"
end
