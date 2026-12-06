import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { displayWidth } from "../implementations/typescript/dist/codec.js";

const fixtures = JSON.parse(readFileSync(new URL("./display-width.json", import.meta.url), "utf8"));
const count = 0x110000 - 0x800;
const points = Buffer.alloc(count);
let index = 0;
for (let point = 0; point <= 0x10ffff; point++) {
  if (point >= 0xd800 && point <= 0xdfff) continue;
  points[index++] = displayWidth(String.fromCodePoint(point));
}

const references = [
  ["Ruby", process.env.RUBY || "ruby", ["-r", "./lib/display_width.rb", "-rjson", "-e", `
    STDOUT.binmode
    points = (0..0x10ffff).reject { |cp| cp.between?(0xd800, 0xdfff) }
    STDOUT.write(points.map { |cp| Tacit::DisplayWidth.measure(cp.chr(Encoding::UTF_8)) }.pack("C*"))
    puts JSON.generate(JSON.parse(STDIN.read).map { |text| Tacit::DisplayWidth.measure(text) })
  `], "../implementations/ruby/"],
  ["Elixir", process.env.ELIXIR || "elixir",
    ["-r", "lib/tacit/generated_width.ex", "-r", "lib/tacit/display_width.ex",
      "-e", `
    points = for cp <- 0..0x10FFFF, cp not in 0xD800..0xDFFF,
      do: Tacit.DisplayWidth.measure(<<cp::utf8>>)
    :file.write(:standard_io, :erlang.list_to_binary(points))
    widths = IO.read(:stdio, :eof) |> :json.decode() |> Enum.map(&Tacit.DisplayWidth.measure/1)
    IO.puts(:json.encode(widths))
  `], "../implementations/elixir/"],
];
const driver = process.env.TACIT_WIDTH_DRIVER;
if (driver !== undefined) {
  const command = JSON.parse(driver);
  assert.ok(Array.isArray(command) && command.length > 0 &&
    command.every(argument => typeof argument === "string"),
  "TACIT_WIDTH_DRIVER must be a JSON command array");
  const [executable, ...args] = command;
  references.splice(0, references.length, [process.env.TACIT_WIDTH_PORT || executable, executable, args, "../"]);
}

const expected = fixtures.map(({ text, width, name }) => {
  assert.equal(displayWidth(text), width, `TypeScript: ${name}`);
  return width;
});
for (const [name, executable, args, folder] of references) {
  const result = spawnSync(executable, args, {
    cwd: new URL(folder, import.meta.url), input: JSON.stringify(fixtures.map(({ text }) => text)),
    timeout: 60_000, maxBuffer: 4 * 1024 * 1024,
  });
  if (result.error) throw result.error;
  assert.equal(result.status, 0, result.stderr.toString());
  assert.ok(result.stdout.length > count, `${name}: incomplete width data`);
  for (let i = 0; i < count; i++) {
    const point = i < 0xd800 ? i : i + 0x800;
    assert.equal(result.stdout[i], points[i], `${name}: U+${point.toString(16).toUpperCase()}`);
  }
  assert.deepEqual(JSON.parse(result.stdout.subarray(count).toString()), expected, name);
  console.log(`${name} / TypeScript: ${count} Unicode scalar values and ${fixtures.length} sequence cases, no differences`);
}
