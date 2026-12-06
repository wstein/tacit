"""Validation and precedence for Draft 0.10 formatter options."""

from collections.abc import Callable, Mapping
from dataclasses import dataclass, field, replace
from types import MappingProxyType
from typing import Literal, cast

from ._format_data import FORMAT_DATA
from .options import DecodeOptions, EncodeOptions
from .schema import Effective, pointer_escape
from .value import Number, Value, parse_json, quote

Path = tuple[str, ...]
Setting = bool | int | str


def _format_fields() -> tuple[
    dict[str, Value], dict[str, Value], list[Value], list[Value]
]:
    fields = parse_json(FORMAT_DATA)
    assert isinstance(fields, dict)
    settings, layouts = fields["settings"], fields["layouts"]
    profiles, local = fields["profiles"], fields["localSettings"]
    assert isinstance(settings, dict) and isinstance(layouts, dict)
    assert isinstance(profiles, list) and isinstance(local, list)
    return settings, layouts, profiles, local


_SETTINGS, _LAYOUTS, _PROFILES, _LOCAL = _format_fields()

KeyColon = Literal["omit", "maps", "prefer"]
BooleanStyle = Literal["true-false", "yes-no", "on-off"]
Separator = Literal["auto", "space", "comma"]


class FormatConfigError(ValueError):
    """Invalid formatter setting or layout."""

    def __init__(self, detail: str) -> None:
        super().__init__("format config: " + detail)


def _pointer(value: str) -> Path:
    if value == "":
        return ()
    if not value.startswith("/") or any(
        char == "~" and value[index + 1 : index + 2] not in ("0", "1")
        for index, char in enumerate(value)
    ):
        raise FormatConfigError("invalid JSON Pointer " + quote(value))
    return tuple(
        segment.replace("~1", "/").replace("~0", "~")
        for segment in value[1:].split("/")
    )


def _object(value: object, field: str) -> Mapping[str, object]:
    if not isinstance(value, dict) or not all(isinstance(key, str) for key in value):
        raise FormatConfigError(field + " must be an object")
    return cast(Mapping[str, object], value)


def _setting(key: str, value: object) -> Setting:
    definition = _SETTINGS.get(key)
    if not isinstance(definition, dict):
        raise FormatConfigError("unsupported defaults key " + quote(key))
    kind = definition.get("type")
    if kind == "boolean":
        if not isinstance(value, bool):
            raise FormatConfigError(key + " must be a boolean")
        return value
    if kind == "string":
        choices = definition.get("enum")
        assert isinstance(choices, list)
        if not isinstance(value, str) or value not in choices:
            raise FormatConfigError(
                key
                + " must be one of "
                + ", ".join(sorted(str(item) for item in choices))
            )
        return value
    if kind == "integer":
        maximum = definition["maximum"]
        assert isinstance(maximum, Number)
        if isinstance(value, Number):
            text = value.source
            if len(text) <= len(maximum.source) and text.isascii() and text.isdecimal():
                value = int(text)
        if type(value) is not int or value < 1 or value > int(maximum):
            raise FormatConfigError(key + " must be a positive safe integer")
        return value
    raise AssertionError(f"unrecognized generated format option type: {kind!r}")


@dataclass(frozen=True, slots=True, init=False)
class FormatConfig:
    """Validated global defaults and JSON Pointer layout overrides."""

    profile: str | None
    defaults: Mapping[str, Setting]
    paths: Mapping[Path, str]

    def __init__(self, value: object) -> None:
        profile = None
        defaults: dict[str, Setting] = {}
        paths: dict[Path, str] = {}
        for key, entry in _object(value, "root").items():
            if key == "profile":
                if not isinstance(entry, str) or entry not in _PROFILES:
                    raise FormatConfigError(f"unsupported profile {entry!r}")
                profile = entry
            elif key == "defaults":
                defaults = {
                    name: _setting(name, setting)
                    for name, setting in _object(entry, "defaults").items()
                }
            elif key == "paths":
                for pointer, layout in _object(entry, "paths").items():
                    segments = _pointer(pointer)
                    if not isinstance(layout, str) or layout not in _LAYOUTS:
                        raise FormatConfigError(
                            "unsupported layout at " + quote(pointer)
                        )
                    paths[segments] = layout
            else:
                raise FormatConfigError("unsupported root key " + quote(key))
        object.__setattr__(self, "profile", profile)
        object.__setattr__(self, "defaults", MappingProxyType(defaults))
        object.__setattr__(self, "paths", MappingProxyType(paths))


