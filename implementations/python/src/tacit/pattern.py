"""Translate the portable patternProperties dialect to Python regular expressions."""

import re
from functools import lru_cache

_SPACE = r"\u0009-\u000d \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
_NONSPACE = (
    r"\u0000-\u0008\u000e-\u001f\u0021-\u009f\u00a1-\u167f"
    r"\u1681-\u1fff\u200b-\u2027\u202a-\u202e\u2030-\u205e"
    r"\u2060-\u2fff\u3001-\ufefe\uff00-\U0010ffff"
)
_WORD = "[A-Za-z0-9_]"
_BOUNDARY = rf"(?:(?<!{_WORD})(?={_WORD})|(?<={_WORD})(?!{_WORD}))"
_IDENTITY = r"^$\.*+?()[]{}|/"
_REPEAT = re.compile(r"\{[0-9]+(?:,[0-9]*)?\}")
_HEX = frozenset("0123456789abcdefABCDEF")


@lru_cache(maxsize=256)
def compile_pattern(pattern: str) -> re.Pattern[str]:
    if len(pattern) > 4096:
        raise ValueError("pattern exceeds 4096 characters")
    parts = []
    pos = 0
    in_class = False
    class_left = None
    class_range = False
    stack = []
    quantified = False
    atom = False
    while pos < len(pattern):
        ch = pattern[pos]
        pos += 1
        if ch == "\\":
            if pos == len(pattern):
                raise ValueError("unfinished escape")
            ch = pattern[pos]
            pos += 1
            if ch in "sS":
                value = _SPACE if ch == "s" else _NONSPACE
                parts.append(value if in_class else "[" + value + "]")
            elif ch in "dDwWtnrfv" or in_class and ch == "b":
                parts.append("\\" + ch)
            elif ch in "bB" and not in_class:
                parts.append(_BOUNDARY if ch == "b" else f"(?!{_BOUNDARY})")
                atom = False
                continue
            elif ch == "0" and (
                pos == len(pattern) or pattern[pos] not in "0123456789"
            ):
                parts.append(r"\x00")
            elif (
                ch == "c"
                and pos < len(pattern)
                and pattern[pos].isascii()
                and pattern[pos].isalpha()
            ):
                parts.append(re.escape(chr(ord(pattern[pos]) & 31)))
                pos += 1
            elif ch in "xu":
                if ch == "u" and pattern[pos : pos + 1] == "{":
                    end = pattern.find("}", pos + 1)
                    digits = pattern[pos + 1 : end] if end >= 0 else ""
                    pos = end + 1
                else:
                    width = 2 if ch == "x" else 4
                    digits = pattern[pos : pos + width]
                    pos += width
                    if len(digits) != width:
                        raise ValueError("invalid hexadecimal escape")
                if not digits or any(digit not in _HEX for digit in digits):
                    raise ValueError("invalid hexadecimal escape")
                point = int(digits, 16)
                if point > 0x10FFFF or 0xD800 <= point <= 0xDFFF:
                    raise ValueError("expected a Unicode scalar escape")
                parts.append(re.escape(chr(point)))
            elif ch in _IDENTITY or in_class and ch == "-":
                parts.append(re.escape(ch))
            else:
                raise ValueError("invalid or unsupported escape")
            if in_class:
                is_literal = ch not in "dDwWsS"
                if class_range and not is_literal:
                    raise ValueError("class ranges require two literal endpoints")
                class_left = None if class_range else is_literal
                class_range = False
            atom, quantified = True, False
        elif in_class:
            if ch == "]":
                parts.append(ch)
                in_class, atom, quantified = False, True, False
            elif ch == "-" and class_left is not None and pattern[pos : pos + 1] != "]":
                if not class_left:
                    raise ValueError("class ranges require two literal endpoints")
                parts.append(ch)
                class_left, class_range = None, True
            else:
                parts.append(re.escape(ch))
                class_left, class_range = (None if class_range else True), False
        elif ch == "[":
            negative = pattern[pos : pos + 1] == "^"
            if negative:
                pos += 1
            if pattern[pos : pos + 1] == "]":
                parts.append(r"[\s\S]" if negative else "(?!)")
                pos += 1
                atom, quantified = True, False
            else:
                parts.append("[^" if negative else "[")
                in_class = True
                class_left, class_range = None, False
        elif ch == "(":
            if pattern[pos : pos + 1] == "?":
                if pattern[pos : pos + 2] != "?:":
                    raise ValueError("unsupported group")
                pos += 2
            stack.append(ch)
            if len(stack) > 64:
                raise ValueError("group nesting exceeds 64 levels")
            parts.append("(?:")
            atom = False
        elif ch == ")":
            if not stack:
                raise ValueError("unmatched closing parenthesis")
            stack.pop()
            parts.append(ch)
            atom, quantified = True, False
        elif ch in "^$|":
            parts.append({"^": r"\A", "$": r"\Z", "|": "|"}[ch])
            atom = False
        elif ch in "*+?{":
            if not atom or quantified:
                raise ValueError("invalid quantifier")
            if ch == "{":
                match = _REPEAT.match(pattern, pos - 1)
                if not match:
                    raise ValueError("invalid repetition")
                bounds = match[0][1:-1].split(",")
                if any(int(bound) > 65535 for bound in bounds if bound):
                    raise ValueError("repetition count exceeds 65,535")
                parts.append(
                    "{"
                    + ",".join(str(int(bound)) if bound else "" for bound in bounds)
                    + "}"
                )
                pos = match.end()
            else:
                parts.append(ch)
            if pattern[pos : pos + 1] == "?":
                parts.append("?")
                pos += 1
            quantified = True
        elif ch in "]}":
            raise ValueError("unmatched closing delimiter")
        else:
            parts.append(r"[^\n\r\u2028\u2029]" if ch == "." else re.escape(ch))
            atom, quantified = True, False
    if in_class or stack:
        raise ValueError("unclosed class or group")
    try:
        return re.compile("".join(parts), re.ASCII)
    except (re.error, OverflowError, RecursionError) as error:
        raise ValueError(str(error)) from error
