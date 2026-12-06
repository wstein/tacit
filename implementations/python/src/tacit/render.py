"""Core quoting and scalar spelling."""

from typing import Literal

from .chars import BRACKET_DELIMITERS, CONDITIONAL_SEPARATORS, control, protected_space
from .errors import TacitError
from .options import EncodeOptions
from .parser import OPEN, assignments, boundary, edge_space, opening
from .schema import Effective
from .typer import literal
from .value import (
    DIGITS,
    Value,
    number_token,
    parse_json,
    quote,
    stringify_json,
)

Position = Literal["line", "member", "cell", "inline", "bracket", "assigned"]


def string(value: Value) -> bool:
    return isinstance(value, str)


def is_scalar(value: Value) -> bool:
    return not isinstance(value, (list, dict))


def header_like(text: str) -> bool:
    return text.startswith(("$schema ", "$schema: "))


def boolean_alias(text: str, schema: Effective) -> bool:
    return (
        text in ("yes", "no", "on", "off")
        and schema.allows("boolean")
        and not schema.allows("string")
    )


def json_shape(text: str) -> bool:
    try:
        parse_json(text)
    except ValueError:
        return False
    return True


def simple_word(text: str) -> bool:
    return (
        bool(text)
        and not text.startswith('"')
        and not opening(text)
        and " " not in text
        and not any(map(control, text))
    )


def needs_boundary_quote(text: str, only_unclosed: bool) -> bool:
    for index, char in enumerate(text):
        if char in OPEN and (index == 0 or text[index - 1] in " ="):
            if not only_unclosed:
                return True
            try:
                if boundary(text, index, 1) is None:
                    return True
            except TacitError:
                return True
    return False


def key_token(key: str) -> str:
    if (
        key in ("", "-", "$schema")
        or (len(key) > 1 and key.endswith(":"))
        or key.startswith(("#", '"', "[", "{", "("))
        # A quote immediately after an opener starts a quoted token in the reader.
        or any(opener + '"' in key for opener in OPEN)
        or any(char == "=" or control(char) or protected_space(char) for char in key)
    ):
        return quote(key)
    return key


def bare_token(text: str) -> bool:
    reserved = BRACKET_DELIMITERS + CONDITIONAL_SEPARATORS + '"'
    return not any(
        char in reserved or protected_space(char) or control(char) for char in text
    )


def scalar(
    value: Value, schema: Effective, options: EncodeOptions, position: Position
) -> str:
    if (
        isinstance(value, bool)
        and not schema.allows("string")
        and position != "bracket"
    ):
        if options.boolean_style == "yes-no":
            return "yes" if value else "no"
        if options.boolean_style == "on-off":
            return "on" if value else "off"
    if not isinstance(value, str):
        return stringify_json(value)
    text = value
    should_quote = (
        text in ("", "-")
        or edge_space(text)
        or text.startswith(('"', "=", "#"))
        or " #" in text
        or any(map(control, text))
        or not schema.allows("string")
        or literal(text, schema)
        or (opening(text) and schema.container())
        or (position == "member" and needs_boundary_quote(text, True))
        or (schema.allows("object") and _packed_string(text))
        or (position in ("line", "cell", "inline") and text.startswith("- "))
        or (position == "line" and header_like(text))
        or (position == "cell" and ("  " in text or needs_boundary_quote(text, False)))
        or (position == "bracket" and not bare_token(text))
        or (
            position == "assigned"
            and (" " in text or '"' in text or needs_boundary_quote(text, False))
        )
    )
    return quote(text) if should_quote else text


def _packed_string(text: str) -> bool:
    try:
        return len(assignments(text, 1)) > 1
    except TacitError:
        return False


def bracket_form(value: Value, schema: Effective, options: EncodeOptions) -> str:
    if isinstance(value, list):
        return (
            "["
            + " ".join(bracket_form(item, schema.item(), options) for item in value)
            + "]"
        )
    if isinstance(value, dict):
        pairs = [
            (key_token(key) if bare_token(key) else quote(key))
            + ": "
            + bracket_form(item, schema.property(key), options)
            for key, item in value.items()
        ]
        return "{" + ", ".join(pairs) + "}"
    if isinstance(value, str):
        unsigned = value.removeprefix("-")
        leading_zero = (
            len(unsigned) > 1 and unsigned[0] == "0" and unsigned[1] in DIGITS
        )
        if number_token(value) or leading_zero or value in ("true", "false", "null"):
            return quote(value)
    return scalar(value, schema, options, "bracket")


def text_block(value: Value, schema: Effective) -> list[str] | None:
    if not isinstance(value, str) or not schema.only("string") or edge_space(value):
        return None
    if any(control(char) and char not in "\t\n" for char in value):
        return None
    lines = value.split("\n")
    if (
        len(lines) == 1
        or lines[0].startswith("#")
        or lines[-1].startswith("#")
        or any(
            line.endswith((" ", "\t")) or line.lstrip(" ").startswith("\t")
            for line in lines
        )
    ):
        return None
    return lines
