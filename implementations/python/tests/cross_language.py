"""JSONL driver used by the cross-language comparison."""

import sys

from corpus import fixture_options, fixture_schema, mapping, string

from tacit import Object, TacitError, decode, encode, parse_json, stringify_json


def reply(request: Object) -> Object:
    fixture = request.get("fixture")
    settings = request if fixture is None else mapping(fixture)
    try:
        options = fixture_options(mapping(settings.get("options", {})))
        schema = fixture_schema(settings.get("schema"), options)
        result: Object = {}
        if fixture is not None:
            source = string(settings.get("input", settings.get("text")))
            decoded = decode(source, schema, options)
            output = encode(decoded, schema, options)
            return {
                "value": decoded,
                "text": output,
                "roundtrip": decode(output, schema, options),
            }
        if "text" in settings:
            result["value"] = decode(string(settings["text"]), schema, options)
        if "value" in settings:
            output = encode(settings["value"], schema, options)
            result["text"] = output
            result["roundtrip"] = decode(output, schema, options)
        if "recordSource" in settings:
            result["record"] = decode(string(settings["recordSource"]), schema, options)
        return result
    except TacitError as error:
        # Diagnostic positions are native integers rather than Tacit values.
        from tacit import Number

        diagnostic: Object = {"kind": error.kind, "detail": error.detail}
        if error.line is not None:
            diagnostic["line"] = Number(str(error.line))
        if error.column is not None:
            diagnostic["column"] = Number(str(error.column))
        if error.schema_pointer is not None:
            diagnostic["schemaPointer"] = error.schema_pointer
        return {"diagnostic": diagnostic}


def main() -> None:
    for source in sys.stdin:
        print(stringify_json(reply(mapping(parse_json(source)))))


if __name__ == "__main__":
    main()
