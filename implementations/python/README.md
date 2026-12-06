# Tacit Core for Python

This Python 3.11+ port targets the shared corpus at Tacit Draft 0.10
`v0.10.0-rc1`. Its standard-library runtime reads schema-directed Tacit and
writes Base and Core layouts.

```py
from tacit import DecodeOptions, Number, decode, encode

schema = {"type": "object", "properties": {"zip": {"type": "string"}}}
value = decode("zip 01234\n", schema, DecodeOptions(strict=True))
assert value == {"zip": "01234"}
assert encode(value, schema) == "zip 01234\n"

assert decode("-0") == Number("-0")
```

- `decode(source, schema, options)` returns a `Value`. `encode(value, schema,
  options)` preserves dictionary insertion order and uses LF line endings.
- Values are `None`, `bool`, `Number`, `str`, `list`, or a `dict` with
  string keys. `Number.source` preserves the input lexeme exactly and
  `int(number)`, `float(number)`, and `number.to_decimal()` convert it.
- `parse_json` and `stringify_json` provide exact JSON interchange.
- A schema can be supplied as a value or resolved once with
  `Schema.from_value(value, registry=…, draft=…, strict=…)`. A registry
  sequence accepts documents and `[URI, document]` or `[alias, URI]` entries.
  `Schema.meta_light()` uses the generated bundled schema.
- `TacitError` exposes `kind`, `detail`, `line`, `column`, and
  `schema_pointer`. Lines and Unicode code-point columns are 1-based when
  supplied. Schema diagnostics carry a JSON Pointer.
- `EncodeOptions` supports `key_colon`, `boolean_style`, `list_separator`,
  `markers`, `tables`, `flat_brackets`, `inline_lists`, `inline_maps` and
  `schema_ref`. The table writer uses exactly two ASCII spaces between cells.

```sh
python -m pip install -e .
python -m tacit decode SCHEMA FILE --strict
tacit-py encode SCHEMA FILE --inline-lists
```

The CLI reads JSON and Tacit schemas. Pass `--registry DIR` to supply
`*.schema.json` or `*.schema.tacit` files, and `--draft D` for schemas that
omit a draft. The library takes resource values in memory.

Run `python -m pip install -e '.[dev]'`, `ruff check`, `ruff format
--check`, `mypy --strict src`, and `pytest` from this directory. The shared
tests assert every decoded value and diagnostic, round-trip every success
case, and compare exact bytes for applicable Base and Core fixtures.
`patternProperties` uses Python's regular expression engine, whose
syntax differs from JavaScript's for some patterns.
