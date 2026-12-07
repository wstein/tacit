import { spawnSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, relative, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";
import { generated, outputRoot, sections, slug } from "./generate-fixture-docs.ts";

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

const conformanceRoute = "conformance/cases";
const conformancePages = new Map();
routes.set(outputRoot + "/index.md", conformanceRoute);
for (const section of sections) {
  for (const file of readdirSync(join(root, outputRoot, section)).sort()) {
    if (!file.endsWith(".md")) continue;
    const markdown = `${outputRoot}/${section}/${file}`;
    const route = `${conformanceRoute}/${section}/${file.slice(0, -3)}`;
    routes.set(markdown, route);
    conformancePages.set(markdown, `conformance/${section}/${file.slice(0, -3)}.json`);
  }
}
const revision = process.env.GITHUB_SHA ?? (spawnSync("git", ["rev-parse", "HEAD"], {
  cwd: root, encoding: "utf8",
}).stdout?.trim() || "main");

function conformanceHeadings(markdown, transform) {
  // Leave heading-like lines in code fences untouched.
  return markdown.replace(/^(`{3,})[^\n]*\n[\s\S]*?^\1$|^## (.+)$/gm, (line, fence, heading) =>
    fence ? line : transform(line, slug(heading.replace(/\\(.)/g, "$1"))));
}

function verifyConformance() {
  const markers = new Set(["␠", "␉", "␍", "⍽", "[U+0001]", "⏎̸"]);
  for (const [file, jsonSource] of conformancePages) {
    readFileSync(join(site, "public", jsonSource));
    const route = routes.get(file);
    const html = readFileSync(join(site, "public", route, "index.html"), "utf8");
    const markdown = readFileSync(join(root, file), "utf8");
    const caseFile = jsonSource.slice("conformance/".length, -".json".length);
    const playgroundHref = relative(route, "playground") + "/?case=" + caseFile;
    conformanceHeadings(markdown, (line, anchor) => {
      if (!html.includes(`id="${anchor}"`)) throw new Error(`Missing conformance anchor /${route}/#${anchor}`);
      const link = `${playgroundHref}#${encodeURIComponent(anchor)}`;
      if (!html.includes(`href="${link}"`)) throw new Error(`Missing playground link /${route}/ -> ${link}`);
      return line;
    });
    if (!html.includes(`/blob/${revision}/${jsonSource}`)) throw new Error(`Missing fixture source link for ${file}`);
    const blocks = [...html.matchAll(/<code[^>]*class="language-tacit"[^>]*>([\s\S]*?)<\/code>/g)];
    for (const marker of markers) if (blocks.some(block => block[1].replaceAll("&#43;", "+").includes(marker))) markers.delete(marker);
  }
  if (markers.size) throw new Error(`Conformance pages did not render markers: ${[...markers].join(", ")}`);
  const index = readFileSync(join(site, "public", conformanceRoute, "index.html"), "utf8");
  if (!index.includes('href="../../fixtures/"')) {
    throw new Error("The conformance index must link to the formatting fixtures");
  }
  for (const file of ["README.md", currentSpecification, "conformance/README.md"]) {
    const route = routes.get(file);
    const html = readFileSync(join(site, "public", route, "index.html"), "utf8");
    const href = relative(route, conformanceRoute) + "/";
    if (!html.includes(`href="${href}"`)) throw new Error(`Missing conformance index link on /${route}/`);
  }
}

function resolveInsideRoot(...parts) {
  const target = resolve(root, ...parts);
  const rel = relative(root, target);
  if (rel.startsWith("..") || rel === "") throw new Error(`Path escapes repository root: ${target}`);
  return target;
}

function parseFormattingFixture(file, source) {
  const normalized = source.replace(/\r\n/g, "\n");
  const match = /^---\n([\s\S]+?)\n---\n/.exec(normalized);
  if (!match) throw new Error(`Missing fixture metadata in ${file}`);
  const metadata = JSON.parse(match[1]);
  const status = metadata.status ?? "pass";
  if (!["pass", "error", "todo"].includes(status)) throw new Error(`Unknown fixture status in ${file}`);
  const sectionName = status === "error" ? "Diagnostic" : "Output";
  const language = status === "error" ? "text" : "tacit";
  const body = normalized.slice(match[0].length).trim();
  const blocks = new RegExp(
    "^## Input\\n\\n```tacit\\n([\\s\\S]*?)\\n```\\n\\n## " + sectionName + "\\n\\n```" + language + "\\n([\\s\\S]*?)\\n```$",
  ).exec(body);
  if (!blocks) throw new Error(`Invalid fixture blocks in ${file}`);

  const schema = readFileSync(resolveInsideRoot(metadata.schema), "utf8");
  const rawOptions = metadata.options ?? {};
  const options = {};
  for (const [prettierKey, optionKey] of [
    ["tacitCompact", "compact"],
    ["tacitPositional", "positional"],
    ["tacitTables", "tables"],
    ["tacitComments", "comments"],
    ["tacitMarkers", "markers"],
    ["tacitInlineLists", "inlineLists"],
    ["tacitInlineMaps", "inlineMaps"],
    ["tacitSchemaFormat", "schemaFormat"],
  ]) {
    if (typeof rawOptions[prettierKey] === "boolean") options[optionKey] = rawOptions[prettierKey];
  }
  if (typeof rawOptions.tacitListWidth === "number") options.listWidth = rawOptions.tacitListWidth;
  if (typeof rawOptions.printWidth === "number") options.printWidth = rawOptions.printWidth;
  if (typeof rawOptions.tacitDraft === "string") options.draft = rawOptions.tacitDraft;
  let formatConfigObj;
  if (typeof rawOptions.tacitFormatConfig === "string") {
    options.formatConfig = readFileSync(
      resolveInsideRoot("implementations/typescript", rawOptions.tacitFormatConfig),
      "utf8",
    );
    formatConfigObj = JSON.parse(options.formatConfig);
  }
  if (options.listWidth === undefined && options.printWidth !== undefined &&
      ((options.inlineLists ?? formatConfigObj?.inlineLists) || options.compact || formatConfigObj?.profile === "compact")) {
    options.listWidth = options.printWidth;
  }
  return {
    metadata,
    body: normalized.slice(match[0].length),
    payload: { title: metadata.title, status, schema, input: blocks[1] + "\n", options },
  };
}

