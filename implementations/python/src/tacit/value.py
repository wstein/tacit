"""Ordered values and JSON interchange with lossless number lexemes."""

import json
from dataclasses import dataclass
from decimal import Decimal
from typing import TypeAlias, cast

DIGITS = "0123456789"


def number_token(text: str) -> bool:
    """Recognize exactly a JSON number without converting its value."""
    end = len(text)
    index = int(text.startswith("-"))
    if index == end or text[index] not in DIGITS:
        return False
    if text[index] == "0":
        index += 1
    else:
        while index < end and text[index] in DIGITS:
            index += 1
    if index < end and text[index] == ".":
        index += 1
        start = index
        while index < end and text[index] in DIGITS:
            index += 1
        if start == index:
            return False
    if index < end and text[index] in "eE":
        index += 1
        if index < end and text[index] in "+-":
            index += 1
        start = index
        while index < end and text[index] in DIGITS:
            index += 1
        if start == index:
            return False
    return index == end


@dataclass(frozen=True, slots=True)
class Number:
    """The exact source spelling of a JSON number."""

    source: str

    def __post_init__(self) -> None:
        if not number_token(self.source):
            raise ValueError(f"invalid number: {self.source!r}")

    def __str__(self) -> str:
        return self.source

    def __int__(self) -> int:
        return int(self.to_decimal())

    def __float__(self) -> float:
        return float(self.source)

    def to_decimal(self) -> Decimal:
        return Decimal(self.source)

    def is_integer(self) -> bool:
        # Keep the exponent out of Decimal's finite range when testing integrality.
        mantissa, _, exponent = self.source.lower().partition("e")
        whole, _, fraction = mantissa.removeprefix("-").partition(".")
        digits = (whole + fraction).rstrip("0")
        if not digits:
            return True
        shift = len(digits) - len(whole)
        magnitude = exponent.lstrip("+-").lstrip("0") or "0"
        if len(magnitude) > len(str(abs(shift))) + 1:
            return not exponent.startswith("-")
        normalized = int(magnitude)
        return (-normalized if exponent.startswith("-") else normalized) >= shift


Value: TypeAlias = "None | bool | Number | str | list[Value] | dict[str, Value]"
Object: TypeAlias = dict[str, Value]


def object_pairs(pairs: list[tuple[str, Value]]) -> Object:
    result: Object = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def _invalid_constant(constant: str) -> Value:
    raise ValueError(f"invalid JSON constant {constant}")


def surrogate(char: str) -> bool:
    return 0xD800 <= ord(char) <= 0xDFFF


def has_surrogate(text: str) -> bool:
    return not text.isascii() and any(map(surrogate, text))


def _validate_json_strings(value: Value) -> None:
    if isinstance(value, str):
        if has_surrogate(value):
            raise ValueError("unpaired surrogate in JSON string")
    elif isinstance(value, dict):
        for key, child in value.items():
            _validate_json_strings(key)
            _validate_json_strings(child)
    elif isinstance(value, list):
        for child in value:
            _validate_json_strings(child)


def parse_json(source: str) -> Value:
    value = cast(
        Value,
        json.loads(
            source,
            parse_int=Number,
            parse_float=Number,
            parse_constant=_invalid_constant,
            object_pairs_hook=object_pairs,
        ),
    )
    _validate_json_strings(value)
    return value


def quote(value: str) -> str:
    if has_surrogate(value):
        raise ValueError("unpaired surrogate in JSON string")
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


def stringify_json(value: Value) -> str:
    if isinstance(value, Number):
        return value.source
    if isinstance(value, str):
        return quote(value)
    if isinstance(value, dict):
        return (
            "{"
            + ",".join(
                quote(key) + ":" + stringify_json(child) for key, child in value.items()
            )
            + "}"
        )
    if isinstance(value, list):
        return "[" + ",".join(map(stringify_json, value)) + "]"
    return json.dumps(value, allow_nan=False)
