"""Generate a portable MoonBit test driver from the shared Tacit corpus."""
import argparse
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile


class NumericToken(str):
    """Preserve the exact spelling from JSON fixture numbers."""


def parse(path):
    return json.loads(path.read_text(encoding="utf-8"), parse_int=NumericToken, parse_float=NumericToken)


def string(value):
    # MoonBit requires escapes for Unicode line separators and uses explicit
    # Unicode escapes for backspace and form feed. Keep escaped backslashes intact.
    literal = json.dumps(value, ensure_ascii=False).replace("\u2028", r"\u2028").replace("\u2029", r"\u2029")
    controls = {r"\b": r"\u0008", r"\f": r"\u000c"}
    return re.sub(r"\\\\|\\[bf]", lambda match: controls.get(match[0], match[0]), literal)


def moon_value(value):
    if isinstance(value, NumericToken):
        return f"Number({string(value)})"
    if isinstance(value, str):
        return f"Text({string(value)})"
    if isinstance(value, bool):
        return f"Bool({str(value).lower()})"
    if isinstance(value, list):
        return "List([" + ", ".join(map(moon_value, value)) + "])"
    if isinstance(value, dict):
        return "Object([" + ", ".join(f"({string(key)}, {moon_value(item)})" for key, item in value.items()) + "])"
    if value is None:
        return "Null"
    raise TypeError(value)


def writer_options(options):
    fields = {
        "keyColon": ("key_colon", {"prefer": "Prefer", "maps": "Maps"}),
        "booleanStyle": ("boolean_style", {"yes-no": "YesNo", "on-off": "OnOff"}),
        "listSeparator": ("list_separator", {"space": "Space", "comma": "CommaSpace"}),
        "inlineLists": ("inline_lists", {True: "true", False: "false"}),
        "inlineMaps": ("inline_maps", {True: "true", False: "false"}),
        "flatBrackets": ("flat_brackets", {True: "true", False: "false"}),
        "tables": ("tables", {True: "true", False: "false"}),
        "markers": ("markers", {True: "true", False: "false"}),
    }
    settings = options.get("formatConfig", {}).get("defaults", {}) | options
    encoded = [f"{name}: {values[settings[key]]}" for key, (name, values) in fields.items()
               if key in settings and settings[key] in values]
    if "schemaRef" in settings:
        encoded.append(f"schema_ref: Some({string(settings['schemaRef'])})")
    return "{ ..WriteOptions::default(), " + ", ".join(encoded) + " }" if encoded else "WriteOptions::default()"


def format_options(options):
    control_keys = {"registry", "draft", "strict", "schemaRef", "schemaFormat", "formatConfig"}
    extra = {key: value for key, value in options.items() if key not in control_keys}
    sidecar = "None" if "formatConfig" not in options else f"Some({moon_value(options['formatConfig'])})"
    schema_ref = "None" if "schemaRef" not in options else f"Some({string(options['schemaRef'])})"
    return ("FormatOptions::{ sidecar: " + sidecar + ", schema_format: " +
            str(options.get("schemaFormat", False)).lower() + ", overrides: " +
            moon_value(extra) + ", schema_ref: " + schema_ref + " }")


READER_OPTIONS = {"schemaRef", "registry", "draft", "strict"}
CORE_ONLY_OPTIONS = {"flatBrackets"}
FORMATTER_ONLY_OPTIONS = {"schemaFormat", "compact", "listWidth"}


def core_expected(case, options, tiers):
    if case.get("writerTier") == "formatter":
        return None
    if "baseText" in case:
        if not case.get("baseTextReason"):
            raise ValueError(f"{case['name']}: baseText needs a reason")
        return case["baseText"]
    if any(tiers.get(key) == "formatter" or key in FORMATTER_ONLY_OPTIONS for key in options):
        return None
    config = options.get("formatConfig", {})
    if config.get("profile", "default") != "default" or config.get("paths"):
        return None
    if any(tiers.get(key) != "core" for key in config.get("defaults", {})):
        return None
    return case.get("text")


