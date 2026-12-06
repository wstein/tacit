"""A file-based command-line layer on top of the in-memory codec."""

import argparse
import sys
from pathlib import Path

from . import (
    DecodeOptions,
    EncodeOptions,
    Schema,
    TacitError,
    Value,
    decode,
    encode,
    parse_json,
    stringify_json,
)


def _read(path: Path) -> str:
    # Preserve lone CR for the lexer; universal newline translation would hide it.
    return path.read_bytes().decode("utf-8")


def _schema_value(path: Path) -> Value:
    source = _read(path)
    return (
        decode(source, Schema.meta_light())
        if path.suffix == ".tacit"
        else parse_json(source)
    )


def _registry(directories: list[Path]) -> list[Value]:
    return [
        _schema_value(path)
        for directory in directories
        for path in sorted(directory.rglob("*"))
        if path.is_file()
        and (path.name.endswith(".schema.json") or path.name.endswith(".schema.tacit"))
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description="Tacit Draft 0.10 Core")
    operations = parser.add_subparsers(dest="command", required=True)
    for name in ("decode", "encode"):
        command = operations.add_parser(name)
        command.add_argument("schema", type=Path)
        command.add_argument("file", type=Path)
        command.add_argument("--strict", action="store_true")
        command.add_argument("--registry", type=Path, action="append", default=[])
        command.add_argument("--draft", default="")
        if name == "encode":
            for flag in (
                "inline-lists",
                "inline-maps",
                "markers",
                "tables",
                "flat-brackets",
            ):
                command.add_argument(
                    "--" + flag, action=argparse.BooleanOptionalAction, default=False
                )
            command.add_argument(
                "--key-colon", choices=("omit", "maps", "prefer"), default="omit"
            )
            command.add_argument(
                "--boolean-style",
                choices=("true-false", "yes-no", "on-off"),
                default="true-false",
            )
            command.add_argument(
                "--list-separator", choices=("auto", "space", "comma"), default="auto"
            )
            command.add_argument("--header", dest="schema_ref", nargs="?", const=True)
    args = parser.parse_args()
    try:
        schema = _schema_value(args.schema)
        registry = _registry(args.registry)
        source = _read(args.file)
        if args.command == "decode":
            decoded = decode(
                source, schema, DecodeOptions(registry, args.draft, args.strict)
            )
            print(stringify_json(decoded))
        else:
            options = EncodeOptions(
                registry=registry,
                draft=args.draft,
                strict=args.strict,
                key_colon=args.key_colon,
                boolean_style=args.boolean_style,
                list_separator=args.list_separator,
                inline_lists=args.inline_lists,
                inline_maps=args.inline_maps,
                markers=args.markers,
                tables=args.tables,
                flat_brackets=args.flat_brackets,
                schema_ref=args.schema.name
                if args.schema_ref is True
                else args.schema_ref,
            )
            sys.stdout.write(encode(parse_json(source), schema, options))
    except (OSError, ValueError, TacitError) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
