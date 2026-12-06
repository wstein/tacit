"""Structured reader and writer diagnostics."""

from typing import Literal

ErrorKind = Literal["syntax", "type", "schema"]


class TacitError(Exception):
    """A syntax, type or schema diagnostic."""

    def __init__(
        self,
        kind: ErrorKind,
        detail: str,
        *,
        line: int | None = None,
        column: int | None = None,
        schema_pointer: str | None = None,
    ) -> None:
        self.kind = kind
        self.detail = detail
        self.line = line
        self.column = column
        self.schema_pointer = schema_pointer
        location = (
            f"schema at {schema_pointer}"
            if schema_pointer is not None
            else f"line {line}" + (f", column {column}" if column is not None else "")
        )
        super().__init__(f"{location}: {detail}")


def syntax(line: int, detail: str, column: int | None = None) -> TacitError:
    return TacitError("syntax", detail, line=line, column=column)


def type_error(line: int, detail: str) -> TacitError:
    return TacitError("type", detail, line=line)


def schema_error(pointer: str, detail: str) -> TacitError:
    return TacitError("schema", detail, schema_pointer=pointer)