@dataclass(frozen=True, slots=True)
class FormatterOptions(DecodeOptions):
    """Full formatter options. Explicit switches override both config sources."""

    format_config: FormatConfig | dict[str, object] | None = None
    schema_format: bool = False
    compact: bool | None = None
    line_width: int | None = None
    list_width: int | None = None
    key_colon: KeyColon | None = None
    boolean_style: BooleanStyle | None = None
    list_separator: Separator | None = None
    positional: bool | None = None
    inline_lists: bool | None = None
    inline_maps: bool | None = None
    markers: bool | None = None
    tables: bool | None = None
    comments: bool | None = None
    flat_brackets: bool = False
    schema_ref: str | None = None
    on_comment_fallback: Callable[[], None] | None = None


def _defaults() -> dict[str, Setting]:
    return {
        key: _setting(key, entry["default"])
        for key, entry in _SETTINGS.items()
        if isinstance(entry, dict) and "default" in entry
    }


def _layout_applies(value: Value, path: Path, layout: str) -> bool:
    for segment in path:
        if isinstance(value, dict) and segment in value:
            value = value[segment]
        elif isinstance(value, list) and segment.isascii() and segment.isdecimal():
            if len(segment) > len(str(len(value))):
                return False
            index = int(segment)
            if str(index) != segment or index >= len(value):
                return False
            value = value[index]
        else:
            return False
    return isinstance(value, dict) or (
        isinstance(value, list) and layout not in {"named", "positional"}
    )


@dataclass(frozen=True, slots=True)
class FormatterConfig:
    """Resolved options and the state inherited by a layout at one data path."""

    core: EncodeOptions
    paths: Mapping[Path, str]
    configured: bool
    compact: bool
    line_width: int | None
    list_width: int | None
    inline_lists: bool | None
    inline_maps: bool | None
    comments: bool
    positional: bool | None
    positional_default: bool
    positional_separator: Separator
    assignment_separator: str
    packing: str
    nested_brackets: bool
    schema_keyword_packing: str
    explicit_empty: bool
    schema_format: bool
    path: Path = ()
    record: bool = False
    block_current: bool = False
    source_comments: bool = False
    boundaries: frozenset[Path] = field(default_factory=frozenset)

    def descend(self, segment: str | int) -> "FormatterConfig":
        return replace(
            self, path=(*self.path, str(segment)), record=False, block_current=False
        )

    def record_at(self, index: int, grouped: bool) -> "FormatterConfig":
        child = self.descend(index)
        return replace(
            child, record=True, comments=self.comments and not (grouped and index > 0)
        )

    def layout(self) -> str:
        return self.paths.get(self.path, "auto")

    def fits(self, text: str) -> bool:
        return self.line_width is None or len(text) <= self.line_width

    def commented_children(self) -> bool:
        length = len(self.path)
        return any(
            len(other) == length + 1 and other[:length] == self.path
            for other in self.boundaries
        )


