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
const currentSpecification = "spec/tacit-0.10.md";
const specifications = new Map([
  [currentSpecification, "specification"],
  ["spec/tacit-0.8.md", "specification/0.8"],
]);
const specificationAnchor = /^<a id="(section-[0-9]+(?:-[a-z0-9]+)*)"><\/a>\n\n(#{2,6} [^\n]+)$/gm;
const routes = new Map([
  ["README.md", "using-tacit"],
  ["docs/language-guide.md", "language-guide"],
  ["docs/command-line.md", "command-line"],
  ["docs/contributing.md", "contributing"],
  ["docs/formatting.md", "formatting"],
  ["docs/format-config.md", "format-config"],
  ["docs/fixtures.md", "fixture-guide"],
  ...specifications,
  ["docs/migration-0.8-to-0.10.md", "migration"],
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

function verifySpecification() {
  for (const [file, route] of specifications) {
    const html = readFileSync(join(site, "public", route, "index.html"), "utf8");
    const source = readFileSync(join(root, file), "utf8");
    for (const [, anchor] of source.matchAll(specificationAnchor)) {
      if (!html.includes(`id="${anchor}"`)) {
        throw new Error(`The rendered specification at /${route}/ is missing #${anchor}`);
      }
    }
    const relatedDraft = file === currentSpecification ? 'href="0.8/"' : 'href="../"';
    if (!html.includes(relatedDraft)) {
      throw new Error(`The rendered specification at /${route}/ must link to the other draft`);
    }
  }
  const formatConfigHtml = readFileSync(join(site, "public/format-config/index.html"), "utf8");
  if (!formatConfigHtml.includes('href="../specification/#section-5-8"')) {
    throw new Error("Formatting configuration must link to the rendered Section 5.8");
  }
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
    } else {
      const newline = source.indexOf("\n");
      const body = rewriteLinks(source.slice(newline + 1), file, route);
      if (specifications.has(file)) {
        // GitHub uses explicit HTML anchors. Give Hugo's Markdown headings the same IDs.
        const archived = file !== currentSpecification;
        const draftNotice = archived
          ? "**Archived Draft 0.8.** [Current specification](../)\n\n"
          : "**Draft 0.10.**\n\n";
        // Keep the archive's content file outside the specification leaf page.
        const contentRoute = archived ? "specification-archive" : route;
        const metadata = archived ? { source: file, url: `/${route}/` } : { source: file };
        page(project, contentRoute, "Format specification",
          draftNotice + body.replace(specificationAnchor, "$2 {#$1}"), metadata);
      } else {
        const title = file === "README.md" ? "Using Tacit" : source.slice(0, newline).replace(/^# /, "");
        page(project, route, title, unwrapDetails(body), { source: file });
      }
    }
  }

  const result = spawnSync(process.env.HUGO || "hugo", [
    "--source", project, "--destination", join(site, "public"), "--cleanDestinationDir", "--panicOnWarning",
  ], { stdio: "inherit" });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
  if (result.status === 0) verifySpecification();
} finally {
  rmSync(project, { recursive: true, force: true });
}

// GitHub renders <details> as a collapsible block. Hugo omits raw HTML, so the
// site shows the same content expanded under a heading.
function unwrapDetails(markdown) {
  return markdown
    .replace(/<details>\n<summary>([\s\S]*?)<\/summary>\n/g,
      (_, summary) => `#### ${summary.replace(/<code>([\s\S]*?)<\/code>/g, "`$1`")}\n`)
    .replace(/\n<\/details>\n/g, "\n");
}
