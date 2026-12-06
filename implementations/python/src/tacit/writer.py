"""Canonical Base layout and Core option precedence."""

from .chars import control, protected_space
from .errors import type_error
from .options import EncodeOptions
from .parser import edge_space, opening
from .render import (
    boolean_alias,
    bracket_form,
    header_like,
    is_scalar,
    json_shape,
    key_token,
    needs_boundary_quote,
    scalar,
    simple_word,
    text_block,
)
from .schema import Effective, Schema
from .typer import check_type, literal
from .value import Value, has_surrogate, quote


def _comma_word(text: str) -> bool:
    return (
        not edge_space(text)
        and not text.startswith(",")
        and not text.endswith(",")
        and ", " not in text
        and '"' not in text
        and not any(map(control, text))
        and not opening(text)
    )


def _validate(value: Value, schema: Effective) -> None:
    schema.positions()
    if isinstance(value, str):
        if has_surrogate(value):
            raise type_error(1, "unpaired surrogate in string value")
    else:
        check_type(value, schema, 1)
    if isinstance(value, dict):
        for key, child in value.items():
            if has_surrogate(key):
                raise type_error(1, "unpaired surrogate in object key")
            _validate(child, schema.property(key))
    elif isinstance(value, list):
        for child in value:
            _validate(child, schema.item())


