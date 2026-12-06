"""A file-based command-line layer on top of the in-memory codec."""

from __future__ import annotations

import argparse
import re
import sys
from collections.abc import Sequence
from pathlib import Path
from urllib.parse import unquote as url_unquote
from urllib.parse import urlsplit

from . import (
    DecodeOptions,
    EncodeOptions,
    FormatConfig,
    FormatterOptions,
    Schema,
    TacitError,
    Value,
    decode,
    encode,
    format,
    parse_json,
    stringify_json,
)
from .lexer import physical_lines
from .parser import key_line, unquote

_META_SCHEMA = re.compile(
    r"https?://json-schema\.org/(?:draft-0[3467]/schema|draft/(?:2019-09|2020-12)/schema)#?"
)


class _MissingSchema(ValueError):
    pass


def _read(path: Path) -> str:
    # Preserve lone CR for the lexer; universal newline translation would hide it.
    return path.read_bytes().decode("utf-8")


def _schema_id(value: Value) -> str | None:
    if not isinstance(value, dict):
        return None
    identifier = value.get("$id", value.get("id"))
    return identifier.removesuffix("#") if isinstance(identifier, str) else None


def _header(source: str) -> str | None:
    for line in physical_lines(source):
        if line.trivia:
            continue
        if not line.indent and line.text.startswith(("$schema ", "$schema: ")):
            _, token = key_line(line.text, line.number)
            return unquote(token, line.number) if token.startswith('"') else token
        break
    return None


def _schema_value(
    path: Path, registry: Sequence[Value] = (), parents: frozenset[Path] = frozenset()
) -> Value:
    source = _read(path)
    if path.suffix != ".tacit":
        return parse_json(source)
    path = path.resolve()
    if path in parents:
        raise ValueError(f"Circular schema header at {path}")
    reference = _header(source)
    if reference is None or _META_SCHEMA.fullmatch(reference):
        return decode(source, Schema.meta_light())

    uri = urlsplit(reference)
    if not uri.scheme or uri.scheme == "file":
        target = Path(url_unquote(uri.path))
        meta_schema = _schema_value(path.parent / target, registry, parents | {path})
    else:
        identifier = reference.removesuffix("#")
        for document in registry:
            if _schema_id(document) == identifier:
                meta_schema = document
                break
        else:
            try:
                candidate = decode(source, Schema.meta_light())
            except TacitError:
                candidate = None
            if _schema_id(candidate) == identifier:
                return candidate
            raise _MissingSchema(f"Schema {reference} is absent from the registry")
    return decode(source, meta_schema, DecodeOptions(registry))


def _registry(directories: list[Path]) -> list[Value]:
    paths = sorted(
        {
            path.resolve()
            for directory in directories
            for path in directory.rglob("*")
            if path.is_file() and path.suffix in {".json", ".tacit"}
        }
    )
    registry: list[Value] = []
    ids: dict[str, tuple[Path, Value]] = {}

    def add(path: Path, schema: Value) -> None:
        identifier = _schema_id(schema)
        if identifier is not None:
            if identifier in ids:
                previous, registered = ids[identifier]
                if stringify_json(registered) != stringify_json(schema):
                    raise ValueError(
                        f"Conflicting registry schema {identifier} in {previous} and {path}"
                    )
                return
            ids[identifier] = (path, schema)
        registry.append(schema)

    for path in paths:
        if path.suffix == ".json":
            add(path, _schema_value(path))

    pending = [path for path in paths if path.suffix == ".tacit"]
    while pending:
        deferred: list[Path] = []
        missing: list[str] = []
        for path in pending:
            try:
                add(path, _schema_value(path, registry))
            except _MissingSchema as error:
                deferred.append(path)
                missing.append(f"{path}: {error}")
        if len(deferred) == len(pending):
            raise ValueError(
                "Unresolved registry schema headers:\n"
                + "\n".join(missing)
                + "\nURLs are not fetched. Use --registry or a local path."
            )
        pending = deferred
    return registry


