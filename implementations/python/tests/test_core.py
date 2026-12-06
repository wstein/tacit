import pytest

from tacit import (
    EncodeOptions,
    Number,
    TacitError,
    decode,
    encode,
    parse_json,
    stringify_json,
)


def test_nested_shapes_select_own_separator_modes():
    assert stringify_json(decode("outer [[1, 2] [New York, Paris]]\n")) == (
        '{"outer":[[1,2],["New York","Paris"]]}'
    )


def test_flat_brackets_take_precedence_over_inline_forms():
    schema = {
        "type": "object",
        "properties": {
            "tags": {"type": "array", "items": {"type": "string"}},
            "address": {"type": "object"},
        },
    }
    value = parse_json(
        '{"tags":["admin","dev"],"address":{"zip":"01000","city":"Berlin"}}'
    )
    options = EncodeOptions(flat_brackets=True, inline_lists=True, inline_maps=True)
    assert (
        encode(value, schema, options)
        == "tags [admin dev]\naddress {zip: 01000, city: Berlin}\n"
    )


def test_table_precedes_marker_requests():
    schema = {"type": "array", "items": {"type": "object"}}
    value = parse_json('[{"sku":"X","qty":10},{"sku":"YYY","qty":1}]')
    options = EncodeOptions(tables=True, markers=True)
    assert encode(value, schema, options) == "sku  qty\nX  10\nYYY  1\n"


def test_integer_conversion_uses_exact_lexeme():
    value = Number("123456789012345678901234567890.00")
    assert str(value) == "123456789012345678901234567890.00"
    assert int(value) == 123456789012345678901234567890


def test_integer_check_uses_normalized_exponent():
    zeros = "0" * 4800
    assert Number("1e" + zeros + "1").is_integer()
    assert Number("0.1e+" + zeros + "1").is_integer()
    assert Number("10e-" + zeros + "1").is_integer()
    assert not Number("1e-" + zeros + "1").is_integer()
    assert Number("1e-" + zeros).is_integer()


def test_twenty_thousand_keys_preserve_order_and_reject_duplicate():
    count = 20_000
    source = "".join(f"k{index} v\n" for index in range(count))
    decoded = decode(source)
    assert isinstance(decoded, dict)
    assert len(decoded) == count
    assert list(decoded) == [f"k{index}" for index in range(count)]
    with pytest.raises(TacitError) as raised:
        decode(source + "k1 duplicate\n")
    assert (raised.value.kind, raised.value.line) == ("syntax", count + 1)


def test_quoted_named_tail_keeps_nested_commas_local():
    schema = parse_json(
        '{"type":"object","properties":{"address":{"type":"object",'
        '"x-tacit-positional":["zip","city"],"properties":{"zip":{"type":"string"},'
        '"city":{"type":"string"},"geo  point":{"type":"array","items":{"type":"integer"}}}}}}'
    )
    value = decode('address 10115 "Berlin = Mitte" "geo  point"=[1, 2]\n', schema)
    assert value == {
        "address": {
            "zip": "10115",
            "city": "Berlin = Mitte",
            "geo  point": [Number("1"), Number("2")],
        }
    }


@pytest.mark.parametrize(
    "source",
    [
        r'"\uD800"',
        r'a ["\uDC00"]',
        r'"\uD800" hello',
        "# comment \ud800",
    ],
)
def test_decode_rejects_unpaired_surrogates(source):
    with pytest.raises(TacitError) as raised:
        decode(source)
    assert (raised.value.kind, raised.value.line) == ("syntax", 1)


@pytest.mark.parametrize(
    "value",
    [
        "\ud800",
        {"\udc00": "hello"},
        ["hello", {"name": "\ud800"}],
    ],
)
def test_encode_rejects_unpaired_surrogates(value):
    with pytest.raises(TacitError, match="unpaired surrogate") as raised:
        encode(value)
    assert raised.value.kind == "type"


@pytest.mark.parametrize("source", [r'"\uD800"', r'{"\uDC00":1}', r'["\uD800"]'])
def test_json_interchange_rejects_unpaired_surrogates(source):
    with pytest.raises(ValueError, match="unpaired surrogate"):
        parse_json(source)
    with pytest.raises(ValueError, match="unpaired surrogate"):
        stringify_json("\udc00")


def test_surrogate_pair_escape_decodes_to_single_unicode_scalar():
    assert decode(r'"\uD83D\uDE00"') == "😀"
    assert parse_json(r'"\uD83D\uDE00"') == "😀"
    assert stringify_json("😀").encode("utf-8") == b'"\xf0\x9f\x98\x80"'