class Writer:
    def __init__(self, schema: Schema, options: EncodeOptions) -> None:
        self.schema = schema.root
        self.options = options

    def encode(self, value: Value) -> str:
        schema = self.schema
        options = self.options
        _validate(value, schema)
        body = (
            [""]
            if value == {} and schema.allows("object") and not self.explicit_empty()
            else self.block(value, schema, 0)
        )
        if isinstance(value, str):
            if json_shape(value) or header_like(value):
                body = [quote(value)]
            else:
                body = text_block(value, schema) or body
        elif (
            isinstance(value, (list, dict))
            and value
            and not self.explicit_layout(value, schema)
        ):
            ambiguous = (
                json_shape(body[0])
                or opening(body[0])
                or boolean_alias(body[0], schema)
                if len(body) == 1
                else opening(body[0]) and json_shape("\n".join(body))
            )
            if ambiguous:
                body = [bracket_form(value, schema, options)]
        if (
            isinstance(value, list)
            and value
            and body
            and body[0] == value[0]
            and opening(body[0])
        ):
            body[0] = quote(body[0])
        return "\n".join([*self.header(), *body]) + "\n"

    def explicit_empty(self) -> bool:
        return False

    def header(self) -> list[str]:
        options = self.options
        reference = options.schema_ref
        if reference is not None and not self.schema.has_property("$schema"):
            if has_surrogate(reference):
                raise type_error(1, "unpaired surrogate in schema reference")
            header = "$schema:" if options.key_colon == "prefer" else "$schema"
            if (
                not reference
                or reference.startswith(('"', "#"))
                or any(control(char) or protected_space(char) for char in reference)
            ):
                reference = quote(reference)
            return [header + " " + reference]
        return []

    def explicit_layout(self, value: Value, schema: Effective) -> bool:
        return bool(
            self.table(value, schema, 0)
            or (
                isinstance(value, list)
                and self.options.markers
                and schema.item().only("object")
            )
            or self.flat_bracket(value, schema)
        )

    def flat_bracket(self, value: Value, schema: Effective) -> str | None:
        options = self.options
        if not options.flat_brackets:
            return None
        if isinstance(value, list) and value and all(map(is_scalar, value)):
            return (
                "["
                + " ".join(
                    scalar(item, schema.item(), options, "bracket") for item in value
                )
                + "]"
            )
        if (
            isinstance(value, dict)
            and value
            and all(
                is_scalar(item)
                and key_token(key) == key
                and "," not in key
                and ":" not in key
                for key, item in value.items()
            )
        ):
            return (
                "{"
                + ", ".join(
                    key + ": " + scalar(item, schema.property(key), options, "bracket")
                    for key, item in value.items()
                )
                + "}"
            )
        return None

    def _inline_list(self, value: list[Value], schema: Effective) -> str | None:
        options = self.options
        if not options.inline_lists or not value or not all(map(is_scalar, value)):
            return None
        if (
            not schema.allows("array")
            or schema.allows("object")
            or schema.allows("string")
        ):
            return None
        item = schema.item()
        if item.container():
            return None
        words = [scalar(child, item, options, "inline") for child in value]
        saves_quotes = any(
            isinstance(child, str)
            and token == child
            and " " in child
            and _comma_word(child)
            and not needs_boundary_quote(child, True)
            for child, token in zip(value, words)
        )
        comma = len(value) > 1 and (
            options.list_separator == "comma"
            or (
                options.list_separator == "auto"
                and saves_quotes
                and not any(isinstance(child, str) and ", " in child for child in value)
            )
        )
        result = []
        for child, token in zip(value, words):
            if isinstance(child, str) and token == child:
                safe = (
                    _comma_word(child)
                    if comma
                    else (
                        simple_word(child)
                        and not child.startswith(",")
                        and not child.endswith(",")
                    )
                )
                if not safe or needs_boundary_quote(child, True):
                    token = quote(child)
            result.append(token)
        joined = (", " if comma else " ").join(result)
        if len(result) == 1 and joined.startswith('"') or literal(joined, schema):
            return None
        return joined

    def _inline_map(self, value: dict[str, Value], schema: Effective) -> str | None:
        options = self.options
        if (
            not options.inline_maps
            or not value
            or (schema.allows("string") and len(value) < 2)
        ):
            return None
        if not all(
            is_scalar(item) and key_token(key) == key for key, item in value.items()
        ):
            return None
        separate = (
            not schema.allows("string")
            and (not schema.positions() or schema.has_property(next(iter(value))))
            and (
                schema.keyword("x-tacit-schema-syntax") != "subschema"
                or all(map(schema.has_property, value))
            )
        )
        parts = []
        for key, item in value.items():
            token = scalar(item, schema.property(key), options, "assigned")
            if separate and isinstance(item, str) and token == item and "=" in item:
                token = quote(item)
            parts.append(key + (" " if separate else "=") + token)
        return " ".join(parts)

    def table(self, value: Value, schema: Effective, indent: int) -> list[str] | None:
        if (
            not self.options.tables
            or not schema.only("array")
            or not isinstance(value, list)
            or not value
        ):
            return None
        item = schema.item()
        if not item.only("object") or not isinstance(value[0], dict):
            return None
        keys = list(value[0])
        if len(keys) < 2 or not all(
            key_token(key) == key and ":" not in key for key in keys
        ):
            return None
        pad = " " * indent
        lines = [pad + "  ".join(keys)]
        for row in value:
            if (
                not isinstance(row, dict)
                or list(row) != keys
                or not all(map(is_scalar, row.values()))
            ):
                return None
            cells = [
                scalar(child, item.property(key), self.options, "cell")
                for key, child in row.items()
            ]
            first = row[keys[0]]
            if isinstance(first, str) and header_like(cells[0] + " "):
                cells[0] = quote(first)
            lines.append(pad + "  ".join(cells))
        return lines

    def field_name(self, key: str, parent: Effective, indent: int) -> str:
        options = self.options
        colon = key != "$schema" and (
            options.key_colon == "prefer"
            or (options.key_colon == "maps" and not parent.has_property(key))
        )
        spelling = (
            quote(key)
            if literal(key, parent) or boolean_alias(key, parent)
            else key_token(key)
        )
        return " " * indent + spelling + (":" if colon else "")

    def member(
        self, key: str, value: Value, parent: Effective, indent: int
    ) -> list[str]:
        schema = parent.property(key)
        options = self.options
        name = self.field_name(key, parent, indent)
        if table := self.table(value, schema, indent + 2):
            return [name, *table]
        if not (
            options.markers and isinstance(value, list) and schema.item().only("object")
        ) and (flat := self.flat_bracket(value, schema)):
            return [name + " " + flat]
        if (
            isinstance(value, list)
            and (token := self._inline_list(value, schema)) is not None
        ):
            return [name + " " + token]
        if (
            isinstance(value, dict)
            and (token := self._inline_map(value, schema)) is not None
        ):
            return [name + " " + token]
        if block := text_block(value, schema):
            pad = " " * (indent + 2)
            return [name, *(pad + line if line else "" for line in block)]
        if (
            (value == {} and schema.allows("object"))
            or (value == [] and schema.allows("array") and not schema.allows("object"))
            or (value == "" and schema.only("string"))
        ):
            return [name]
        if isinstance(value, (list, dict)) and value:
            return [name, *self.block(value, schema, indent + 2)]
        return [name + " " + scalar(value, schema, options, "member")]

    def marked(self, items: list[Value], schema: Effective, indent: int) -> list[str]:
        pad = " " * indent
        result = []
        for item in items:
            if isinstance(item, dict) and item:
                lines = self.block(item, schema, indent + 2)
                if (
                    schema.allows("object")
                    and not schema.allows("string")
                    and not opening(lines[0].lstrip(" "))
                ):
                    result.append(pad + "- " + lines[0].lstrip(" "))
                    result.extend(lines[1:])
                else:
                    result.append(pad + "-")
                    result.extend(lines)
            elif isinstance(item, list) and item:
                flat = self.flat_bracket(item, schema)
                if flat:
                    result.append(pad + "- " + flat)
                else:
                    result.append(pad + "-")
                    result.extend(self.block(item, schema, indent + 2))
            elif (
                item == [] and schema.allows("array") and not schema.allows("object")
            ) or (item == "" and schema.only("string")):
                result.append(pad + "-")
            else:
                result.append(pad + "- " + scalar(item, schema, self.options, "member"))
        return result

    def block(self, value: Value, schema: Effective, indent: int) -> list[str]:
        options = self.options
        pad = " " * indent
        if table := self.table(value, schema, indent):
            return table
        if not (
            options.markers and isinstance(value, list) and schema.item().only("object")
        ) and (flat := self.flat_bracket(value, schema)):
            return [pad + flat]
        if isinstance(value, dict):
            if not value:
                return [pad + "{}"]
            return [
                line
                for key, child in value.items()
                for line in self.member(key, child, schema, indent)
            ]
        if isinstance(value, list):
            if not value:
                return [pad + "[]"]
            item = schema.item()
            if (
                not schema.allows("object")
                and item.only("object")
                and not options.markers
                and all(isinstance(child, dict) and child for child in value)
            ):
                lines: list[str] = []
                for index, child in enumerate(value):
                    if index:
                        lines.append("")
                    lines.extend(self.block(child, item, indent))
                return lines
            if (
                not schema.allows("object")
                and item.only("array")
                and not item.item().container()
                and all(
                    isinstance(row, list) and row and all(map(is_scalar, row))
                    for row in value
                )
            ):
                return self.rows(value, item.item(), indent)
            if (
                not schema.allows("object")
                and not item.only("object")
                and all(map(is_scalar, value))
            ):
                return [pad + scalar(child, item, options, "line") for child in value]
            return self.marked(value, item, indent)
        if isinstance(value, str) and schema.container():
            return [pad + quote(value)]
        return [pad + scalar(value, schema, options, "line")]

    def row_tokens(
        self, row: Value, schema: Effective, *, compact: bool = False
    ) -> list[str]:
        assert isinstance(row, list)
        tokens = [
            quote(cell)
            if compact and isinstance(cell, str) and " " in cell
            else scalar(cell, schema, self.options, "cell")
            for cell in row
        ]
        if isinstance(row[0], str) and header_like(tokens[0] + " "):
            tokens[0] = quote(row[0])
        return tokens

    def rows(self, value: list[Value], schema: Effective, indent: int) -> list[str]:
        pad = " " * indent
        return [pad + "  ".join(self.row_tokens(row, schema)) for row in value]
