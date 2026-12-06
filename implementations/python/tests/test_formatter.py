import pytest
from corpus import ROOT, fixture_options, fixture_schema, mapping, string

from tacit import (
    FormatConfig,
    FormatterOptions,
    Object,
    decode,
    encode,
    parse_json,
    stringify_json,
)


def exact_cases():
    for directory in ("cases", "draft-0.10"):
        for path in sorted((ROOT / "conformance" / directory).glob("*.json")):
            cases = parse_json(path.read_text(encoding="utf-8"))
            assert isinstance(cases, list), path
            for raw in cases:
                case = mapping(raw)
                if "value" in case and "text" in case:
                    yield pytest.param(case, id=string(case["name"]))


def formatter_options(settings: Object) -> FormatterOptions:
    core = fixture_options(settings)
    config = settings.get("formatConfig")
    return FormatterOptions(
        registry=core.registry,
        draft=core.draft,
        strict=core.strict,
        format_config=FormatConfig(config) if config is not None else None,
        schema_format=bool(settings.get("schemaFormat")),
        compact=settings.get("compact"),
        inline_lists=core.inline_lists if "inlineLists" in settings else None,
        inline_maps=core.inline_maps if "inlineMaps" in settings else None,
        flat_brackets=core.flat_brackets,
        tables=core.tables if "tables" in settings else None,
        markers=core.markers if "markers" in settings else None,
        comments=settings.get("comments"),
        positional=settings.get("positional"),
        boolean_style=core.boolean_style if "booleanStyle" in settings else None,
        key_colon=core.key_colon if "keyColon" in settings else None,
        list_separator=core.list_separator if "listSeparator" in settings else None,
        list_width=int(settings["listWidth"]) if "listWidth" in settings else None,
        line_width=int(settings["lineWidth"]) if "lineWidth" in settings else None,
        schema_ref=core.schema_ref,
    )


@pytest.mark.parametrize("case", list(exact_cases()))
def test_exact_formatter_output(case):
    settings = mapping(case.get("options", {}))
    core = fixture_options(settings)
    schema = fixture_schema(case.get("schema"), core)
    options = formatter_options(settings)
    value = case["value"]
    rendered = encode(value, schema, options)
    assert rendered == case["text"]
    assert stringify_json(decode(rendered, schema)) == stringify_json(value)


@pytest.mark.parametrize("layout", ["named", "positional"])
def test_object_only_path_layout_does_not_disable_inline_list(layout):
    value = {"tags": ["admin", "dev"]}
    schema = {
        "type": "object",
        "properties": {"tags": {"type": "array", "items": {"type": "string"}}},
    }
    options = FormatterOptions(
        inline_lists=True, format_config=FormatConfig({"paths": {"/tags": layout}})
    )

    assert encode(value, schema, options) == "tags admin dev\n"


@pytest.mark.parametrize(
    ("value", "schema", "expected"),
    [
        (
            {"x": "hello"},
            {"type": "object", "properties": {"x": {"type": "integer"}}},
            'x "hello"\n',
        ),
        (
            {"outer": {"x": ["hello"]}},
            {
                "type": "object",
                "properties": {"outer": {"$ref": "#/$defs/row"}},
                "$defs": {
                    "row": {
                        "type": "object",
                        "properties": {
                            "x": {"type": "array", "items": {"type": "integer"}}
                        },
                    }
                },
            },
            'outer\n  x\n    "hello"\n',
        ),
    ],
)
def test_bracket_preference_falls_back_when_quoted_values_need_type_override(
    value, schema, expected
):
    options = FormatterOptions(
        format_config=FormatConfig({"defaults": {"inlineContainers": "bracketed"}})
    )
    text = encode(value, schema, options)
    assert text == expected
    assert decode(text, schema) == value


def test_overwide_ragged_matrix_falls_back_to_marked_rows():
    value = parse_json("[[1],[2,3]]")
    schema = {"type": "array", "items": {"type": "array", "items": {"type": "integer"}}}

    fitting = encode(value, schema, FormatterOptions(line_width=4))
    narrow = encode(value, schema, FormatterOptions(line_width=3))

    assert fitting == "1\n2  3\n"
    assert narrow == "-\n  1\n-\n  2\n  3\n"
    assert decode(narrow, schema) == value


@pytest.mark.parametrize("key", ['a("b', 'a["b', 'a{"b'])
@pytest.mark.parametrize("tables", [False, True])
def test_keys_with_quote_after_opener_fall_back_to_quoted_key_lines(key, tables):
    schema = {
        "type": "array",
        "items": {"type": "object", "additionalProperties": {"type": "string"}},
    }
    value = [{key: "r", "zz": "q"}]

    text = encode(value, schema, FormatterOptions(tables=tables, flat_brackets=True))

    assert text == stringify_json(key) + " r\nzz q\n"
    assert decode(text, schema) == value


@pytest.mark.parametrize("compact", [False, True])
def test_flat_table_with_multiword_last_cell_quotes_in_compact_mode(compact):
    schema = {"type": "array", "items": {"type": "object"}}
    value = parse_json('[{"id":1,"note":"gift wrap"}]')

    text = encode(value, schema, FormatterOptions(tables=True, compact=compact))

    cell = '"gift wrap"' if compact else "gift wrap"
    assert text == "id  note\n1   " + cell + "\n"
    assert decode(text, schema) == value


@pytest.mark.parametrize("compact", [False, True])
def test_scalar_rows_quote_multiword_cells_in_compact_mode(compact):
    schema = {"type": "array", "items": {"type": "array", "items": {"type": "string"}}}
    value = [["item", "gift wrap"]]

    text = encode(value, schema, FormatterOptions(compact=compact))

    cell = '"gift wrap"' if compact else "gift wrap"
    assert text == "item  " + cell + "\n"
    assert decode(text, schema) == value


def test_core_does_not_dispatch_to_formatter(monkeypatch):
    from tacit import EncodeOptions, formatter

    def unexpected_formatter(*args):
        pytest.fail("Core writer called the formatter")

    monkeypatch.setattr(formatter.Formatter, "encode", unexpected_formatter)
    assert encode({"a": "x"}, {}, EncodeOptions()) == "a x\n"