def _format_schema(
    path: Path, source: str, registry: Sequence[Value]
) -> Schema | Value:
    reference = _header(source)
    if reference is None:
        raise ValueError(
            "Provide a schema and Tacit input, or a Tacit document with a schema header"
        )
    if _META_SCHEMA.fullmatch(reference):
        return Schema.meta_light()
    uri = urlsplit(reference)
    if not uri.scheme or uri.scheme == "file":
        return _schema_value(path.parent / Path(url_unquote(uri.path)), registry)
    identifier = reference.removesuffix("#")
    for value in registry:
        if _schema_id(value) == identifier:
            return value
    raise _MissingSchema(f"Schema {reference} is absent from the registry")


def _add_writer_flags(command: argparse.ArgumentParser) -> None:
    for flag in (
        "inline-lists",
        "inline-maps",
        "markers",
        "tables",
        "flat-brackets",
        "compact",
        "positional",
        "comments",
    ):
        command.add_argument("--" + flag, action=argparse.BooleanOptionalAction)
    command.add_argument("--key-colon", choices=("omit", "maps", "prefer"))
    command.add_argument("--boolean-style", choices=("true-false", "yes-no", "on-off"))
    command.add_argument("--list-separator", choices=("auto", "space", "comma"))
    command.add_argument("--header", dest="schema_ref", nargs="?", const=True)
    command.add_argument("--format-config", type=Path)
    command.add_argument("--schema-format", action="store_true")
    command.add_argument("--line-width", type=int)
    command.add_argument("--list-width", type=int)


def _comment_fallback() -> None:
    print("warning: comments prevented reformatting, output unchanged", file=sys.stderr)


def _writer_options(
    args: argparse.Namespace, registry: Sequence[Value]
) -> EncodeOptions | FormatterOptions:
    reference = args.schema.name if args.schema_ref is True else args.schema_ref
    if (
        args.command == "format"
        or args.schema_format
        or any(
            flag is not None
            for flag in (
                args.format_config,
                args.compact,
                args.positional,
                args.comments,
                args.line_width,
                args.list_width,
            )
        )
    ):
        sidecar = (
            FormatConfig(parse_json(_read(args.format_config)))
            if args.format_config is not None
            else None
        )
        return FormatterOptions(
            registry=registry,
            draft=args.draft,
            strict=args.strict,
            format_config=sidecar,
            schema_format=args.schema_format,
            compact=args.compact,
            line_width=args.line_width,
            list_width=args.list_width,
            key_colon=args.key_colon,
            boolean_style=args.boolean_style,
            list_separator=args.list_separator,
            positional=args.positional,
            inline_lists=args.inline_lists,
            inline_maps=args.inline_maps,
            markers=args.markers,
            tables=args.tables,
            comments=args.comments,
            flat_brackets=bool(args.flat_brackets),
            schema_ref=reference,
            on_comment_fallback=_comment_fallback,
        )
    return EncodeOptions(
        registry=registry,
        draft=args.draft,
        strict=args.strict,
        key_colon=args.key_colon or "omit",
        boolean_style=args.boolean_style or "true-false",
        list_separator=args.list_separator or "auto",
        inline_lists=bool(args.inline_lists),
        inline_maps=bool(args.inline_maps),
        markers=bool(args.markers),
        tables=bool(args.tables),
        flat_brackets=bool(args.flat_brackets),
        schema_ref=reference,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Tacit Draft 0.10")
    operations = parser.add_subparsers(dest="command", required=True)
    for name in ("decode", "encode", "format"):
        command = operations.add_parser(name)
        command.add_argument("schema", type=Path)
        command.add_argument("file", type=Path, nargs="?" if name == "format" else None)
        command.add_argument("--strict", action="store_true")
        command.add_argument("--registry", type=Path, action="append", default=[])
        command.add_argument("--draft", default="")
        if name != "decode":
            _add_writer_flags(command)
    args = parser.parse_args()
    try:
        registry = _registry(args.registry)
        schema: Schema | Value
        if args.file is None:
            source = _read(args.schema)
            schema = _format_schema(args.schema, source, registry)
        else:
            schema = _schema_value(args.schema, registry)
            source = _read(args.file)
        if args.command == "decode":
            decoded = decode(
                source, schema, DecodeOptions(registry, args.draft, args.strict)
            )
            print(stringify_json(decoded))
        else:
            options = _writer_options(args, registry)
            if args.command == "format":
                assert isinstance(options, FormatterOptions)
                sys.stdout.write(format(source, schema, options))
            else:
                sys.stdout.write(encode(parse_json(source), schema, options))
    except (OSError, ValueError, TacitError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