function verifyFixtures() {
  for (const file of fixtureFiles) {
    const route = routes.get(file);
    const fixtureId = route.slice("fixtures/".length);
    const json = JSON.parse(readFileSync(join(site, "public/fixtures", fixtureId + ".json"), "utf8"));
    if (typeof json.title !== "string" || typeof json.schema !== "string" ||
        typeof json.input !== "string" || typeof json.options !== "object" || json.options === null) {
      throw new Error(`Invalid static fixture payload for ${file}`);
    }
    const html = readFileSync(join(site, "public", route, "index.html"), "utf8");
    const playgroundHref = relative(route, "playground") + "/?fixture=" + fixtureId;
    if (!html.includes(`href="${playgroundHref}"`)) {
      throw new Error(`Missing fixture playground link /${route}/ -> ${playgroundHref}`);
    }
  }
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
  for (const jsonSource of conformancePages.values()) {
    const destination = join(project, "static", jsonSource);
    mkdirSync(dirname(destination), { recursive: true });
    cpSync(join(root, jsonSource), destination);
  }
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
    "Executable examples from the Prettier test suite, grouped by the rule they exercise. See the [fixture guide](../fixture-guide/) for the format and test commands. See also the [shared conformance cases](../conformance/cases/).");
  for (const section of sections) page(project, `${conformanceRoute}/${section}/`, section, "");
  const fixtureCategories = new Set();
  for (const [file, route] of routes) {
    const source = readFileSync(join(root, file), "utf8");
    if (file === outputRoot + "/index.md" || conformancePages.has(file)) {
      if (!source.startsWith(generated + "\n\n# ")) throw new Error(`Missing generated header in ${file}`);
      const [heading, ...lines] = source.slice(generated.length + 2).split("\n");
      if (conformancePages.has(file)) {
        const [count] = lines[1].split(" · ");
        lines[1] = `${count} · [Source JSON](https://github.com/wstein/tacit/blob/${revision}/${conformancePages.get(file)})`;
        const caseFile = conformancePages.get(file).slice("conformance/".length, -".json".length);
        const playgroundHref = relative(route, "playground") + "/?case=" + caseFile;
        const body = conformanceHeadings(lines.join("\n"), (line, anchor) =>
          `${line} {#${anchor}}\n\n[Open in playground](${playgroundHref}#${encodeURIComponent(anchor)})`);
        page(project, route, heading.slice(2), body);
      } else {
        const index = rewriteLinks(lines.join("\n"), file, route);
        page(project, route + "/", heading.slice(2),
          index + "\n\nSee also the [formatting fixtures](../../fixtures/).");
      }
    } else if (file.startsWith(fixtureRoot + "/")) {
      const { metadata, body, payload } = parseFormattingFixture(file, source);
      const fixtureId = route.slice("fixtures/".length);
      const staticFixture = join(project, "static/fixtures", fixtureId + ".json");
      mkdirSync(dirname(staticFixture), { recursive: true });
      writeFileSync(staticFixture, JSON.stringify(payload, null, 2) + "\n");
      const category = route.split("/")[1];
      if (!fixtureCategories.has(category)) {
        page(project, `fixtures/${category}/`, category[0].toUpperCase() + category.slice(1), "");
        fixtureCategories.add(category);
      }
      const playgroundHref = relative(route, "playground") + "/?fixture=" + fixtureId;
      const context = ["**Schema:** `" + metadata.schema + "`"];
      if (metadata.options) context.push("**Options:** `" + JSON.stringify(metadata.options) + "`");
      if (metadata.reason) context.push(metadata.reason);
      context.push(`[Open in playground](${playgroundHref})`);
      page(project, route, metadata.title, context.join("\n\n") + "\n\n" + body, {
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
        const contentRoute = file === "conformance/README.md" ? route + "/" : route;
        page(project, contentRoute, title, unwrapDetails(body), { source: file });
      }
    }
  }

  const result = spawnSync(process.env.HUGO || "hugo", [
    "--source", project, "--destination", join(site, "public"), "--cleanDestinationDir", "--panicOnWarning",
  ], { stdio: "inherit" });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
  if (result.status === 0) {
    verifySpecification();
    verifyConformance();
    verifyFixtures();
  }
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
