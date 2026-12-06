"""Attach source comments to values, then reattach after formatting."""

from collections import defaultdict, deque
from dataclasses import dataclass

from .errors import TacitError
from .lexer import Line
from .schema import Schema
from .typer import Anchor, Trace, Typer
from .value import Value, stringify_json


@dataclass(frozen=True, slots=True)
class Comment:
    anchor: Anchor | None
    line: int
    indent: int
    text: str


@dataclass(frozen=True, slots=True)
class SourceLayout:
    comments: list[Comment]
    anchors: dict[Anchor, int]
    lines: list[Line]
    schema_reference: str | None

    def boundaries(self) -> frozenset[tuple[str, ...]]:
        return frozenset(
            comment.anchor[1]
            for comment in self.comments
            if comment.anchor is not None and comment.anchor[0] == "value"
        )


def decode_layout(source: str, schema: Schema) -> tuple[Value, SourceLayout]:
    trace = Trace()
    reader = Typer(source, schema, trace)
    value = reader.decode()
    lines = source.split("\n")
    ordered = sorted(
        trace.anchors.items(),
        key=lambda item: (item[1], item[0][0] == "value", len(item[0][1]), item[0][1]),
    )
    comments = []
    cursor = 0
    for line in reader.lines:
        if line.comment is None or line.number in reader.text_lines:
            continue
        inline = line.comment != line.indent
        target = trace.comment_owners.get(line.number, line.number + (not inline))
        while cursor < len(ordered) and ordered[cursor][1] < target:
            cursor += 1
        anchor = ordered[cursor][0] if cursor < len(ordered) else None
        text = lines[line.number - 1].removesuffix("\r")[line.comment :]
        comments.append(Comment(anchor, line.number, line.indent, text))
    return value, SourceLayout(
        comments, trace.anchors, reader.lines, trace.header_reference
    )


def _nearest(anchor: Anchor | None, target: SourceLayout, eof: int) -> int | None:
    if anchor is None:
        return eof
    if anchor in target.anchors:
        return target.anchors[anchor]
    kind, path = anchor
    if kind == "table_header":
        return _nearest(("value", (*path, "0")), target, eof)
    if kind == "value" and path:
        return _nearest(("value", path[:-1]), target, eof)
    return min(target.anchors.values(), default=None)


def restore_comments(
    output: str, expected_value: Value, original: SourceLayout, schema: Schema
) -> str | None:
    """Return no result if comment order or decoded data would change."""
    try:
        _, target = decode_layout(output, schema)
        lines = output.split("\n")
        existing = {comment.line: comment.text for comment in target.comments}
        reusable: dict[tuple[Anchor | None, str], deque[int]] = defaultdict(deque)
        for comment in target.comments:
            reusable[comment.anchor, comment.text].append(comment.line)

        offsets: dict[int, list[str]] = defaultdict(list)
        replaced = set()
        previous = 0
        for comment in original.comments:
            offset = _nearest(comment.anchor, target, len(lines))
            if offset is None or offset < previous:
                return None
            previous = offset
            indent = (
                target.lines[offset - 1].indent
                if offset <= len(target.lines)
                else comment.indent
            )
            offsets[offset].append(" " * indent + comment.text)
            copies = reusable[comment.anchor, comment.text]
            if copies:
                replaced.add(copies.popleft())

        candidate_lines: list[str] = []
        expected_comments: list[str] = []
        for offset, line in enumerate(lines, start=1):
            additions = offsets.get(offset, [])
            candidate_lines.extend(additions)
            expected_comments.extend(added.lstrip(" ") for added in additions)
            if offset not in replaced:
                candidate_lines.append(line)
                if offset in existing:
                    expected_comments.append(existing[offset])
        candidate = "\n".join(candidate_lines)
        decoded, actual = decode_layout(candidate, schema)
        if (
            stringify_json(decoded) == stringify_json(expected_value)
            and [comment.text for comment in actual.comments] == expected_comments
        ):
            return candidate
    except TacitError:
        return None
    return None
