"""Schema-directed form selection and typing."""

from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field
from typing import Literal

from .bracketed import BracketParser, Tree
from .chars import SCHEMA_TYPES, protected_space
from .errors import TacitError, syntax, type_error
from .lexer import Line, check_controls, physical_lines
from .parser import (
    SPACED_EQUALS,
    Document,
    assignment,
    assignments,
    cells,
    inline_list,
    key_line,
    marker,
    opening,
    quoted,
    table_header,
    unquote,
)
from .schema import Effective, Schema, value_kind
from .value import Number, Object, Value, number_token


def check_type(value: Value, schema: Effective, line: int) -> Value:
    kind = value_kind(value)
    if not schema.allows(kind):
        raise type_error(line, "unexpected " + kind + " value")
    return value


def scalar(token: str, schema: Effective, line: int, bracketed: bool = False) -> Value:
    if token.startswith('"'):
        decoded = unquote(token, line)
        return check_type(decoded, schema, line) if bracketed else decoded
    value: Value = token
    if token == "null" and schema.allows("null"):
        value = None
    elif schema.allows("boolean") and (
        token in ("true", "false")
        or (not schema.allows("string") and token in ("yes", "no", "on", "off"))
    ):
        value = token in ("true", "yes", "on")
    elif number_token(token) and (schema.allows("number") or schema.allows("integer")):
        number = Number(token)
        if schema.allows(value_kind(number)):
            value = number
    return check_type(value, schema, line)


def literal(token: str, schema: Effective) -> bool:
    return (
        number_token(token)
        and schema.allows("integer")
        or token == "null"
        and schema.allows("null")
        or token in ("true", "false")
        and schema.allows("boolean")
    )


def tree_value(tree: Tree, schema: Effective, line: int) -> Value:
    if isinstance(tree, str):
        return scalar(tree, schema, line, True)
    if isinstance(tree, list):
        check_type([], schema, line)
        return [tree_value(child, schema.item(), line) for child in tree]
    check_type({}, schema, line)
    if isinstance(tree, dict):
        return {
            key: tree_value(child, schema.property(key), line)
            for key, child in tree.items()
        }
    keys = schema.positions()
    result: Object = {}
    for index, (name, child) in enumerate(tree.entries):
        if name is None:
            if index >= len(keys):
                raise syntax(
                    line,
                    "too many positional arguments"
                    if keys
                    else "positional arguments require x-tacit-positional",
                )
            name = keys[index]
        if name in result:
            raise syntax(line, f"duplicate map key {name}")
        result[name] = tree_value(child, schema.property(name), line)
    return result


def inline(text: str, schema: Effective, line: int) -> Value:
    if opening(text) and schema.container():
        return tree_value(BracketParser(text, line).parse(), schema, line)
    if "\n" in text:
        raise syntax(line, "value and indented block")
    return scalar(text, schema, line)


def _empty(schema: Effective, line: int) -> Value:
    if schema.allows("object"):
        return {}
    if schema.allows("array"):
        return []
    if schema.allows("string"):
        return ""
    raise syntax(line, "missing value")


def _list(text: str, schema: Effective, line: int) -> list[Value]:
    return [inline(token, schema, line) for token in inline_list(text, line)]


def _type_names(tokens: list[str], line: int) -> Value:
    if not tokens or (len(tokens) == 1 and tokens[0].startswith('"')):
        return None
    names: list[Value] = []
    for token in tokens:
        name = unquote(token, line) if token.startswith('"') else token
        if name not in SCHEMA_TYPES:
            return None
        names.append(name)
    return names[0] if len(names) == 1 else names


def _schema_head(text: str, schema: Effective, line: int) -> Object | None:
    if text.startswith("enum "):
        return {"enum": _list(text[5:].strip(" "), Effective(schema.schema), line)}
    tokens = cells(text.removeprefix("type "), line)
    split = next(
        (index for index, token in enumerate(tokens) if assignment(token, line)),
        len(tokens),
    )
    prefix = tokens[:split]
    names = _type_names(prefix, line)
    if names is not None:
        key, value = "type", names
    elif (
        len(prefix) == 1
        and not prefix[0].startswith('"')
        and not opening(prefix[0])
        and any(char in prefix[0] for char in "#/:")
    ):
        key, value = "$ref", prefix[0]
    else:
        if split == 1 and split < len(tokens):
            raise syntax(line, "invalid JSON Schema type")
        return None
    tail = _named(assignments(" ".join(tokens[split:]), line), schema, line)
    if split < len(tokens) and not tail:
        raise syntax(line, "invalid named schema assignment")
    if key in tail:
        raise syntax(line, "duplicate schema keyword")
    return {key: value, **tail}