TEST_HELPERS = """
fn run_case(
  name : String, source : String, schema : Value, registry : Array[Value],
  value : Value, diagnostic : String, line : Int, column : Int?, schema_pointer : String, expected : String?,
  output : (Value, Value, Array[Value], String) -> Result[String, TacitError], draft : String, strict : Bool, reader_only : Bool
) -> Unit {
  let actual = decode(source, schema~, registry~, draft~, strict~)
  if diagnostic != "" {
    let kind = match diagnostic { "syntax" => Syntax; "type" => Type; _ => Schema }
    let matches = match actual {
      Err(SchemaDiagnostic(pointer, _)) => kind == Schema && pointer == schema_pointer
      Err(Diagnostic(actual_kind, actual_line, actual_column, _)) =>
        actual_kind == kind && kind != Schema && line > 0 && actual_line == line &&
          (column == None || actual_column == column)
      _ => false
    }
    if matches {
      println("OK diagnostic " + name)
    } else {
      println("FAIL diagnostic " + name + " " + debug(actual).to_string())
    }
    return
  }
  if actual.map(v => v.json()).unwrap_or("") != value.json() {
    println("FAIL decode " + name + " " + debug(actual).to_string())
  } else {
    println("OK decode " + name)
  }
  if reader_only { return }
  match output(value, schema, registry, draft) {
    Ok(written) => {
      if expected is Some(text) {
        if written == text { println("OK bytes " + name) }
        else { println("FAIL bytes " + name + " " + Text(written).json()) }
      }
      let reread = decode(written, schema~, registry~, draft~, strict~)
      if reread.map(v => v.json()).unwrap_or("") == value.json() { println("OK round-trip " + name) }
      else { println("FAIL round-trip " + name + " " + Text(written).json() + " " + debug(reread).to_string()) }
    }
    Err(error) => println("FAIL encode " + name + " " + debug(error).to_string())
  }
}

fn run_comments(name : String, source : String, expected : String, schema : Value) -> Unit {
  let result = format(source, schema~)
  if result is Ok(output) && output == expected { println("OK comments " + name) }
  else { println("FAIL comments " + name + " " + debug(result).to_string()) }
  if format(expected, schema~) is Ok(output) && output == expected { println("OK comment stability " + name) }
  else { println("FAIL comment stability " + name) }
}
"""


def format_comment_cases(root):
    fixture = parse(root / "implementations/fixtures/format-comments.json")
    schema = {"type": "object", "properties": {
        "name": {"type": "string"},
        "address": {"type": "object", "properties": {"city": {"type": "string"}}},
        "tags": {"type": "array", "items": {"type": "string"}},
        "bio": {"type": "string"},
    }}
    inputs = [("input", "text"), ("multilineInput", "multilineText"),
              ("scalarRowsInput", "scalarRowsText"), ("fallbackInput", "fallbackInput")]
    calls = []
    for input_key, text_key in inputs:
        name, source, expected = map(string, (input_key, fixture[input_key], fixture[text_key]))
        calls.append(f"  run_comments({name}, {source}, {expected}, {moon_value(schema)})")
    return calls


