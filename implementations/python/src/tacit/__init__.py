"""The Tacit Draft 0.10 Core reader and writer."""

from __future__ import annotations

from .errors import ErrorKind as ErrorKind
from .errors import TacitError as TacitError
from .format_config import FormatConfig as FormatConfig
from .format_config import FormatConfigError as FormatConfigError
from .format_config import FormatterOptions as FormatterOptions
from .formatter import encode_full, format_full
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
    "FormatConfig",
    "FormatConfigError",
    "FormatterOptions",
    "Number",
    "Object",
    "Schema",
    "TacitError",
    "Value",
    "decode",
    "encode",
    "format",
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
    options: EncodeOptions | FormatterOptions = _DEFAULT_ENCODE,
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
    if isinstance(options, FormatterOptions):
        return encode_full(value, resolved, options)
    return Writer(resolved, options).encode(value)


_DEFAULT_FORMATTER = FormatterOptions()


def format(
    source: str,
    schema: Schema | Value = None,
    options: FormatterOptions = _DEFAULT_FORMATTER,
) -> str:
    """Format Tacit while preserving its header and source comments."""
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
    return format_full(source, resolved, options)
