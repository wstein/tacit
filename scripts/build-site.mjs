import { spawnSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";

const root = fileURLToPath(new URL("../", import.meta.url));
const site = join(root, "site");
const fixtureRoot = "implementations/typescript/test/fixtures";
const repository = "https://github.com/wstein/tacit/blob/main/";
const routes = new Map([
  ["README.md", "using-tacit"],
  ["docs/language-guide.md", "language-guide"],
  ["docs/command-line.md", "command-line"],
  ["docs/contributing.md", "contributing"],
  ["docs/formatting.md", "formatting"],
  ["docs/format-config.md", "format-config"],
  ["docs/fixtures.md", "fixture-guide"],
  ["spec/tacit-0.8.txt", "specification"],
  ["implementations/typescript/README.md", "typescript"],
  ["implementations/ruby/README.md", "ruby"],
  ["conformance/README.md", "conformance"],
]);

const fixtureFiles = readdirSync(join(root, fixtureRoot), { recursive: true, withFileTypes: true })
  .filter(entry => entry.isFile() && entry.name.endsWith(".md"))
  .map(entry => relative(root, join(entry.parentPath, entry.name)).split(sep).join("/")).sort();

for (const file of fixtureFiles) {
  routes.set(file, "fixtures/" + file.slice(fixtureRoot.length + 1, -3));
}

function rewriteLinks(markdown, source, route) {
  return markdown.replace(/\]\(([^\s)]+)\)/g, (original, href) => {
    if (/^(?:[a-z][a-z0-9+.-]*:|\/|#)/i.test(href)) return original;
    const [target, fragment] = href.split("#", 2);
    const file = relative(root, resolve(root, dirname(source), target)).split(sep).join("/");
    const destination = routes.get(file);
    let url = repository + file;
    if (destination !== undefined) url = (relative(route, destination) || ".") + "/";
    else if (file.startsWith("examples/") && !file.endsWith("/")) url = relative(route, file);
    else if (["examples", "experiments/llm"].includes(file)) {
      url = "https://github.com/wstein/tacit/tree/main/" + file;
    }
    return "](" + url + (fragment === undefined ? "" : "#" + fragment) + ")";
  });
}

function page(project, route, title, body, extra = {}) {
  const section = route.endsWith("/");
  const file = join(project, "content", section ? route + "_index.md" : route + ".md");
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, JSON.stringify({ title, ...extra }, null, 2) + "\n\n" + body.trim() + "\n");
}

function textSpecification(source) {
  const [title, date, ...lines] = source.trimEnd().split("\n");
  const headings = /^\d+\s+\S/;
  const sections = [];
  for (const line of lines) {
    if (headings.test(line)) sections.push({ title: line, lines: [] });
    else if (sections.length) sections.at(-1).lines.push(line);
  }
  return `${title} · ${date}\n\n` + sections.map(section =>
    "## " + section.title + "\n\n```text\n" + section.lines.join("\n").trim() + "\n```",
  ).join("\n\n");
}

const project = mkdtempSync(join(tmpdir(), "tacit-hugo-"));
try {
  for (const path of ["hugo.toml", "content", "layouts", "static"]) {
    cpSync(join(site, path), join(project, path), { recursive: true });
  }
  cpSync(join(root, "examples"), join(project, "static/examples"), { recursive: true });
  const grammar = JSON.parse(readFileSync(join(root, "editors/vscode/syntaxes/tacit.tmLanguage.json"), "utf8"));
  writeFileSync(join(project, "static/js/tacit-grammar.mjs"), `export default ${JSON.stringify(grammar)};\n`);
  const require = createRequire(join(root, "implementations/typescript/package.json"));
  const { build } = require("esbuild");
  await build({
    entryPoints: {
      "playground-worker": join(root, "scripts/playground-worker.mjs"),
      "playground-editor": join(root, "scripts/playground-editor.mjs"),
    },
    outdir: join(project, "static/js"),
    outExtension: { ".js": ".mjs" },
    nodePaths: [join(site, "node_modules"), join(root, "implementations/typescript/node_modules")],
    bundle: true,
    platform: "browser",
    format: "esm",
    target: "es2022",
    minify: true,
  });

  page(project, "fixtures/", "Formatting fixtures",
    "Executable examples from the Prettier test suite, grouped by the rule they exercise. See the [fixture guide](../fixture-guide/) for the format and test commands.");
  const fixtureCategories = new Set();
  for (const [file, route] of routes) {
    const source = readFileSync(join(root, file), "utf8");
    if (file.startsWith(fixtureRoot + "/")) {
      const match = /^---\n([\s\S]+?)\n---\n/.exec(source);
      if (!match) throw new Error(`Missing fixture metadata in ${file}`);
      const metadata = JSON.parse(match[1]);
      const category = route.split("/")[1];
      if (!fixtureCategories.has(category)) {
        page(project, `fixtures/${category}/`, category[0].toUpperCase() + category.slice(1), "");
        fixtureCategories.add(category);
      }
      const context = ["**Schema:** `" + metadata.schema + "`"];
      if (metadata.options) context.push("**Options:** `" + JSON.stringify(metadata.options) + "`");
      if (metadata.reason) context.push(metadata.reason);
      page(project, route, metadata.title, context.join("\n\n") + "\n\n" + source.slice(match[0].length), {
        source: file,
        fixtureStatus: metadata.status === "error" ? "Expected diagnostic" : metadata.status === "todo" ? "Proposed" : "Verified layout",
      });
    } else if (file.endsWith(".txt")) {
      page(project, route, "Format specification", textSpecification(source), { source: file });
    } else {
      const newline = source.indexOf("\n");
      const title = file === "README.md" ? "Using Tacit" : source.slice(0, newline).replace(/^# /, "");
      page(project, route, title, rewriteLinks(source.slice(newline + 1), file, route), { source: file });
    }
  }

  const result = spawnSync(process.env.HUGO || "hugo", [
    "--source", project, "--destination", join(site, "public"), "--cleanDestinationDir", "--panicOnWarning",
  ], { stdio: "inherit" });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
} finally {
  rmSync(project, { recursive: true, force: true });
}