def resolve_config(
    value: Value, schema: Effective, options: FormatterOptions
) -> FormatterConfig:
    schema_config = (
        FormatConfig(schema.schema.document_format())
        if options.schema_format and schema.schema.has_document_format()
        else None
    )
    sidecar = (
        options.format_config
        if isinstance(options.format_config, FormatConfig)
        else FormatConfig(options.format_config)
        if options.format_config is not None
        else None
    )
    configured = schema_config is not None or sidecar is not None
    defaults = _defaults()
    profile = "default"
    paths: dict[Path, str] = {}
    for config in (schema_config, sidecar):
        if config is not None:
            defaults.update(config.defaults)
            profile = config.profile or profile
            paths.update(config.paths)
    paths = {
        path: layout
        for path, layout in paths.items()
        if _layout_applies(value, path, layout)
    }
    if options.line_width is not None:
        defaults["lineWidth"] = _setting("lineWidth", options.line_width)
    if options.list_width is not None and (
        type(options.list_width) is not int or options.list_width < 1
    ):
        raise FormatConfigError("list width must be a positive integer")
    for key, setting in (
        ("keyColon", options.key_colon),
        ("booleanStyle", options.boolean_style),
        ("listSeparator", options.list_separator),
        ("inlineLists", options.inline_lists),
        ("inlineMaps", options.inline_maps),
        ("markers", options.markers),
        ("tables", options.tables),
        ("comments", options.comments),
    ):
        if setting is not None:
            defaults[key] = _setting(key, setting)
    compact = options.compact if options.compact is not None else profile == "compact"
    return FormatterConfig(
        core=EncodeOptions(
            registry=options.registry,
            draft=options.draft,
            strict=options.strict,
            key_colon=cast(KeyColon, defaults["keyColon"]),
            boolean_style=cast(BooleanStyle, defaults["booleanStyle"]),
            list_separator=cast(Separator, defaults["listSeparator"]),
            inline_lists=bool(defaults.get("inlineLists", compact)),
            inline_maps=bool(defaults.get("inlineMaps", compact)),
            markers=bool(defaults["markers"]),
            tables=bool(defaults["tables"]),
            flat_brackets=options.flat_brackets,
            schema_ref=options.schema_ref,
        ),
        paths=paths,
        configured=configured,
        compact=compact,
        line_width=cast(int | None, defaults.get("lineWidth")),
        list_width=options.list_width,
        inline_lists=cast(bool | None, defaults.get("inlineLists")),
        inline_maps=cast(bool | None, defaults.get("inlineMaps")),
        comments=bool(defaults["comments"]),
        positional=options.positional,
        positional_default=bool(defaults["positional"]),
        positional_separator=cast(Separator, defaults["positionalSeparator"]),
        assignment_separator=str(defaults["assignmentSeparator"]),
        packing=str(defaults["packing"]),
        nested_brackets=defaults["inlineContainers"] == "bracketed",
        schema_keyword_packing=str(defaults["schemaKeywordPacking"]),
        explicit_empty=(configured or compact)
        and defaults["emptyCollections"] == "explicit",
        schema_format=options.schema_format,
    )


def local_settings(schema: Effective, config: FormatterConfig) -> dict[str, Setting]:
    if not config.schema_format or not config.path:
        return {}
    result: dict[str, Setting] = {}
    try:
        for annotation in schema.local_format_nodes():
            settings = _object(annotation, "nested x-tacit-format")
            if "defaults" in settings:
                if len(settings) != 1:
                    raise FormatConfigError(
                        "nested x-tacit-format must use either direct settings or defaults"
                    )
                settings = _object(
                    settings["defaults"], "nested x-tacit-format defaults"
                )
            for key, value in settings.items():
                if key not in _LOCAL:
                    raise FormatConfigError(
                        "unknown nested x-tacit-format key " + quote(key)
                    )
                setting = _setting(key, value)
                result.setdefault(key, setting)
    except FormatConfigError as error:
        pointer = "".join("/" + pointer_escape(segment) for segment in config.path)
        detail = str(error).removeprefix("format config: ")
        raise FormatConfigError(
            detail + " at data JSON Pointer " + quote(pointer)
        ) from error
    return result