def _named(pairs: list[tuple[str, str]], schema: Effective, line: int) -> Object:
    result: Object = {}
    for key, token in pairs:
        if key in result:
            raise syntax(line, "duplicate key " + key)
        field = schema.property(key)
        head = None
        if (
            field.keyword("x-tacit-schema-syntax") == "subschema"
            and not opening(token)
            and not literal(token, field)
        ):
            head = _schema_head(token, field, line)
        result[key] = inline(token, field, line) if head is None else head
    return result


def _bare_record_pairs(
    text: str, schema: Effective, line: int
) -> list[tuple[str, str]]:
    if text.startswith('"') or table_header(text, line):
        return []
    tokens = cells(text, line)
    if len(tokens) < 4 or len(tokens) % 2:
        return []
    keys = [
        token.removesuffix(":") if len(token) > 1 else token for token in tokens[::2]
    ]
    if any(not schema.has_property(key) for key in keys):
        return []
    first = schema.property(keys[0])
    if first.allows("string") or first.container():
        return []
    return list(zip(keys, tokens[1::2]))


def _object_atom(text: str, schema: Effective, line: int) -> Value:
    shorthand = schema.keyword("x-tacit-schema-syntax") == "subschema"
    if shorthand and (head := _schema_head(text, schema, line)) is not None:
        return head
    packed = assignments(text, line)
    if packed:
        return _named(packed, schema, line)
    tokens = cells(text, line)
    positions = schema.positions()
    if not tokens:
        return _empty(schema, line)
    if positions and not schema.has_property(tokens[0]):
        comma_parts = cells(text, line, sep=",", positional=True)
        comma = len(comma_parts) > 1
        selected = inline_list(text, line, comma_parts) if comma else tokens
        pairs = []
        named = False
        for index, token in enumerate(selected):
            if comma and not token.startswith('"') and "=" in token:
                raise syntax(
                    line, "comma positional values cannot use named assignments"
                )
            pair = assignment(token, line)
            if pair is not None:
                named = True
                pairs.append(pair)
            elif opening(token):
                raise syntax(line, "quote a positional string starting with a bracket")
            elif named or (not token.startswith('"') and "=" in token):
                raise syntax(line, "positional value after a named value")
            elif index >= len(positions):
                raise syntax(line, "too many positional arguments")
            else:
                pairs.append((positions[index], token))
        return _named(pairs, schema, line)
    if len(tokens) == 1:
        return inline(text, schema, line)
    if len(tokens) % 2:
        raise syntax(line, "expected key and value pairs")
    pairs = []
    for spelling, token in zip(tokens[::2], tokens[1::2]):
        if spelling.startswith('"'):
            key = unquote(spelling, line)
        else:
            if any(map(protected_space, spelling)) or "=" in spelling:
                raise syntax(line, "invalid inline map pair")
            key = spelling.removesuffix(":") if len(spelling) > 1 else spelling
        if not token.startswith('"') and "=" in token:
            raise syntax(line, "quote values containing =")
        if shorthand and not schema.has_property(key):
            raise syntax(line, "unknown schema keyword")
        pairs.append((key, token))
    return _named(pairs, schema, line)


def _member_atom(text: str, schema: Effective, line: int) -> Value:
    is_open = opening(text)
    is_quoted = quoted(text, line)
    if is_open or is_quoted or literal(text, schema):
        try:
            return inline(text, schema, line)
        except TacitError:
            if (
                is_open
                or is_quoted
                or not schema.allows("array")
                or schema.allows("object")
                or schema.allows("string")
            ):
                raise
            return _list(text, schema.item(), line)
    shorthand = schema.keyword("x-tacit-schema-syntax")
    if shorthand == "type":
        names = _type_names(cells(text, line), line)
        if names is not None:
            return names
    if shorthand == "enum":
        return _list(text, Effective(schema.schema), line)
    if shorthand == "subschema":
        head = _schema_head(text, schema, line)
        if head is not None:
            return head
    if (
        schema.allows("array")
        and not schema.allows("object")
        and not schema.allows("string")
        and not schema.item().container()
    ):
        return _list(text, schema.item(), line)
    if schema.allows("object"):
        packed = assignments(text, line)
        if len(packed) > 1 or (packed and not schema.allows("string")):
            return _named(packed, schema, line)
        if not schema.allows("string"):
            if text.startswith("="):
                raise syntax(line, SPACED_EQUALS)
            return _object_atom(text, schema, line)
    return inline(text, schema, line)


