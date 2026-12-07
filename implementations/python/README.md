# Tacit for Python

This Python 3.11+ port targets the shared corpus at Tacit Draft 0.10
`v0.10.0-rc1`. Its standard-library runtime reads schema-directed Tacit and
writes Base, Core, and full formatter layouts.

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

## Full formatter

Use `FormatterOptions` to opt in to full layouts when encoding.
Existing calls with `EncodeOptions` retain the Core layout and its
two-space tables. `format` always uses the full formatter.

```py
from tacit import FormatConfig, FormatterOptions, format

options = FormatterOptions(
    schema_format=True,
    format_config=FormatConfig(
        {"defaults": {"lineWidth": 80}, "paths": {"/tags": "inline"}}
    ),
    positional=False,
)
text = format(
    "tags:\n  admin\n  dev\n",
    {"properties": {"tags": {"type": "array", "items": {"type": "string"}}}},
    options,
)
assert text == "tags admin dev\n"
```

The precedence is explicit options, then the selected sidecar, then
the schema's opt-in `x-tacit-format` annotation. Per-path layouts
and local positional annotations apply to their targeted values.
`lineWidth` counts code points. List wrapping and table alignment use generated display-width data.

```sh
tacit-py format SCHEMA FILE --schema-format --format-config STYLE.json
tacit-py format FILE_WITH_SCHEMA_HEADER --format-config STYLE.json
tacit-py encode SCHEMA DATA.json --format-config STYLE.json
```

The formatter retains the schema header and source comments. An
inline comment may move immediately above the value it describes.
If reattaching comments would alter the decoded value or comment
order, `format` returns the original text. The CLI warns on stderr.

Run `python -m pip install -e '.[dev]'`, `ruff check`, `ruff format
--check`, `mypy --strict src`, and `pytest` from this directory. The shared
tests assert every decoded value and diagnostic, round-trip every success
case, and compare exact bytes for applicable Base, Core, and full formatter fixtures.
`patternProperties` implements the portable ECMAScript Unicode-mode
subset. Invalid patterns and expressions outside that subset report a
schema diagnostic at the pattern's JSON Pointer.
