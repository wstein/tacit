import { copyFileSync, constants, mkdtempSync, rmSync, unlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const root = new URL("../", import.meta.url);
const generator = fileURLToPath(new URL("./generate-formatter-fuzz.mjs", import.meta.url));
const [port, ...requestedSeeds] = process.argv.slice(2);
const seeds = requestedSeeds.length ? requestedSeeds : ["1", "2"];
const commands = {
  ruby: ["ruby", ["implementations/ruby/test/conformance.rb", "--name", "/^test_fuzz_/"], root],
  python: ["python", ["-m", "pytest", "-q", "tests/test_formatter.py", "-k", "fuzz"], new URL("implementations/python/", root)],
  elixir: ["mix", ["test", "test/formatter_fixture_test.exs"], new URL("implementations/elixir/", root)],
  java: ["mvn", ["-B", "-Dtest=ConformanceTest", "test"], new URL("implementations/java/", root)],
  moonbit: ["python3", ["implementations/moonbit/check_core.py", "--full", "--match", "fuzz S"], root],
};
if (!Object.hasOwn(commands, port)) {
  throw new Error("Usage: node conformance/check-formatter-fuzz.mjs [ruby|python|elixir|java|moonbit] [SEED ...]");
}

function run(command, args, cwd) {
  const result = spawnSync(command, args, { cwd, stdio: "inherit" });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error(`${command} failed (${result.status ?? result.signal})`);
}

const directory = mkdtempSync(join(tmpdir(), "tacit-formatter-fuzz-"));
try {
  run(process.execPath, [generator, directory, ...seeds], root);
  // Compile one seed per MoonBit executable to limit the generated source size.
  const batches = port === "moonbit" ? seeds.map(seed => [seed]) : [seeds];
  for (const batch of batches) {
    const staged = [];
    try {
      for (const seed of batch) {
        const name = `seed-${seed}.json`;
        const destination = fileURLToPath(new URL(`./draft-0.10/formatter-fuzz-${name}`, import.meta.url));
        copyFileSync(join(directory, name), destination, constants.COPYFILE_EXCL);
        staged.push(destination);
      }
      console.log(`Checking ${port} formatter with seeds ${batch.join(", ")}`);
      run(...commands[port]);
    } finally {
      for (const path of staged) unlinkSync(path);
    }
  }
} finally {
  rmSync(directory, { recursive: true, force: true });
}