def driver(root, match=None, full=False):
    settings = parse(root / "spec/format-options.json")["settings"]
    tiers = {key: setting["tier"] for key, setting in settings.items()}
    for key, tier in tiers.items():
        if tier not in {"core", "formatter"}:
            raise ValueError(f"{key}: unknown writer tier {tier!r}")
    calls = []
    for path in sorted([*(root / "conformance/cases").glob("*.json"), *(root / "conformance/draft-0.10").glob("*.json")]):
        for case in parse(path):
            name = case["name"]
            if match is not None and match not in name:
                continue
            schema = case.get("schema")
            schema = "lite" if schema == "meta-light" else moon_value(schema)
            options = case.get("options", {})
            unknown = options.keys() - tiers.keys() - READER_OPTIONS - CORE_ONLY_OPTIONS - FORMATTER_ONLY_OPTIONS - {"formatConfig"}
            if unknown:
                raise ValueError(f"{name}: unknown option(s) {sorted(unknown)}")
            target = case.get("text") if full else core_expected(case, options, tiers)
            writer = ("(value, schema, registry, draft) => format_encode(value, schema~, registry~, draft~, options=" +
                      format_options(options) + ")" if full else
                      "(value, schema, registry, _draft) => encode(value, schema~, registry~, options=" +
                      writer_options(options) + ")")
            diag = case.get("diagnostic", {})
            if "diagnostic" in case:
                kind = diag.get("kind")
                if kind not in {"type", "syntax", "schema"} or not (
                    isinstance(diag.get("schemaPointer"), str) if kind == "schema" else int(diag.get("line", 0)) > 0
                ):
                    raise ValueError(f"{name}: incomplete diagnostic assertion")
            elif "value" not in case:
                raise ValueError(f"{name}: missing value assertion")
            call = [
                string(name), string(case.get("input", case.get("text", ""))), schema,
                "[" + ", ".join(map(moon_value, options.get("registry", []))) + "]",
                moon_value(case.get("value")), string(diag.get("kind", "")), str(diag.get("line", 0)),
                "None" if "column" not in diag else f"Some({diag['column']})",
                string(diag.get("schemaPointer", "")),
                "None" if target is None else f"Some({string(target)})", writer,
                string(options.get("draft", "")), str(options.get("strict", False)).lower(),
                str(case.get("readerOnly", False)).lower(),
            ]
            calls.append("  run_case(" + ", ".join(call) + ")")
    if full and match is None:
        calls.extend(format_comment_cases(root))
    assert calls, "No shared cases match"
    reference = (root / "implementations/elixir/priv/meta_light.schema.json").read_text(encoding="utf-8")
    expected = json.dumps(json.loads(reference), ensure_ascii=False, separators=(",", ":"))
    meta_check = (
        '  let lite = meta_light()\n'
        f'  if lite.json() == {string(expected)} {{ println("OK bundled lite meta-schema content") }} '
        'else { println("FAIL bundled lite meta-schema content") }\n'
    )
    return TEST_HELPERS + "\nfn main {\n" + meta_check + "\n".join(calls) + "\n}\n"


def run_driver(source, compiler=None):
    library = Path(__file__).parent.resolve()
    with tempfile.TemporaryDirectory(prefix="tacit-moonbit-") as temp:
        work = Path(temp)
        for file in library.glob("*.mbt"):
            if not file.name.endswith(("_test.mbt", "_wbtest.mbt")):
                shutil.copy(file, work)
        shutil.copy(library / "moon.mod", work)
        package = (library / "moon.pkg").read_text(encoding="utf-8")
        (work / "moon.pkg").write_text(package + '\npkgtype(kind: "executable")\n', encoding="utf-8")
        (work / "driver.mbt").write_text(source, encoding="utf-8")
        command = ["moon", "run", "--target", "js", "."]
        if compiler:
            command = ["node", compiler, *sorted(str(path) for path in work.glob("*.mbt"))]
        return subprocess.run(command, cwd=work, text=True, capture_output=True, check=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full", action="store_true", help="Assert full formatter bytes")
    parser.add_argument("--match", help="Only run cases with names containing this text")
    parser.add_argument("--compiler", help="Alternate local command to compile concatenated MoonBit source")
    args = parser.parse_args()
    library = Path(__file__).parent.resolve()
    root = library.parents[1]
    result = run_driver(driver(root, args.match, args.full), args.compiler)
    if result.stderr:
        print(result.stderr, end="")
    if result.returncode:
        if result.stdout:
            print(result.stdout, end="")
        if os.environ.get("GITHUB_ACTIONS"):
            diagnostics = (result.stderr or result.stdout).strip()
            summary = diagnostics[:3000].replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
            print(f"::error title=MoonBit conformance driver::{summary}")
        raise SystemExit(result.returncode)
    print(result.stdout, end="")
    passed = sum(line.startswith("OK ") for line in result.stdout.splitlines())
    failed = sum(line.startswith("FAIL ") for line in result.stdout.splitlines())
    print(f"{passed} passed, {failed} failed")
    raise SystemExit(int(failed > 0 or passed == 0))


if __name__ == "__main__":
    main()
