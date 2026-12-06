"""Shared fixture validation and Core writer tier selection."""

import json
from pathlib import Path
from typing import Literal, cast

from tacit import EncodeOptions, Number, Object, Schema, Value

ROOT = Path(__file__).resolve().parents[3]
FORMAT = json.loads(
    (ROOT / "implementations/python/src/tacit/_format_options.json").read_text(
        encoding="utf-8"
    )
)
SETTINGS = FORMAT["settings"]
TIERS = {key: setting["tier"] for key, setting in SETTINGS.items()}
if unknown := set(TIERS.values()) - {"core", "formatter"}:
    raise ValueError(f"unknown generated writer tiers: {unknown!r}")

LiteralKeyColon = Literal["omit", "maps", "prefer"]
LiteralBoolean = Literal["true-false", "yes-no", "on-off"]
LiteralList = Literal["auto", "space", "comma"]

_EXTRAS = {
    "registry": list,
    "draft": str,
    "strict": bool,
    "schemaRef": str,
    "flatBrackets": bool,
    "schemaFormat": bool,
    "compact": bool,
    "listWidth": Number,
}


def mapping(value: Value) -> Object:
    if not isinstance(value, dict):
        raise TypeError("expected an object")
    return value


def string(value: Value) -> str:
    if not isinstance(value, str):
        raise TypeError("expected a string")
    return value


def _validate_setting(key: str, value: Value) -> None:
    setting = SETTINGS[key]
    if setting["type"] == "boolean":
        valid = isinstance(value, bool)
    elif setting["type"] == "string":
        valid = isinstance(value, str) and value in setting["enum"]
    elif setting["type"] == "integer":
        valid = (
            isinstance(value, Number)
            and value.is_integer()
            and setting.get("minimum", 0)
            <= int(value)
            <= setting.get("maximum", float("inf"))
        )
    else:
        raise ValueError(f"unknown option type {setting['type']!r}")
    if not valid:
        raise ValueError(f"invalid value for option {key!r}: {value!r}")


def format_defaults(config: Object) -> Object:
    if unsupported := config.keys() - {"profile", "defaults", "paths"}:
        raise ValueError(f"unknown format config members: {unsupported!r}")
    if config.get("profile", FORMAT["defaultProfile"]) not in FORMAT["profiles"]:
        raise ValueError("unknown format profile")
    paths = mapping(config.get("paths", {}))
    for path, layout in paths.items():
        if not (path == "" or path.startswith("/")):
            raise ValueError(f"not a JSON Pointer: {path!r}")
        if isinstance(layout, str) and layout in FORMAT["layouts"]:
            continue
        if (
            not isinstance(layout, dict)
            or not layout
            or layout.keys() - set(FORMAT["localSettings"])
        ):
            raise ValueError(f"unknown format path layout {layout!r}")
        for key, value in layout.items():
            _validate_setting(key, value)
    defaults = mapping(config.get("defaults", {}))
    for key, value in defaults.items():
        if key not in TIERS:
            raise ValueError(f"unknown formatter default {key!r}")
        _validate_setting(key, value)
    return defaults


def fixture_options(options: Object) -> EncodeOptions:
    defaults = format_defaults(mapping(options.get("formatConfig", {})))
    for key, value in options.items():
        if key in TIERS:
            _validate_setting(key, value)
        elif key in _EXTRAS:
            if not isinstance(value, _EXTRAS[key]):
                raise ValueError(f"invalid value for option {key!r}: {value!r}")
            if key == "listWidth" and (
                not isinstance(value, Number)
                or not value.is_integer()
                or int(value) < 1
            ):
                raise ValueError("invalid listWidth")
        elif key != "formatConfig":
            raise ValueError(f"unknown option {key!r}")
    merged = defaults | options
    registry = merged.get("registry", [])
    assert isinstance(registry, list)
    return EncodeOptions(
        registry=registry,
        draft=string(merged.get("draft", "")),
        strict=bool(merged.get("strict")),
        key_colon=cast(
            "LiteralKeyColon", merged.get("keyColon", SETTINGS["keyColon"]["default"])
        ),
        boolean_style=cast(
            "LiteralBoolean",
            merged.get("booleanStyle", SETTINGS["booleanStyle"]["default"]),
        ),
        list_separator=cast(
            "LiteralList",
            merged.get("listSeparator", SETTINGS["listSeparator"]["default"]),
        ),
        markers=bool(merged.get("markers", SETTINGS["markers"]["default"])),
        inline_lists=bool(merged.get("inlineLists")),
        inline_maps=bool(merged.get("inlineMaps")),
        tables=bool(merged.get("tables", SETTINGS["tables"]["default"])),
        flat_brackets=bool(merged.get("flatBrackets")),
        schema_ref=string(merged["schemaRef"]) if "schemaRef" in merged else None,
    )


def fixture_schema(value: Value, options: EncodeOptions) -> Schema:
    if value == "meta-light":
        return Schema.meta_light()
    return Schema.from_value(
        value, registry=options.registry, draft=options.draft, strict=options.strict
    )


def core_text(case: Object, options: Object) -> str | None:
    tier = case.get("writerTier", "core")
    if tier not in ("core", "formatter"):
        raise ValueError(f"unknown fixture writer tier {tier!r}")
    if "baseText" in case:
        if not string(case.get("baseTextReason")):
            raise ValueError("baseText needs a reason")
        return string(case["baseText"])
    config = mapping(options.get("formatConfig", {}))
    if (
        tier == "formatter"
        or options.keys() & {"schemaFormat", "compact", "listWidth"}
        or config.get("profile", "default") != "default"
        or config.get("paths")
        or any(
            TIERS.get(key) == "formatter"
            for key in options.keys() | mapping(config.get("defaults", {})).keys()
        )
    ):
        return None
    return string(case["text"]) if "text" in case else None


def assert_diagnostic_shape(expected: Object) -> None:
    kind = expected.get("kind")
    if kind == "schema":
        if not isinstance(expected.get("schemaPointer"), str):
            raise ValueError("a schema diagnostic requires a JSON Pointer")
    elif kind in ("syntax", "type"):
        line = expected.get("line")
        if not isinstance(line, Number) or not line.is_integer() or int(line) < 1:
            raise ValueError("a syntax or type diagnostic requires a positive line")
    else:
        raise ValueError("a diagnostic requires a known kind")
    if "column" in expected:
        column = expected["column"]
        if not isinstance(column, Number) or not column.is_integer() or int(column) < 1:
            raise ValueError("diagnostic columns must be positive integers")
