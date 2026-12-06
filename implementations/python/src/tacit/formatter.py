"""Full Tacit layouts built on the Base and Core writer."""

from collections.abc import Iterable
from dataclasses import replace
from itertools import takewhile

from .chars import SCHEMA_TYPES, control
from .display_width import measure
from .errors import TacitError, type_error
from .format_comments import decode_layout, restore_comments
from .format_config import (
    FormatterConfig,
    FormatterOptions,
    local_settings,
    resolve_config,
)
from .parser import assignments, table_header
from .render import (
    bare_token,
    header_like,
    is_scalar,
    json_shape,
    key_token,
    needs_boundary_quote,
    scalar,
    simple_word,
    text_block,
)
from .schema import Effective, Schema, value_kind
from .value import (
    DIGITS,
    Object,
    Value,
    has_surrogate,
    number_token,
    quote,
    stringify_json,
)
from .writer import Writer

_SIMPLE_LAYOUTS = {"auto", "inline"}


def _literal_string(value: str) -> bool:
    digits = value.removeprefix("-")
    return (
        value in ("true", "false", "null")
        or number_token(value)
        or (len(digits) > 1 and digits.startswith("0") and digits[1] in DIGITS)
    )


def _bracket_types_match(value: Value, schema: Effective) -> bool:
    if not schema.allows(value_kind(value)):
        return False
    if isinstance(value, dict):
        return all(
            _bracket_types_match(child, schema.property(key))
            for key, child in value.items()
        )
    if isinstance(value, list):
        item = schema.item()
        return all(_bracket_types_match(child, item) for child in value)
    return True


def _nested(value: Value, separator: str) -> str:
    if isinstance(value, dict):
        return (
            "{"
            + ", ".join(
                (
                    key
                    if key and not key.startswith("#") and bare_token(key)
                    else quote(key)
                )
                + ": "
                + _nested(child, separator)
                for key, child in value.items()
            )
            + "}"
        )
    if isinstance(value, list):
        return "[" + separator.join(_nested(child, separator) for child in value) + "]"
    if (
        isinstance(value, str)
        and value
        and not value.startswith("#")
        and bare_token(value)
        and not _literal_string(value)
    ):
        return value
    return stringify_json(value)


def _annotations(schema: Effective) -> Iterable[str]:
    for keyword in ("title", "description"):
        value = schema.keyword(keyword)
        if isinstance(value, str):
            cleaned = value.replace("\r\n", "\n").replace("\r", "\n").strip()
            if cleaned:
                yield cleaned


def _safe_comment(text: str) -> str:
    if has_surrogate(text):
        raise type_error(1, "unpaired surrogate in schema comment")
    return "".join(
        f"\\u{ord(char):04x}" if control(char) and char != "\t" else char
        for char in text
    )


def _aligned(rows: list[list[str]], indent: int) -> list[str]:
    widths: list[int] = [0] * max(map(len, rows))
    measured = [[measure(token) for token in row] for row in rows]
    for sizes in measured:
        for index, width in enumerate(sizes):
            widths[index] = max(widths[index], width)
    pad = " " * indent
    return [
        pad
        + "  ".join(
            token.ljust(len(token) + widths[index] - size)
            if index + 1 < len(row)
            else token
            for index, (token, size) in enumerate(zip(row, sizes))
        )
        for row, sizes in zip(rows, measured)
    ]


def _wrap(words: list[str], indent: int, width: int) -> list[str]:
    chunks: list[str] = []
    line: list[str] = []
    size = indent
    for word in words:
        amount = measure(word)
        if line and size + 1 + amount > width:
            chunks.append(" " * indent + " ".join(line))
            line = []
            size = indent
        size += amount + bool(line)
        line.append(word)
    if line:
        chunks.append(" " * indent + " ".join(line))
    return chunks


def _packed(text: str) -> bool:
    try:
        return bool(assignments(text, 1))
    except TacitError:
        return False


