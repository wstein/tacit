import pytest
from corpus import ROOT, mapping, string

from tacit import FormatterOptions, Schema, format, parse_json
from tacit.format_comments import decode_layout, restore_comments

PERSON = parse_json(
    '{"type":"object","properties":{"name":{"type":"string"},'
    '"address":{"type":"object","properties":{"city":{"type":"string"}}},'
    '"tags":{"type":"array","items":{"type":"string"}},"bio":{"type":"string"}}}'
)


@pytest.mark.parametrize(
    ("source", "expected"),
    [
        ("input", "text"),
        ("multilineInput", "multilineText"),
        ("scalarRowsInput", "scalarRowsText"),
    ],
)
def test_shared_comments_survive_formatting_and_a_second_pass(source, expected):
    path = ROOT / "implementations/fixtures/format-comments.json"
    fixture = mapping(parse_json(path.read_text(encoding="utf-8")))
    source = string(fixture[source])
    text = string(fixture[expected])
    assert format(source, PERSON) == text
    assert format(text, PERSON) == text


def test_compact_packing_keeps_comment_boundaries():
    source = "# start\na: x\n# before b\nb: y\nc: z\n# end\n"
    expected = "# start\na x\n# before b\nb y\nc z\n# end\n"
    opts = FormatterOptions(compact=True)
    assert format(source, {"type": "object"}, opts) == expected
    assert format(expected, {"type": "object"}, opts) == expected


def test_table_alignment_keeps_comments_with_their_rows():
    schema = parse_json(
        '{"type":"array","items":{"type":"object","properties":'
        '{"n":{"type":"string"},"score":{"type":"integer"}}}}'
    )
    source = "# heading\nn  score\n東京  1\n# next row\nx  2\n# end\n"
    expected = "# heading\nn     score\n東京  1\n# next row\nx     2\n# end\n"
    opts = FormatterOptions(tables=True)
    assert format(source, schema, opts) == expected
    assert format(expected, schema, opts) == expected


@pytest.mark.parametrize(
    "source",
    [
        "# Example\n# First field\n# handwritten\na x\n",
        "# handwritten\n# Example\n# First field\na x\n",
    ],
)
def test_generated_comments_are_reused_without_reordering(source):
    schema = {
        "type": "object",
        "title": "Example",
        "properties": {"a": {"type": "string", "title": "First field"}},
    }
    assert format(source, schema, FormatterOptions(comments=True)) == source


def test_unsafe_reattachment_is_rejected():
    schema = Schema.from_value({"type": "string"})
    value, layout = decode_layout("# start\nAda\n", schema)
    assert restore_comments("Mallory\n", value, layout, schema) is None


def test_public_formatter_retains_original_source_if_reattachment_fails(monkeypatch):
    from tacit import formatter

    source = "# keep trailing whitespace  \r\nname: Anna"
    monkeypatch.setattr(formatter, "restore_comments", lambda *args: None)
    warning = []
    opts = FormatterOptions(on_comment_fallback=lambda: warning.append(True))
    assert format(source, PERSON, opts) == source
    assert warning == [True]


def test_comment_on_positional_field_keeps_its_named_line():
    schema = parse_json(
        '{"type":"object","properties":{"address":{"type":"object",'
        '"x-tacit-positional":["zip","city"],'
        '"properties":{"zip":{"type":"string"},"city":{"type":"string"}}}}}'
    )
    source = "address\n    zip: 10115\n    # where they live\n    city: Berlin\n"
    expected = "address\n  zip 10115\n  # where they live\n  city Berlin\n"
    opts = FormatterOptions(positional=True)
    assert format(source, schema, opts) == expected
    assert format(expected, schema, opts) == expected
