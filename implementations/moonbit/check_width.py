"""Read a JSON array of strings and emit scalar width bytes, then sequence widths."""
import argparse
import json
import sys

from check_core import run_driver, string


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", help="Alternate local command to compile concatenated MoonBit source")
    args = parser.parse_args()
    samples = json.load(sys.stdin)
    if not isinstance(samples, list) or not all(isinstance(text, str) for text in samples):
        parser.error("Expected a JSON array of strings")
    source = """
fn main {
  let widths = StringBuilder::new()
  for point in 0..<0x110000 {
    if point < 0xD800 || point > 0xDFFF {
      widths.write_string(display_width(Char::from_int(point).to_string()).to_string())
    }
  }
  println(widths.to_string())
  let samples : Array[String] = [SAMPLES]
  println("[" + samples.map(text => display_width(text).to_string()).join(",") + "]")
}
""".replace("SAMPLES", ", ".join(map(string, samples)))
    run = run_driver(source, args.compiler)
    if run.stderr:
        print(run.stderr, file=sys.stderr, end="")
    if run.returncode:
        raise SystemExit(run.returncode)
    lines = run.stdout.splitlines()
    if len(lines) != 2 or len(lines[0]) != 0x110000 - 0x800 or set(lines[0]) - set("012"):
        parser.error("Unexpected scalar width output")
    sys.stdout.buffer.write(bytes(ord(token) - ord("0") for token in lines[0]))
    sys.stdout.buffer.write(lines[1].encode("ascii") + b"\n")


if __name__ == "__main__":
    main()