AnchorKind = Literal["value", "header", "table_header"]
Anchor = tuple[AnchorKind, tuple[str, ...]]


@dataclass(slots=True)
class Trace:
    anchors: dict[Anchor, int] = field(default_factory=dict)
    comment_owners: dict[int, int] = field(default_factory=dict)
    header_reference: str | None = None


class Typer:
    def __init__(self, source: str, schema: Schema, trace: Trace | None = None) -> None:
        self.lines = physical_lines(source)
        self.document = Document(self.lines)
        self.schema = schema
        self.text_lines: set[int] = set()
        self.trace = trace
        self.path: tuple[str, ...] = ()

    @contextmanager
    def _at(self, segment: str | int) -> Iterator[None]:
        old = self.path
        if self.trace is not None:
            self.path = (*old, str(segment))
        try:
            yield
        finally:
            self.path = old

    def _anchor(self, line: int, kind: AnchorKind = "value") -> None:
        if self.trace is not None:
            self.trace.anchors.setdefault((kind, self.path), line)

    def _anchor_fields(self, fields: Object, line: int) -> None:
        if self.trace is not None:
            for name in fields:
                with self._at(name):
                    self._anchor(line)

    def _fold(
        self, body: str, start: int, end: int, *, root: bool = False
    ) -> tuple[str, int]:
        folded, following = self.document.fold(body, start, end, root=root)
        if self.trace is not None and following > start + 1:
            owner = self.lines[start].number
            for line in self.lines[start + 1 : following]:
                self.trace.comment_owners[line.number] = owner
        return folded, following

    def decode(self) -> Value:
        try:
            value = self.root()
        except TacitError as error:
            check_controls(self.lines, self.text_lines, error.line or 0)
            raise
        check_controls(self.lines, self.text_lines)
        return value

    def root(self) -> Value:
        schema = self.schema.root
        schema.positions()
        doc = self.document
        end = len(self.lines)
        first = doc.next(0, end)
        if first < end:
            line = self.lines[first]
            if (
                not line.indent
                and not schema.has_property("$schema")
                and line.text.startswith(("$schema ", "$schema: "))
            ):
                _, token = key_line(line.text, line.number)
                reference = (
                    unquote(token, line.number) if token.startswith('"') else token
                )
                self.schema.select_header(reference)
                self._anchor(line.number, "header")
                if self.trace is not None:
                    self.trace.header_reference = reference
                first = doc.next(first + 1, end)
        if first == end:
            return _empty(schema, 1)
        line = self.lines[first]
        self._anchor(line.number)
        body = line.text
        following = first + 1
        if opening(body) and schema.container():
            body, following = self._fold(body, first, end, root=True)
        if doc.next(following, end) == end:
            if (
                schema.only("array")
                and schema.item().only("array")
                and len(cells(body, line.number, 2)) > 1
            ):
                return self.array(schema, first, end, False)
            root_scalar = (
                opening(body)
                or quoted(body, line.number)
                or number_token(body)
                or body in ("true", "false", "null")
                or (
                    schema.allows("boolean")
                    and not schema.allows("string")
                    and body in ("yes", "no", "on", "off")
                )
                or not schema.container()
            )
            if root_scalar:
                return inline(body, schema, line.number)
        if not schema.container() and not schema.allows("string"):
            raise syntax(line.number, "block not allowed for this schema")
        return self.block(schema, first, end)

    def text(self, first: int, end: int) -> str:
        while end > first and self.lines[end - 1].trivia:
            end -= 1
        indent = self.lines[first].indent
        result = []
        for line in self.document.content(first, end):
            if line.raw.startswith(" " * line.indent + "#") and line.indent < indent:
                continue
            if line.raw and line.indent < indent:
                raise syntax(line.number, "text block dedented")
            self.text_lines.add(line.number)
            result.append(line.raw[indent:])
        return "\n".join(result)

    def member(
        self, text: str, schema: Effective, first: int, end: int, line: int
    ) -> Value:
        schema.positions()
        self._anchor(line)
        child = self.document.next(first, end)
        if not text:
            if child == end:
                return _empty(schema, line)
            if schema.allows("string") and not schema.container():
                parent_indent = self.lines[first - 1].indent
                while first < child:
                    candidate = self.lines[first]
                    if (
                        candidate.comment is not None
                        and candidate.indent > parent_indent
                    ):
                        break
                    first += 1
                return self.text(first, end)
            if not schema.container():
                raise syntax(line, "block not allowed for this schema")
            return self.block(schema, child, end)
        value = _member_atom(text, schema, line)
        if isinstance(value, dict) and not opening(text):
            self._anchor_fields(value, line)
        if child == end:
            return value
        if isinstance(value, dict) and not opening(text):
            return self.object(schema, child, end, value, record=True)
        raise syntax(line, "value and indented block")

    def object(
        self,
        schema: Effective,
        first: int,
        end: int,
        initial: Object | None = None,
        *,
        record: bool = False,
    ) -> Object:
        result: Object = {} if initial is None else dict(initial)
        doc = self.document
        indent = self.lines[first].indent
        index = first
        while index < end:
            line = self.lines[index]
            if line.indent != indent:
                raise syntax(line.number, "inconsistent indentation")
            body = line.text
            if marker(body):
                raise syntax(line.number, "list item in object")
            try:
                head, _ = key_line(body, line.number)
            except TacitError:
                head = ""
            field = schema.property(head)
            body, following = (
                self._fold(body, index, end)
                if field.container() or "=" in body
                else (body, index + 1)
            )
            stop = doc.children(following, end, indent)
            child = doc.next(following, stop)
            packed = assignments(body, line.number)
            continues = False
            if packed:
                members = _named(packed, schema, line.number)
                self._anchor_fields(members, line.number)
                if child < stop:
                    if not record:
                        raise syntax(line.number, "value and indented block")
                    continues = True
            else:
                name, token = key_line(body, line.number)
                slot = schema.property(name)
                if (
                    not token
                    and line.comment is not None
                    and not slot.container()
                    and child == stop
                ):
                    raise syntax(
                        line.number,
                        "value starts a comment; quote it"
                        if slot.allows("string")
                        else "missing value; # starts a comment",
                    )
                if token.startswith("="):
                    raise syntax(line.number, SPACED_EQUALS)
                pairs = _bare_record_pairs(body, schema, line.number)
                if pairs:
                    members = _named(pairs, schema, line.number)
                    self._anchor_fields(members, line.number)
                    if child < stop and not record:
                        raise syntax(line.number, "value and indented block")
                    continues = child < stop
                else:
                    if name in result:
                        raise syntax(line.number, "duplicate key " + name)
                    with self._at(name):
                        members = {
                            name: self.member(token, slot, following, stop, line.number)
                        }
            for name, value in members.items():
                if name in result:
                    raise syntax(line.number, "duplicate key " + name)
                result[name] = value
            if continues:
                result = self.object(schema, child, stop, result)
            index = doc.next(stop, end)
        return result

    def marked(
        self, body: str, item: Effective, line: Line, following: int, stop: int
    ) -> Value:
        payload = body[1:].strip(" ")
        child = self.document.next(following, stop)
        if not payload:
            return self.member("", item, following, stop, line.number)
        shorthand = item.keyword("x-tacit-schema-syntax") == "subschema"
        if (
            not quoted(payload, line.number)
            and not literal(payload, item)
            and not opening(payload)
            and (shorthand or (item.allows("object") and not item.allows("string")))
        ):
            if shorthand:
                prefix = payload.split(" ", 1)[0]
                packed = assignments(payload, line.number)
                if (
                    not packed
                    and not prefix.startswith('"')
                    and not prefix.endswith(":")
                    and (prefix in SCHEMA_TYPES or any(c in prefix for c in "#/:"))
                ):
                    shortcut = _schema_head(payload, item, line.number)
                    if shortcut is None:
                        raise syntax(line.number, "invalid marked subschema shorthand")
                    return (
                        self.object(item, child, stop, shortcut, record=True)
                        if child < stop
                        else shortcut
                    )
                if not packed:
                    key, token = key_line(payload, line.number)
                    if not token and not item.has_property(key):
                        raise syntax(line.number, "unknown schema keyword")
            virtual = Line(
                line.number,
                line.indent + 2,
                " " * (line.indent + 2) + payload,
                payload,
                line.comment,
            )
            original = self.document
            lines = self.lines
            try:
                self.lines = [virtual, *lines[following:stop]]
                self.document = Document(self.lines)
                return self.object(item, 0, len(self.lines), record=True)
            finally:
                self.lines = lines
                self.document = original
        if child < stop:
            raise syntax(line.number, "value and indented block")
        return inline(payload, item, line.number)

    def array(
        self, schema: Effective, first: int, end: int, marked: bool
    ) -> list[Value]:
        doc = self.document
        indent = self.lines[first].indent
        item = schema.item()
        result: list[Value] = []
        index = first
        while index < end:
            line = self.lines[index]
            body = line.text
            following = index + 1
            if item.container() and (
                marked or not item.only("array") or item.item().container()
            ):
                body, following = self._fold(body, index, end)
            if line.indent != indent or marker(body) != marked:
                raise syntax(line.number, "inconsistent list indentation or marker")
            stop = doc.children(following, end, indent)
            if not marked and (not item.container() or item.only("array")):
                child = doc.next(following, stop)
                if child < stop:
                    raise syntax(self.lines[child].number, "inconsistent indentation")
            if (
                not marked
                and not item.allows("string")
                and not item.container()
                and not opening(body)
            ):
                for token in cells(body, line.number):
                    with self._at(len(result)):
                        self._anchor(line.number)
                        result.append(inline(token, item, line.number))
            else:
                with self._at(len(result)):
                    self._anchor(line.number)
                    if marked:
                        result.append(self.marked(body, item, line, following, stop))
                    elif item.only("array"):
                        result.append(
                            [
                                inline(cell, item.item(), line.number)
                                for cell in cells(body, line.number, 2)
                            ]
                        )
                    else:
                        result.append(
                            self.member(body, item, following, stop, line.number)
                        )
            index = doc.next(stop, end)
        return result

    def records(self, item: Effective, first: int, end: int) -> list[Value]:
        doc = self.document
        heading = self.lines[first]
        indent = heading.indent
        result: list[Value] = []
        if table_header(heading.text, heading.number):
            self._anchor(heading.number, "table_header")
            keys = [
                unquote(field, heading.number) if field.startswith('"') else field
                for field in cells(heading.text, heading.number, 2)
            ]
            if len(keys) != len(set(keys)):
                raise syntax(heading.number, "duplicate table column")
            if any(
                "=" in field and not field.startswith('"')
                for field in cells(heading.text, heading.number, 2)
            ):
                raise syntax(heading.number, "quote object keys containing =")
            nested = any(
                not row.trivia and row.indent > indent
                for row in doc.content(first + 1, end)
            )
            index = doc.next(first + 1, end)
            while index < end:
                line = self.lines[index]
                stop = doc.children(index + 1, end, indent)
                child = doc.next(index + 1, stop)
                fields = cells(line.text, line.number, 1 if nested else 2)
                if (
                    len(fields) > len(keys)
                    or (not nested and len(fields) != len(keys))
                    or line.indent != indent
                ):
                    raise syntax(line.number, "incorrect table row")
                head = _named(list(zip(keys, fields)), item, line.number)
                with self._at(len(result)):
                    self._anchor(line.number)
                    self._anchor_fields(head, line.number)
                    result.append(
                        self.object(item, child, stop, head, record=True)
                        if child < stop
                        else head
                    )
                index = doc.next(stop, end)
            return result
        start = index = first
        seen: set[str] = set()
        while index < end:
            line = self.lines[index]
            if line.indent != indent:
                raise syntax(line.number, "inconsistent indentation")
            packed = assignments(line.text, line.number) or _bare_record_pairs(
                line.text, item, line.number
            )
            names = (
                [name for name, _ in packed]
                if packed
                else [key_line(line.text, line.number)[0]]
            )
            previous = index - 1
            while (
                previous >= start
                and self.lines[previous].trivia
                and self.lines[previous].comment is not None
            ):
                previous -= 1
            blank = previous >= start and self.lines[previous].trivia
            if index > start and (blank or seen.intersection(names)):
                with self._at(len(result)):
                    self._anchor(self.lines[start].number)
                    result.append(self.object(item, start, index, record=True))
                start = index
                seen.clear()
            seen.update(names)
            index = doc.next(doc.children(index + 1, end, indent), end)
        with self._at(len(result)):
            self._anchor(self.lines[start].number)
            result.append(self.object(item, start, end, record=True))
        return result

    def block(self, schema: Effective, first: int, end: int) -> Value:
        line = self.lines[first]
        if schema.allows("array") and (
            marker(line.text) or not schema.allows("object")
        ):
            if schema.item().only("object") and not marker(line.text):
                return self.records(schema.item(), first, end)
            return self.array(schema, first, end, marker(line.text))
        if schema.allows("object"):
            return self.object(schema, first, end)
        if schema.allows("string"):
            return self.text(first, end)
        raise type_error(line.number, "unexpected block")
