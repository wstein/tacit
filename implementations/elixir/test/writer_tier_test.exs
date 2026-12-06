defmodule Tacit.WriterTierTest do
  use ExUnit.Case, async: false

  alias Tacit.{Formatter, JSON, Object, Schema, Writer}

  @core_options %{
    "registry" => :registry,
    "draft" => :draft,
    "schemaRef" => :schema_ref,
    "keyColon" => :key_colon,
    "booleanStyle" => :boolean_style,
    "inlineLists" => :inline_lists,
    "listSeparator" => :list_separator,
    "inlineMaps" => :inline_maps,
    "flatBrackets" => :flat_brackets,
    "markers" => :markers,
    "tables" => :tables
  }

  test "Core flat brackets do not apply the public formatter's width limit" do
    schema =
      JSON.decode!(~s({"type":"object","properties":{
        "xs":{"type":"array","items":{"type":"string"}}
      }}))

    long = String.duplicate("x", 110)
    value = %Object{entries: [{"xs", [long, "y"]}]}
    options = [flat_brackets: true]

    core = Writer.encode!(value, schema, options)
    public = Tacit.encode!(value, schema, options)
    assert core == "xs [#{long} y]\n"
    assert public == "xs\n  #{long}\n  y\n"
    assert Tacit.decode!(core, schema) == value
    assert Tacit.decode!(public, schema) == value
  end

  test "Core bytes and round trips do not invoke the formatter" do
    Code.ensure_loaded!(Formatter)
    tracer = spawn(fn -> forward_traces([]) end)
    session = :trace.session_create(:core_writer_test, tracer, [])

    try do
      assert :trace.function(session, {Formatter, :_, :_}, true, [:local]) > 0
      :trace.process(session, self(), true, [:call])

      settings =
        Path.expand("../../../spec/format-options.json", __DIR__)
        |> File.read!()
        |> JSON.decode!()
        |> Object.get("settings", %Object{})

      core_options =
        Enum.filter(@core_options, fn {key, _} ->
          case Object.get(settings, key, nil) do
            nil -> true
            setting -> Object.get(setting, "tier", nil) == "core"
          end
        end)
        |> Map.new()

      cases =
        for file <-
              Path.wildcard(
                Path.expand("../../../conformance/{cases,draft-0.10}/*.json", __DIR__)
              ),
            fixture <- JSON.decode!(File.read!(file)),
            Object.get(fixture, "diagnostic", nil) == nil,
            Object.get(fixture, "writerTier", nil) != "formatter",
            opts = Object.get(fixture, "options", %Object{}),
            Enum.all?(opts.entries, &Map.has_key?(core_options, elem(&1, 0))) do
          fixture
        end

      assert length(cases) > 100

      Enum.each(cases, fn fixture ->
        value = Object.get(fixture, "value", nil)
        schema = Object.get(fixture, "schema", nil)
        schema = if schema == "meta-light", do: Schema.meta_light(), else: schema
        options = Object.get(fixture, "options", %Object{}).entries

        options =
          Enum.map(options, fn {key, value} ->
            {Map.fetch!(core_options, key), core_option(key, value)}
          end)

        base = Object.get(fixture, "baseText", nil)
        expected = base || Object.get(fixture, "text", nil)
        name = Object.get(fixture, "name", "")
        if base, do: assert(is_binary(Object.get(fixture, "baseTextReason", nil)), name)
        text = Writer.encode!(value, schema, options)
        if expected, do: assert(text == expected, name)
        if options == [], do: assert(Tacit.encode!(value, schema) == text, name)
        assert JSON.encode!(Tacit.decode!(text, schema, options)) == JSON.encode!(value), name
      end)

      assert formatter_calls(session, tracer) == []

      # Positive control so an inactive trace cannot make the test pass.
      Formatter.encode!("example", nil, [])
      assert formatter_calls(session, tracer) != []
    after
      :trace.session_destroy(session)
      send(tracer, :stop)
    end
  end

  defp core_option("keyColon", value), do: String.to_existing_atom(value)
  defp core_option("listSeparator", value), do: String.to_existing_atom(value)

  defp core_option("booleanStyle", value),
    do: value |> String.replace("-", "_") |> String.to_existing_atom()

  defp core_option(_, value), do: value

  defp formatter_calls(session, tracer) do
    ref = :trace.delivered(session, self())
    assert_receive {:trace_delivered, _, ^ref}, 1_000
    send(tracer, {:calls, self()})
    assert_receive {:formatter_calls, calls}, 1_000
    calls
  end

  defp forward_traces(calls) do
    receive do
      {:trace, _, :call, call} ->
        forward_traces([call | calls])

      {:calls, pid} ->
        send(pid, {:formatter_calls, calls})
        forward_traces([])

      :stop ->
        :ok
    end
  end
end
