"""The Tacit Draft 0.10 Core reader and writer."""

from __future__ import annotations

from .errors import ErrorKind as ErrorKind
from .errors import TacitError as TacitError
from .options import DecodeOptions as DecodeOptions
from .options import EncodeOptions as EncodeOptions
from .schema import Schema as Schema
from .typer import Typer
from .value import Number as Number
from .value import Object as Object
from .value import Value as Value
from .value import parse_json as parse_json
from .value import stringify_json as stringify_json
from .writer import Writer

__all__ = [
    "DecodeOptions",
    "EncodeOptions",
    "ErrorKind",
    "Number",
    "Object",
    "Schema",
    "TacitError",
    "Value",
    "decode",
    "encode",
    "parse_json",
    "stringify_json",
]


_DEFAULT_DECODE = DecodeOptions()
_DEFAULT_ENCODE = EncodeOptions()


def decode(
    source: str, schema: Schema | Value = None, options: DecodeOptions = _DEFAULT_DECODE
) -> Value:
    """Decode Tacit using an effective schema resolved from in-memory resources."""
    resolved = (
        schema
        if isinstance(schema, Schema)
        else Schema.from_value(
            schema,
            registry=options.registry,
            draft=options.draft,
            strict=options.strict,
        )
    )
    return Typer(source, resolved).decode()


def encode(
    value: Value,
    schema: Schema | Value = None,
    options: EncodeOptions = _DEFAULT_ENCODE,
) -> str:
    """Encode an ordered value to Tacit Core."""
    resolved = (
        schema
        if isinstance(schema, Schema)
        else Schema.from_value(
            schema,
            registry=options.registry,
            draft=options.draft,
            strict=options.strict,
        )
    )
    return Writer(resolved, options).encode(value)
