"""Physical source lines and quote-aware structural scanning."""

from dataclasses import dataclass

from .chars import control
from .errors import TacitError, syntax
from .value import surrogate


@dataclass(frozen=True, slots=True)
class Line:
    number: int
    indent: int
    raw: str
    text: str
    comment: int | None

    @property
    def trivia(self) -> bool:
        return not self.text


def quote_end(text: str, start: int, line: int) -> int:
    index = start + 1
    while index < len(text):
        char = text[index]
        if char == '"':
            return index + 1
        if char == "\\":
            index += 1
        index += 1
    raise syntax(line, "unclosed quoted string")


def comment_offset(text: str) -> int | None:
    indent = len(text) - len(text.lstrip(" "))
    if text[indent : indent + 1] == "#":
        return indent
    index = indent
    while index < len(text):
        char = text[index]
        if char == '"' and (index == indent or text[index - 1] in " =[{("):
            try:
                index = quote_end(text, index, 1)
            except TacitError:
                return None
            continue
        if (
            char == "#"
            and text[index - 1 : index] == " "
            and text[index + 1 : index + 2] == " "
        ):
            return index
        index += 1
    return None


def physical_lines(source: str) -> list[Line]:
    rows = source.split("\n")
    lines: list[Line] = []
    for index, row in enumerate(rows):
        if index < len(rows) - 1:
            row = row.removesuffix("\r")
        raw = row.rstrip(" ")
        indent = len(raw) - len(raw.lstrip(" "))
        comment = comment_offset(row)
        text = raw[indent:comment].rstrip(" ")
        lines.append(Line(index + 1, indent, raw, text, comment))
    return lines


def check_controls(
    lines: list[Line], text_lines: set[int], limit: int | None = None
) -> None:
    for line in lines:
        literal = line.number in text_lines
        for offset, char in enumerate(line.raw):
            if surrogate(char):
                raise syntax(line.number, "unpaired surrogate in source", offset + 1)
            if not control(char):
                continue
            in_comment = line.comment is not None and offset >= line.comment
            if char == "\t":
                if literal or in_comment or (limit is not None and line.number > limit):
                    continue
                raise syntax(
                    line.number, "Tab is not allowed here. Use a space.", offset + 1
                )
            code = f"{ord(char):04X}"
            detail = f"control character U+{code} is not allowed"
            if not (literal or in_comment):
                detail += f'; use an escape such as "\\u{code}" in a quoted string'
            raise syntax(line.number, detail, offset + 1)
