"""D1–D8 recursive explicit-container parser."""

from dataclasses import dataclass
from itertools import pairwise

from .chars import BOM, CONDITIONAL_SEPARATORS, control, protected_space
from .errors import TacitError, syntax
from .lexer import quote_end
from .parser import CLOSE, OPEN, SPACED_EQUALS, unquote


@dataclass(frozen=True, slots=True)
class Arguments:
    entries: list[tuple[str | None, "Tree"]]


Tree = str | list["Tree"] | dict[str, "Tree"] | Arguments


@dataclass(frozen=True, slots=True)
class Part:
    kind: str
    raw: str
    index: int
    child: Tree | None = None


_LIST_COLON = 'use `{a: 1}` for a map or quote `"a: 1"`'


class BracketParser:
    def __init__(self, text: str, line: int) -> None:
        self.text = text
        self.line = line

    def error(self, detail: str, offset: int) -> TacitError:
        return syntax(self.line, "invalid bracketed Tacit: " + detail)

    def punctuation(self, index: int) -> bool:
        char = self.text[index]
        next_char = self.text[index + 1 : index + 2]
        return char == "=" or (
            char in CONDITIONAL_SEPARATORS
            and (not next_char or next_char in CLOSE or next_char in " \n")
        )

    def parts(self, start: int) -> tuple[list[Part], int]:
        text = self.text
        close = OPEN[text[start]]
        parts: list[Part] = []
        index = start + 1
        while index < len(text):
            original = index
            char = text[index]
            if char == close:
                return parts, index + 1
            if char in CLOSE:
                raise self.error("unexpected closing bracket", index)
            if char in " \n":
                index += 1
                while index < len(text) and text[index] in " \n":
                    index += 1
                parts.append(Part("gap", text[original:index], original))
            elif char in OPEN:
                child, index = self.container(index)
                parts.append(Part("child", text[original:index], original, child))
            elif char == '"':
                index = quote_end(text, index, self.line)
                parts.append(Part("word", text[original:index], original))
            elif self.punctuation(index):
                index += 1
                parts.append(Part(char, char, original))
            else:
                while index < len(text):
                    char = text[index]
                    if (
                        char in OPEN
                        or char in CLOSE
                        or char == '"'
                        or control(char)
                        or (protected_space(char) and ord(char) != BOM)
                        or self.punctuation(index)
                    ):
                        break
                    index += 1
                if index == original:
                    detail = (
                        "quote words containing Unicode whitespace"
                        if protected_space(char)
                        else "invalid token"
                    )
                    raise self.error(detail, index)
                parts.append(Part("word", text[original:index], original))
        raise self.error("unclosed container", start)

    def container(self, start: int) -> tuple[Tree, int]:
        form = self.text[start]
        parts, end = self.parts(start)
        entries = _Entries(self, parts, form, end)
        return entries.parse(), end

    def parse(self) -> Tree:
        value, end = self.container(0)
        if end != len(self.text):
            raise self.error("unexpected text after closing bracket", end)
        return value


