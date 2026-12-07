import type { Model, Renderer } from "./tacit-generation-model.ts";
import { json } from "./tacit-generation-strings.ts";
import { escapeRange } from "./tacit-generation-syntax.ts";

export function renderMetaLight({ annotations, format, metaLightTemplate }: Pick<Model, "annotations" | "format" | "metaLightTemplate">): string {
  const settings = Object.entries(format.settings);
  // The lite codec needs one object shape so it can type each formatter property
  // without guessing whether the annotation belongs to the root or a subschema.
  const settingTypes = Object.fromEntries(settings.map(([key, { type, enum: choices }]) => [key, { type, enum: choices }]));
  const liteAnnotations = {
    ...annotations,
    "x-tacit-format": {
      type: "object",
      properties: {
        profile: { type: "string", enum: format.profiles },
        defaults: { type: "object", properties: settingTypes },
        paths: { type: "object", additionalProperties: { type: "string", enum: Object.keys(format.layouts) } },
        ...Object.fromEntries(format.localSettings.map(key => [key, settingTypes[key]])),
      },
    },
  };
  return Object.entries(liteAnnotations).reduce((template, [key, annotation]) => {
    const marker = `${json(key)}: null,`;
    if (!template.includes(marker)) throw new Error(`Missing meta-light marker for ${key}`);
    return template.replace(marker, () => `${json(key)}: ${json(annotation)},`);
  }, metaLightTemplate);
}

export const portable: Renderer = model => {
  const { annotations, format, syntax, grammar } = model;
  const whitespaceRule = /^WhiteSpace = .*$/m;
  if (!whitespaceRule.test(grammar)) throw new Error("Missing WhiteSpace rule in tacit.peggy");
  const pegRange = (point: number) => escapeRange(point).replace(/[0-9a-f]+/g, digits => digits.toUpperCase());
  const whiteSpace = syntax.whiteSpace.map(([first, last]) =>
    first === last ? pegRange(first) : `${pegRange(first)}-${pegRange(last)}`).join("");
  const generatedGrammar = grammar.replace(whitespaceRule, () => `WhiteSpace = [${whiteSpace}]`);
  const codePoint = (value: number) => "U+" + value.toString(16).toUpperCase().padStart(4, "0");
  const codePoints = syntax.whiteSpace.map(([first, last]) =>
    first === last ? codePoint(first) : `${codePoint(first)}–${codePoint(last)}`);
  const whitespaceSentence =
    `For this specification, Unicode White_Space comprises ${codePoints.slice(0, -1).join(", ")} and ${codePoints.at(-1)}.`;
  const whitespaceParagraph = whitespaceSentence.split(" ").reduce<string[]>((lines, word) => {
    const current = lines.at(-1);
    if (!current || current.length + word.length + 1 > 76) lines.push(word);
    else lines[lines.length - 1] = current + " " + word;
    return lines;
  }, []).join("\n");
  const settings = Object.entries(format.settings);
  const properties = Object.fromEntries(settings.map(([key, { tier: _tier, ...setting }]) => [key, setting]));
  const show = (value: string | boolean) => "`" + value + "`";
  const schema = {
    "$schema": "https://json-schema.org/draft/2020-12/schema",
    title: "Tacit formatter configuration",
    type: "object",
    additionalProperties: false,
    "$defs": {
      local: { oneOf: [
        { type: "object", properties: Object.fromEntries(format.localSettings.map(key => [key, properties[key]])), additionalProperties: false },
        { type: "object", required: ["defaults"], additionalProperties: false,
          properties: { defaults: { type: "object", properties: Object.fromEntries(format.localSettings.map(key => [key, properties[key]])), additionalProperties: false } } },
      ] },
    },
    properties: {
      profile: { enum: format.profiles, default: format.defaultProfile },
      defaults: { type: "object", properties, additionalProperties: false },
      paths: {
        type: "object",
        propertyNames: { pattern: "^(?:/(?:[^~]|~[01])*)?$" },
        additionalProperties: { enum: Object.keys(format.layouts) },
      },
    },
  };
  const metaLight = renderMetaLight(model);
  return [
    ...[
      "implementations/typescript/assets/meta_light.schema.json",
      "implementations/ruby/lib/meta_light.schema.json",
      "implementations/elixir/priv/meta_light.schema.json",
      "implementations/rust/resources/meta_light.schema.json",
    ].map(path => ({ path, text: metaLight })),
    { path: "spec/grammar/tacit.peggy", text: generatedGrammar },
    { path: "spec/tacit-0.10.md", region: "WHITE SPACE PROSE", text: whitespaceParagraph },
    { path: "spec/tacit-0.10.md", region: "TACIT PEG", text: "```peg\n" + generatedGrammar + "\n```" },
    { path: "spec/format-config.schema.json", text: JSON.stringify(schema, null, 2) },
    { path: "spec/tacit-annotations.schema.json", text: JSON.stringify({
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "$id": "https://raw.githubusercontent.com/wstein/tacit/main/spec/tacit-annotations.schema.json",
      title: "Tacit schema annotations",
      type: "object",
      properties: annotations,
    }, null, 2) },
    { path: "docs/format-config.md", region: "OPTIONS TABLE", text: [
      "| Default | Values | Behavior |",
      "| --- | --- | --- |",
      ...settings.map(([key, setting]) => {
        const choices = setting.enum ?? (setting.type === "boolean" ? [true, false] : []);
        const values = choices.length === 0 ? "Positive safe integer" : choices
          .map(value => show(value) + (value === setting.default ? " (default)" : "")).join(", ");
        return `| ${show(key)} | ${values} | ${setting.description} |`;
      }),
    ].join("\n") },
    { path: "docs/format-config.md", region: "LAYOUTS TABLE", text: [
      "| Layout | When it applies |",
      "| --- | --- |",
      ...Object.entries(format.layouts).map(([name, description]) => `| ${show(name)} | ${description} |`),
    ].join("\n") },
  ];
};