class Formatter(Writer):
    """Render a value with resolved formatter settings."""

    def __init__(self, schema: Schema, config: FormatterConfig) -> None:
        super().__init__(schema, config.core)
        self.document_schema = schema
        self.config = config

    def _at(self, config: FormatterConfig) -> "Formatter":
        writer = object.__new__(Formatter)
        writer.config = config
        writer.options = config.core
        writer.schema = self.schema
        writer.document_schema = self.document_schema
        return writer

    def _child(self, path: str | int) -> "Formatter":
        return self._at(self.config.descend(path))

    def encode(self, value: Value) -> str:
        self._validate_local(value, self.schema)
        output = super().encode(value)
        notes = self.notes(self.schema, 0)
        if not notes:
            return output
        header = self.header()
        if not header:
            return "\n".join(notes) + "\n" + output
        first, _, tail = output.partition("\n")
        return "\n".join([first, *notes, tail])

    def explicit_empty(self) -> bool:
        return self.config.explicit_empty

    def _validate_local(self, value: Value, schema: Effective) -> None:
        if not self.config.schema_format:
            return
        local_settings(schema, self.config)
        if isinstance(value, dict):
            for key, child in value.items():
                self._child(key)._validate_local(child, schema.property(key))
        elif isinstance(value, list):
            item = schema.item()
            for index, child in enumerate(value):
                self._child(index)._validate_local(child, item)

    def notes(self, schema: Effective, indent: int) -> list[str]:
        if not self.config.comments:
            return []
        result = []
        for annotation in _annotations(schema):
            for line in annotation.split("\n"):
                text = _safe_comment(line.rstrip())
                result.append(" " * indent + ("# " + text if text else "#"))
        return result

    def explicit_layout(self, value: Value, schema: Effective) -> bool:
        return bool(
            self.table(value, schema, 0)
            or (isinstance(value, list) and self._prefer_markers(schema))
            or self._brackets(value, schema, "")
        )

    def _prefer_markers(self, schema: Effective) -> bool:
        layout = self.config.layout()
        return (
            layout == "markers"
            or (
                layout not in {"block", "groups", "table", "nested-table"}
                and self.options.markers
            )
        ) and schema.item().only("object")

    def _brackets(self, value: Value, schema: Effective, head: str) -> str | None:
        config = self.config
        if (
            not (
                self.options.flat_brackets
                or (config.nested_brackets and not config.comments)
            )
            or config.source_comments
            or config.block_current
            or config.layout() not in _SIMPLE_LAYOUTS
            or not isinstance(value, (dict, list))
            or any(
                layout not in _SIMPLE_LAYOUTS
                and path != config.path
                and path[: len(config.path)] == config.path
                for path, layout in config.paths.items()
            )
            or not _bracket_types_match(value, schema)
            or self._positional_descendant(value, schema)
        ):
            return None
        token: str | None
        if config.nested_brackets and not config.comments:
            token = _nested(
                value, ", " if self.options.list_separator == "comma" else " "
            )
        else:
            token = self.flat_bracket(value, schema)
        width = config.line_width if config.line_width is not None else 100
        return token if token is not None and len(head + token) <= width else None

    def _inline_enabled(self, value: bool) -> bool:
        config = self.config
        return not config.commented_children() and (
            config.layout() == "inline" or (config.layout() == "auto" and value)
        )

    def _fits_list(self, text: str) -> bool:
        width = self.config.list_width
        return self.config.fits(text) and (width is None or measure(text) <= width)

    def _inline(self, value: Value, schema: Effective, head: str) -> str | None:
        options = self.options
        if isinstance(value, list) and self._inline_enabled(options.inline_lists):
            core = Writer(self.document_schema, replace(options, inline_lists=True))
            token = core._inline_list(value, schema)
            if token is not None and self._fits_list(head + token):
                return token
            space = Writer(
                self.document_schema,
                replace(options, inline_lists=True, list_separator="space"),
            )
            token = space._inline_list(value, schema)
            return (
                token if token is not None and self._fits_list(head + token) else None
            )
        if isinstance(value, dict) and self._inline_enabled(options.inline_maps):
            token = self._inline_object(value, schema)
            return (
                token if token is not None and self.config.fits(head + token) else None
            )
        return None

    def _inline_object(self, value: Object, schema: Effective) -> str | None:
        config = self.config
        if (
            not value
            or not schema.allows("object")
            or (schema.allows("string") and len(value) < 2)
            or (
                config.packing == "records"
                and config.layout() != "inline"
                and config.inline_maps is not True
            )
            or any(
                not is_scalar(child) or self.notes(schema.property(key), 0)
                for key, child in value.items()
            )
        ):
            return None
        explicit = (
            config.assignment_separator == "equals"
            or (config.compact and not config.configured)
            or schema.allows("string")
            or (bool(schema.positions()) and not schema.has_property(next(iter(value))))
            or any(
                key_token(key) != key
                or (
                    schema.keyword("x-tacit-schema-syntax") == "subschema"
                    and not schema.has_property(key)
                )
                for key in value
            )
        )
        pairs = []
        for key, child in value.items():
            name = key_token(key)
            token = self._map_token(child, schema.property(key))
            if (
                not explicit
                and isinstance(child, str)
                and token == child
                and "=" in child
            ):
                token = quote(child)
            pairs.append(name + ("=" if explicit else " ") + token)
        return " ".join(pairs)

    def _map_token(self, value: Value, schema: Effective) -> str:
        token = scalar(value, schema, self.options, "inline")
        if (
            isinstance(value, str)
            and token == value
            and (not simple_word(value) or needs_boundary_quote(value, True))
        ):
            return quote(value)
        return token

    def _positional_prefix(self, value: Object, schema: Effective) -> list[str]:
        config = self.config
        if config.layout() in {"named", "block"}:
            return []
        settings = local_settings(schema, config)
        local = settings.get("positional", config.positional_default)
        enabled = (
            config.positional
            if config.positional is not None
            else (config.layout() == "positional" or local is True)
        )
        if not enabled:
            return []
        fields = schema.positions()
        if not fields or list(value)[: len(fields)] != fields:
            return []
        if any(
            not is_scalar(value[key])
            or self.notes(schema.property(key), 0)
            or (*config.path, key) in config.boundaries
            for key in fields
        ):
            return []
        return fields

    def _positional_descendant(self, value: Value, schema: Effective) -> bool:
        if isinstance(value, list):
            return any(
                self._child(index)._positional_descendant(child, schema.item())
                for index, child in enumerate(value)
            )
        if isinstance(value, dict):
            for key, child in value.items():
                writer = self._child(key)
                field = schema.property(key)
                if isinstance(child, dict) and writer._positional_prefix(child, field):
                    return True
                if writer._positional_descendant(child, field):
                    return True
        return False

    def _positional(
        self, value: Value, schema: Effective, indent: int, head: str
    ) -> list[str] | None:
        if not isinstance(value, dict) or not (
            fields := self._positional_prefix(value, schema)
        ):
            return None
        space: list[str] = []
        comma: list[str] = []
        for index, key in enumerate(fields):
            child = value[key]
            token = scalar(child, schema.property(key), self.options, "member")
            collision = index == 0 and schema.has_property(token.removesuffix(":"))
            comma_collision = index == 0 and self._positional_collision(
                token + ",", schema
            )
            space.append(self._position_token(child, token, False, collision))
            comma.append(
                self._position_token(child, token, True, collision or comma_collision)
            )
        space_text = " ".join(space)
        comma_text = ", ".join(comma)
        auto = any(
            isinstance(child, str)
            and " " in child
            and comma_word == child
            and space_word != child
            for child, space_word, comma_word in zip(
                (value[key] for key in fields), space, comma
            )
        ) and not any(
            isinstance(value[key], str) and ", " in str(value[key]) for key in fields
        )
        separator = local_settings(schema, self.config).get(
            "positionalSeparator", self.config.positional_separator
        )
        use_comma = separator == "comma" or (separator == "auto" and auto)
        text = (
            comma_text
            if use_comma and self.config.fits(head + comma_text)
            else space_text
        )
        if self._positional_collision(text, schema) or not self.config.fits(
            head + text
        ):
            return None
        rest = dict(list(value.items())[len(fields) :])
        return [head + text, *self.fields(rest, schema, indent + 2)]

    @staticmethod
    def _positional_collision(text: str, schema: Effective) -> bool:
        return schema.has_property(text.split(" ", 1)[0].removesuffix(":"))

    @staticmethod
    def _position_token(value: Value, token: str, comma: bool, collision: bool) -> str:
        if (
            isinstance(value, str)
            and token == value
            and (
                collision
                or "=" in token
                or needs_boundary_quote(token, False)
                or token.startswith(",")
                or token.endswith(",")
                or (not comma and " " in token)
                or (comma and (", " in token or '"' in token))
            )
        ):
            return quote(value)
        return token

    def fields(self, value: Object, schema: Effective, indent: int) -> list[str]:
        config = self.config
        packing = (
            (config.compact or (config.record and config.inline_maps is True))
            and config.layout() not in {"block", "named", "positional"}
            and (config.packing != "records" or config.record)
        )
        output: list[str] = []
        pending: list[str] = []
        single: list[str] = []
        pad = " " * indent

        def flush() -> None:
            if len(pending) > 1:
                output.append(pad + " ".join(pending))
            elif pending:
                output.extend(single)
            pending.clear()

        size = indent
        for key, child in value.items():
            field = schema.property(key)
            notes = self.notes(field, indent)
            name = (
                "$schema"
                if key == "$schema"
                and indent == 0
                and config.compact
                and schema.has_property(key)
                else self.field_name(key, schema, indent)
            )
            child_writer = self._child(key)
            ordinary = [*notes, *child_writer._write_member(name, child, field, indent)]
            if (
                not packing
                or notes
                or key_token(key) != key
                or not is_scalar(child)
                or child_writer.config.path in config.boundaries
            ):
                flush()
                size = indent
                output.extend(ordinary)
                continue
            token = key + "=" + scalar(child, field, self.options, "assigned")
            width = size + len(token) + bool(pending)
            if pending and config.line_width is not None and width > config.line_width:
                flush()
                size = indent
            size += len(token) + bool(pending)
            pending.append(token)
            single = ordinary
        flush()
        return output

    def member(
        self, key: str, value: Value, parent: Effective, indent: int
    ) -> list[str]:
        return self.fields({key: value}, parent, indent)

    def _write_member(
        self, name: str, value: Value, field: Effective, indent: int
    ) -> list[str]:
        head = name + " "
        if special := self._schema_shorthand(
            value, field, indent, head
        ) or self._positional(value, field, indent, head):
            return special
        if table := self.table(value, field, indent + 2):
            return [name, *table]
        if isinstance(value, list) and value and self._prefer_markers(field):
            return [name, *self.marked(value, field.item(), indent + 2)]
        if (token := self._brackets(value, field, head)) is not None:
            return [head + token]
        if (token := self._inline(value, field, head)) is not None:
            return [head + token]
        if block := text_block(value, field):
            return [
                name,
                *((" " * (indent + 2) + line) if line else "" for line in block),
            ]
        if isinstance(value, (list, dict)) and value:
            child = self._at(replace(self.config, block_current=True))
            lines = child.block(value, field, indent + 2)
            first, *rest = lines
            merged = head + first.lstrip(" ")
            if (
                isinstance(value, dict)
                and self.config.compact
                and self.config.inline_maps is not False
                and self.config.layout() != "block"
                and not self.config.commented_children()
                and rest
                and _packed(first.lstrip(" "))
                and self.config.fits(merged)
            ):
                return [merged, *rest]
            return [name, *lines]
        if (
            value == {}
            and field.allows("object")
            or value == []
            and field.allows("array")
            and not field.allows("object")
        ):
            if not self.config.explicit_empty:
                return [name]
        elif value == "" and field.only("string"):
            return [name]
        return [head + scalar(value, field, self.options, "member")]

    def _schema_shorthand(
        self, value: Value, schema: Effective, indent: int, head: str
    ) -> list[str] | None:
        if (
            not self.config.compact
            or self.config.layout() == "block"
            or self.config.commented_children()
        ):
            return None
        kind = schema.keyword("x-tacit-schema-syntax")
        if kind == "enum":
            words = self._enum_words(value)
        elif kind == "type":
            words = self._type_words(value)
        elif kind == "subschema" and isinstance(value, dict) and value:
            keyword, initial = next(iter(value.items()))
            if keyword == "type":
                words = (
                    initial
                    if isinstance(initial, str) and initial in SCHEMA_TYPES
                    else self._type_words(initial)
                )
            elif keyword == "enum":
                enum = self._enum_words(initial)
                words = "enum " + enum if enum else None
            else:
                return None
            if (
                words is None
                or self.notes(schema.property(keyword), 0)
                or self._child(keyword).config.layout() == "block"
                or self._child(keyword).config.commented_children()
                or not self.config.fits(head + words)
            ):
                return None
            remaining = {key: child for key, child in value.items() if key != keyword}
            if (
                keyword == "type"
                and self.config.schema_keyword_packing == "inline"
                and all(
                    key != "type"
                    and key_token(key) == key
                    and is_scalar(child)
                    and not self.notes(schema.property(key), 0)
                    for key, child in remaining.items()
                )
            ):
                packed = (
                    head
                    + words
                    + "".join(
                        " " + key + "=" + self._map_token(child, schema.property(key))
                        for key, child in remaining.items()
                    )
                )
                if self.config.fits(packed):
                    return [packed]
            return [head + words, *self.fields(remaining, schema, indent + 2)]
        else:
            return None
        return (
            [head + words]
            if words is not None and self.config.fits(head + words)
            else None
        )

    @staticmethod
    def _type_words(value: Value) -> str | None:
        if (
            not isinstance(value, list)
            or len(value) < 2
            or not all(
                isinstance(token, str) and token in SCHEMA_TYPES for token in value
            )
        ):
            return None
        return " ".join(
            quote("null") if token == "null" else str(token) for token in value
        )

    def _enum_words(self, value: Value) -> str | None:
        if isinstance(value, list) and value and all(map(is_scalar, value)):
            untyped = Effective(self.document_schema)
            return " ".join(self._map_token(item, untyped) for item in value)
        return None

    def _marked_ref(self, value: Object, schema: Effective, indent: int) -> str | None:
        if list(value) != ["$ref"] or not isinstance(ref := value["$ref"], str):
            return None
        line = " " * indent + "- " + ref
        if (
            self.config.compact
            and schema.keyword("x-tacit-schema-syntax") == "subschema"
            and self.config.layout() != "block"
            and not self.config.commented_children()
            and simple_word(ref)
            and not ref.startswith("#")
            and not ref.endswith(":")
            and any(char in ref for char in "#/:")
            and "=" not in ref
            and not self.notes(schema.property("$ref"), 0)
            and self.config.fits(line)
        ):
            return line
        return None

    def marked(self, items: list[Value], schema: Effective, indent: int) -> list[str]:
        pad = " " * indent
        output: list[str] = []
        for index, item in enumerate(items):
            if isinstance(item, dict) and item:
                writer = self._at(self.config.record_at(index, grouped=False))
                if (ref := writer._marked_ref(item, schema, indent)) is not None:
                    output.append(ref)
                    continue
                lines = writer.block(item, schema, indent + 2)
                annotations = list(
                    takewhile(lambda line: line.lstrip(" ").startswith("#"), lines)
                )
                first, *rest = lines[len(annotations) :]
                if (
                    schema.allows("object")
                    and not schema.allows("string")
                    and not (
                        not rest
                        and first.lstrip(" ").startswith('"')
                        and json_shape(first.lstrip(" "))
                    )
                ):
                    output.extend([*annotations, pad + "- " + first.lstrip(" "), *rest])
                else:
                    output.extend([pad + "-", *lines])
                continue
            writer = self._child(index)
            if (token := writer._brackets(item, schema, pad + "- ")) is not None:
                output.append(pad + "- " + token)
            elif isinstance(item, (dict, list)) and item:
                output.extend([pad + "-", *writer.block(item, schema, indent + 2)])
            elif (
                item == []
                and schema.allows("array")
                and not schema.allows("object")
                or item == ""
                and schema.only("string")
            ):
                output.append(pad + "-")
            else:
                output.append(pad + "- " + scalar(item, schema, self.options, "member"))
        return output

    def block(self, value: Value, schema: Effective, indent: int) -> list[str]:
        if not isinstance(value, (list, dict)) or not value:
            return super().block(value, schema, indent)
        pad = " " * indent
        if isinstance(value, list):
            if (rows := self.table(value, schema, indent)) is not None:
                return rows
            if self._prefer_markers(schema):
                return self.marked(value, schema.item(), indent)
        if (token := self._brackets(value, schema, pad)) is not None:
            return [pad + token]
        if isinstance(value, dict):
            return self.fields(value, schema, indent)

        item = schema.item()
        if (
            not schema.allows("object")
            and item.only("object")
            and all(isinstance(row, dict) and row for row in value)
        ):
            output: list[str] = []
            for index, row in enumerate(value):
                writer = self._at(self.config.record_at(index, grouped=True))
                first, *rest = writer.block(row, item, indent)
                if _packed(first.lstrip(" ")):
                    rest = ["  " + line if line else "" for line in rest]
                if index:
                    output.append("")
                output.extend([first, *rest])
            return output
        if (
            not schema.allows("object")
            and item.only("array")
            and not item.item().container()
            and all(
                isinstance(row, list) and row and all(map(is_scalar, row))
                for row in value
            )
        ):
            rows = self.rows(value, item.item(), indent)
            if all(map(self.config.fits, rows)):
                return rows
        if (
            not schema.allows("object")
            and not item.only("object")
            and all(map(is_scalar, value))
        ):
            words = [scalar(child, item, self.options, "line") for child in value]
            if (
                self.config.list_width is not None
                and not self.config.commented_children()
                and not item.allows("string")
                and not item.container()
                and all(map(simple_word, words))
            ):
                return _wrap(words, indent, self.config.list_width)
            return [pad + word for word in words]
        return self.marked(value, item, indent)

    def rows(self, value: list[Value], schema: Effective, indent: int) -> list[str]:
        return _aligned(
            [
                self.row_tokens(row, schema, compact=self.config.compact)
                for row in value
            ],
            indent,
        )

    def table(self, value: Value, schema: Effective, indent: int) -> list[str] | None:
        layout = self.config.layout()
        if (
            not (
                layout in {"table", "nested-table"}
                or (layout == "auto" and self.options.tables)
            )
            or not isinstance(value, list)
            or not value
            or not schema.only("array")
        ):
            return None
        item = schema.item()
        if not item.only("object"):
            return None
        records: list[Object] = []
        for index, row in enumerate(value):
            if not isinstance(row, dict) or not row:
                return None
            config = self.config.descend(index)
            if (
                config.layout() in {"named", "positional", "block"}
                or config.commented_children()
            ):
                return None
            records.append(row)
        keys = list(records[0])
        rows: list[str] | None
        if (
            layout != "nested-table"
            and self._valid_heading(keys)
            and all(
                list(row) == keys and all(map(is_scalar, row.values()))
                for row in records
            )
        ):
            rows = [
                *self._column_notes(keys, item, indent),
                *_aligned(
                    [keys, *(self._table_tokens(row, item, False) for row in records)],
                    indent,
                ),
            ]
        elif layout != "auto" or not self.options.markers:
            rows = self._nested_table(records, item, indent)
        else:
            return None
        if rows is not None and all(map(self.config.fits, rows)):
            return rows
        return None

    @staticmethod
    def _valid_heading(keys: list[str]) -> bool:
        return (
            len(keys) >= 2
            and all(key_token(key) == key for key in keys)
            and table_header("  ".join(keys), 1)
        )

    def _table_tokens(self, row: Object, schema: Effective, nested: bool) -> list[str]:
        tokens = []
        for index, (key, value) in enumerate(row.items()):
            token = scalar(value, schema.property(key), self.options, "cell")
            if isinstance(value, str) and (
                token == value
                and (
                    (nested or self.config.compact)
                    and " " in value
                    or nested
                    and ('"' in value or needs_boundary_quote(value, False))
                )
                or index == 0
                and header_like(token + " ")
            ):
                token = quote(value)
            tokens.append(token)
        return tokens

    def _nested_table(
        self, records: list[Object], item: Effective, indent: int
    ) -> list[str] | None:
        pairs = [list(row.items()) for row in records]
        prefixes = [
            list(
                takewhile(
                    lambda pair: key_token(pair[0]) == pair[0] and is_scalar(pair[1]),
                    row,
                )
            )
            for row in pairs
        ]
        keys = [key for key, _ in max(prefixes, key=len)]
        tails = [dict(row[len(prefix) :]) for row, prefix in zip(pairs, prefixes)]
        if (
            not self._valid_heading(keys)
            or not any(tails)
            or any(
                not prefix or [key for key, _ in prefix] != keys[: len(prefix)]
                for prefix in prefixes
            )
        ):
            return None
        heading, *rows = _aligned(
            [
                keys,
                *(self._table_tokens(dict(prefix), item, True) for prefix in prefixes),
            ],
            indent,
        )
        output = [*self._column_notes(keys, item, indent), heading]
        for index, (row, tail) in enumerate(zip(rows, tails)):
            writer = self._child(index)
            if index:
                output.append("")
                writer = writer._at(replace(writer.config, comments=False))
            output.extend([row, *writer.fields(tail, item, indent + 2)])
        return output

    def _column_notes(
        self, keys: list[str], schema: Effective, indent: int
    ) -> list[str]:
        if not self.config.comments:
            return []
        output = []
        for key in keys:
            notes = [
                " ".join(annotation.split())
                for annotation in _annotations(schema.property(key))
            ]
            if notes:
                output.append(
                    " " * indent + "# " + _safe_comment(key + ": " + " - ".join(notes))
                )
        return output


def encode_full(value: Value, schema: Schema, options: FormatterOptions) -> str:
    return Formatter(schema, resolve_config(value, schema.root, options)).encode(value)


def format_full(source: str, schema: Schema, options: FormatterOptions) -> str:
    value, layout = decode_layout(source, schema)
    if options.schema_ref is None and layout.schema_reference is not None:
        options = replace(options, schema_ref=layout.schema_reference)
    config = resolve_config(value, schema.root, options)
    if not layout.comments:
        return Formatter(schema, config).encode(value)
    config = replace(config, source_comments=True, boundaries=layout.boundaries())
    output = Formatter(schema, config).encode(value)
    attached = restore_comments(output, value, layout, schema)
    if attached is not None:
        return attached
    if options.on_comment_fallback is not None:
        options.on_comment_fallback()
    return source
