"""Structural tokens and source spans selected by the typer."""

from collections.abc import Iterator

from .chars import protected_space
from .errors import syntax
from .lexer import Line, check_controls, quote_end
from .value import parse_json

OPEN = {"[": "]", "{": "}", "(": ")"}
CLOSE = frozenset(OPEN.values())
SPACED_EQUALS = "remove the spaces around `=` or use `: `"


def unquote(text: str, line: int) -> str:
    try:
        value = parse_json(text)
    except ValueError as error:
        raise syntax(line, "invalid quoted string") from error
    if not isinstance(value, str):
        raise syntax(line, "expected a quoted string")
    return value


def quoted(text: str, line: int) -> bool:
    return text.startswith('"') and quote_end(text, 0, line) == len(text)


def marker(text: str) -> bool:
    return text == "-" or text.startswith("- ")


def opening(text: str) -> bool:
    return text[:1] in OPEN


def _balanced(
    text: str, start: int, stack: list[str], line: int, stop_at_empty: bool
) -> int:
    index = start
    while index < len(text):
        char = text[index]
        if char == '"' and (stack or index == start or text[index - 1] in " =[{("):
            index = quote_end(text, index, line)
            continue
        if char in OPEN and (stack or index == start or text[index - 1] in " ="):
            stack.append(OPEN[char])
        elif char in CLOSE and stack:
            if stack[-1] != char:
                return -1
            stack.pop()
            if stop_at_empty and not stack:
                return index + 1
        index += 1
    return index


def boundary(text: str, start: int, line: int) -> int | None:
    stack: list[str] = []
    end = _balanced(text, start, stack, line, True)
    return end if end >= 0 and not stack else None


def cells(
    text: str, line: int, width: int = 1, sep: str = " ", *, positional: bool = False
) -> list[str]:
    parts = []
    index = start = 0
    while index < len(text):
        char = text[index]
        if char == '"' and (index == start or text[index - 1] in " =[{("):
            index = quote_end(text, index, line)
            continue
        if (
            char in OPEN
            and (sep != "," or positional)
            and (
                index == start
                or text[index - 1] == "="
                or (positional and text[index - 1] == " ")
            )
        ):
            end = boundary(text, index, line)
            if end is not None:
                index = end
                continue
        if char != sep:
            index += 1
            continue
        end = index + 1
        while end < len(text) and text[end] == " ":
            end += 1
        separates = (
            end - index >= width if sep == " " else end > index + 1 or end == len(text)
        )
        if separates:
            part = text[start:index]
            if part or sep != " ":
                parts.append(part)
            start = end if sep == " " else min(index + 2, len(text))
        index = end
    rest = text[start:]
    if rest or sep != " ":
        parts.append(rest)
    return parts


def key_line(text: str, line: int) -> tuple[str, str]:
    if not text:
        raise syntax(line, "expected a key")
    if text.startswith('"'):
        end = quote_end(text, 0, line)
        key = unquote(text[:end], line)
    else:
        end = 0
        while end < len(text) and text[end] != " ":
            if end > 0 and text[end] == ":" and text[end + 1 : end + 2] in ("", " "):
                break
            end += 1
        key = text[:end]
        if "=" in key:
            raise syntax(line, "quote object keys containing =")
    if text[end : end + 1] == ":":
        end += 1
    tail = text[end:]
    if tail and not tail.startswith(" "):
        raise syntax(line, "expected space after key")
    return key, tail.strip(" ")


def assignment(token: str, line: int) -> tuple[str, str] | None:
    quoted_key = token.startswith('"')
    if quoted_key:
        offset = quote_end(token, 0, line)
        if token[offset : offset + 1] != "=":
            return None
    else:
        offset = token.find("=")
    if offset <= 0 or offset == len(token) - 1:
        return None
    key, value = token[:offset], token[offset + 1 :]
    if not quoted_key and (opening(key) or any(map(protected_space, key))):
        return None
    return (unquote(key, line) if quoted_key else key), value


def assignments(text: str, line: int) -> list[tuple[str, str]]:
    result = []
    for token in cells(text, line):
        pair = assignment(token, line)
        if pair is None:
            return []
        result.append(pair)
    return result


def spaced_assignment(text: str, line: int) -> bool:
    tokens = cells(text, line)
    if text.startswith("= "):
        return True
    return any(
        token == "="
        or (token.endswith("=") and i + 1 < len(tokens))
        or (token.startswith("=") and i != 0)
        for i, token in enumerate(tokens)
    )


def inline_list(text: str, line: int, parts: list[str] | None = None) -> list[str]:
    comma = cells(text, line, sep=",") if parts is None else parts
    if len(comma) == 1 and text.startswith(","):
        raise syntax(line, "invalid bare inline list item")
    tokens = comma if len(comma) > 1 else cells(text, line)
    for token in tokens:
        if token.startswith('"'):
            unquote(token, line)
        elif (
            not token
            or token.startswith(",")
            or token.endswith(",")
            or opening(token)
            or (len(comma) > 1 and ('"' in token or ", " in token or edge_space(token)))
        ):
            raise syntax(line, "invalid bare inline list item")
    return tokens


def edge_space(text: str) -> bool:
    return bool(text) and (protected_space(text[0]) or protected_space(text[-1]))


def table_header(text: str, line: int) -> bool:
    if text.startswith('"'):
        return False
    first = text.find(" ")
    if first < 1:
        return False
    head = text[:first]
    rest = text[first:]
    return (
        rest.startswith("  ")
        and bool(rest.strip(" "))
        and not protected_space(rest.lstrip(" ")[0])
        and not any(char == "=" or protected_space(char) for char in head)
    )


class Document:
    """A sequence of positioned lines, with lazy indentation boundaries."""

    def __init__(self, lines: list[Line]) -> None:
        self.lines = lines

    def next(self, start: int, end: int) -> int:
        while start < end and self.lines[start].trivia:
            start += 1
        return start

    def children(self, start: int, end: int, indent: int) -> int:
        while start < end:
            line = self.lines[start]
            if not line.trivia and line.indent <= indent:
                break
            start += 1
        return start

    def content(self, start: int, end: int) -> Iterator[Line]:
        yield from (self.lines[index] for index in range(start, end))

    def fold(self, text: str, start: int, end: int, *, root: bool) -> tuple[str, int]:
        line = self.lines[start]
        stack: list[str] = []
        if _balanced(text, 0, stack, line.number, False) < 0:
            if (
                root
                and self.next(start + 1, end) < end
                and boundary(text, 0, line.number) is None
            ):
                raise syntax(line.number, "invalid or unclosed multiline container")
            return text, start + 1
        if not stack:
            return text, start + 1
        assembled = [text]
        for index in range(start + 1, end):
            continuation = self.lines[index]
            if continuation.trivia:
                continue
            check_controls([continuation], set())
            body = continuation.text
            if continuation.indent <= line.indent and body[:1] not in CLOSE:
                break
            if (
                len(stack) == len(assembled) == 1
                and continuation.indent == line.indent
                and body.startswith(stack[-1] + " ")
                and "=" not in body
            ):
                break
            if _balanced(body, 0, stack, line.number, False) < 0:
                break
            assembled.append(body)
            if not stack:
                return "\n".join(assembled), index + 1
        if root and boundary(text, 0, line.number) is None:
            raise syntax(line.number, "invalid or unclosed multiline container")
        # A failed continuation is tentative until the typer selects a value form.
        return text, start + 1