class _Entries:
    def __init__(
        self, parser: BracketParser, parts: list[Part], form: str, end: int
    ) -> None:
        self.parser = parser
        self.parts = parts
        self.form = form
        self.end = end
        self.comma = any(
            left.kind == "," and right.kind == "gap" for left, right in pairwise(parts)
        )
        self.index = self.after_gap(0)

    def kind(self, index: int) -> str:
        return self.parts[index].kind if index < len(self.parts) else "end"

    def after_gap(self, index: int) -> int:
        return index + int(self.kind(index) == "gap")

    def fail(self, detail: str) -> TacitError:
        index = (
            self.parts[self.index].index
            if self.index < len(self.parts)
            else self.end - 1
        )
        return self.parser.error(detail, index)

    def hint(self, key: str, separator: int) -> str:
        start = separator + 1
        end = self.after_gap(start)
        while end < len(self.parts) and self.kind(end) != (
            "," if self.comma else "gap"
        ):
            end += 1
        raw = "".join(part.raw for part in self.parts[start:end]).lstrip(" ")
        value = raw if raw and "\n" not in raw and len(raw) <= 20 else "…"
        if self.form == "{":
            return f"use `{{{key}: {value}}}` or `({key}={value})`"
        return f"use `{key}={value}`"

    def entry(self) -> Tree:
        kind = self.kind(self.index)
        if kind == ":" and self.form == "[":
            raise self.fail(_LIST_COLON)
        if kind not in ("child", "word"):
            raise self.fail("expected an entry")
        part = self.parts[self.index]
        self.index += 1
        if self.form == "[" and self.kind(self.index) == ":":
            raise self.fail(_LIST_COLON)
        if part.child is not None:
            return part.child
        if not self.comma or part.raw.startswith('"'):
            return part.raw
        raw = [part.raw]
        while self.kind(self.index) not in (",", "end"):
            item = self.parts[self.index]
            if item.kind == ":":
                if self.form == "[":
                    raise self.fail(_LIST_COLON)
                if self.form == "(":
                    raise self.fail("use `key=value` for named arguments")
                raise self.fail(
                    "quote values containing colon-space or use comma-space between map entries"
                )
            if item.kind not in ("gap", "word") or item.raw.startswith('"'):
                raise self.fail("expected a separator between entries")
            raw.append(item.raw.replace("\n", " "))
            self.index += 1
        return "".join(raw).rstrip(" ")

    def parse(self) -> Tree:
        values: list[Tree] = []
        members: dict[str, Tree] = {}
        arguments: list[tuple[str | None, Tree]] = []
        named = False
        while self.index < len(self.parts):
            head = self.parts[self.index]
            key = None
            after_key = self.after_gap(self.index + 1)
            separator = self.kind(after_key)
            if self.form == "(" and head.kind == "word" and separator == ":":
                raise self.fail(self.hint(head.raw, after_key))
            if self.form == "{" or (self.form == "(" and separator == "="):
                if head.kind != "word":
                    raise self.fail("expected a map key before the separator")
                after_separator = self.after_gap(after_key + 1)
                if self.form == "{":
                    if separator == "=":
                        raise self.fail(self.hint(head.raw, after_key))
                    if separator != ":":
                        raise self.fail(
                            "use `{a: 1}` or `(a=1)`"
                            if not members
                            else "quote values containing spaces or use comma-space between map entries"
                        )
                    if self.kind(after_separator) in ("end", ","):
                        raise self.fail("expected a value after the map key")
                    if after_separator == after_key + 1:
                        raise self.fail(self.hint(head.raw, after_key))
                elif after_key != self.index + 1 or after_separator != after_key + 1:
                    raise self.fail(SPACED_EQUALS)
                key = (
                    unquote(head.raw, self.parser.line)
                    if head.raw.startswith('"')
                    else head.raw
                )
                self.index = after_separator
            value = self.entry()
            if self.form == "{":
                assert key is not None
                if key in members:
                    raise self.fail("duplicate map key")
                members[key] = value
            elif self.form == "(":
                if named and key is None:
                    raise self.fail("positional argument after a named argument")
                named = named or key is not None
                arguments.append((key, value))
            else:
                values.append(value)
            after = self.after_gap(self.index)
            if self.kind(after) == "end":
                break
            if self.kind(after) == ",":
                following = self.after_gap(after + 1)
                if self.kind(following) == "end":
                    raise self.fail(
                        "remove the trailing comma or add an entry after it"
                    )
                if not self.comma or following == after + 1:
                    raise self.fail("use `, ` between entries")
                self.index = following
            elif not self.comma and after > self.index:
                self.index = after
            else:
                raise self.fail("expected a separator between entries")
        if self.form == "{":
            return members
        if self.form == "(":
            return Arguments(arguments)
        return values
