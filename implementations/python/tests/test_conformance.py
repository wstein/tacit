import pytest
from corpus import (
    ROOT,
    assert_diagnostic_shape,
    core_text,
    fixture_options,
    fixture_schema,
    mapping,
    string,
)

from tacit import Object, TacitError, decode, encode, parse_json, stringify_json
from tacit._meta_light import META_LIGHT


def _fixtures():
    for directory in ("cases", "draft-0.10"):
        for path in sorted((ROOT / "conformance" / directory).glob("*.json")):
            cases = parse_json(path.read_text(encoding="utf-8"))
            assert isinstance(cases, list), path
            for raw in cases:
                case = mapping(raw)
                yield pytest.param(case, id=string(case["name"]))


@pytest.mark.parametrize("case", list(_fixtures()))
def test_shared_fixture(case: Object):
    settings = mapping(case.get("options", {}))
    options = fixture_options(settings)
    source = string(case.get("input", case.get("text")))
    if "diagnostic" in case:
        expected = mapping(case["diagnostic"])
        assert_diagnostic_shape(expected)
        with pytest.raises(TacitError) as raised:
            schema = fixture_schema(case.get("schema"), options)
            decode(source, schema, options)
        error = raised.value
        assert error.kind == expected["kind"]
        if error.kind == "schema":
            assert error.schema_pointer == expected["schemaPointer"]
        else:
            assert str(error.line) == str(expected["line"])
            if "column" in expected:
                assert str(error.column) == str(expected["column"])
        return

    assert "value" in case, "success fixture requires an expected value"
    schema = fixture_schema(case.get("schema"), options)
    expected_value = stringify_json(case["value"])
    decoded = decode(source, schema, options)
    assert stringify_json(decoded) == expected_value
    if case.get("readerOnly") is True:
        return
    output = encode(case["value"], schema, options)
    assert stringify_json(decode(output, schema, options)) == expected_value
    text = core_text(case, settings)
    if text is not None:
        assert output == text


def test_bundled_lite_schema_is_byte_identical():
    path = ROOT / "implementations/ruby/lib/meta_light.schema.json"
    assert META_LIGHT.encode("utf-8") == path.read_bytes()


@pytest.mark.parametrize("line", [": hello\n", ":: hello\n"])
def test_one_character_colon_key(line: str):
    value = decode(line)
    assert value == {":": "hello"}
    assert encode(value) == ": hello\n"


def test_one_character_colon_in_a_bare_inline_map():
    schema = {"type": "object", "properties": {"outer": {"type": "object"}}}
    assert decode("outer : hello\n", schema) == {"outer": {":": "hello"}}
