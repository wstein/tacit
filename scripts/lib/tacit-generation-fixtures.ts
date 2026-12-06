import type { Artifact, Renderer } from "./tacit-generation-targets.ts";

type Separator = "space" | "comma";
type NamedCase = { name: string; input: string } & (
  { value: unknown[] } | { diagnostic: { kind: "syntax" | "type"; line: number } }
);

export type Decisions = {
  bracketSeparators: NamedCase[];
  inlineLists: {
    separators: ("auto" | Separator)[];
    rows: ({ name: string; items: string[]; auto: Separator } & Record<Separator, string>)[];
  };
  inlineListPrecedence: {
    sources: ["schema", "sidecar", "explicit"];
    values: (boolean | null)[];
    profiles: string[];
    items: string[];
    inline: string;
    block: string;
  };
};

export const fixtures: Renderer = ({ decisions }): Artifact[] => {
  const cases: object[] = decisions.bracketSeparators.map(({ name, input, ...expected }) => ({
    name: `Decision table · bracket separators · ${name}`,
    schema: { type: "array" },
    input: input + "\n",
    ...expected,
  }));

  const tags = { type: "array", items: { type: "string" } };
  const schema = { type: "object", properties: { tags } };
  for (const row of decisions.inlineLists.rows) {
    for (const separator of decisions.inlineLists.separators) {
      cases.push({
        name: `Decision table · inline list · ${row.name} · ${separator}`,
        schema,
        options: { inlineLists: true, formatConfig: { defaults: { listSeparator: separator } } },
        input: "tags\n" + row.items.map(item => `  ${JSON.stringify(item)}\n`).join(""),
        value: { tags: row.items },
        text: `tags ${row[separator === "auto" ? row.auto : separator]}\n`,
      });
    }
  }

  const precedence = decisions.inlineListPrecedence;
  for (const profile of precedence.profiles) {
    for (const fromSchema of precedence.values) {
      for (const fromSidecar of precedence.values) {
        for (const explicit of precedence.values) {
          const values = { schema: fromSchema, sidecar: fromSidecar, explicit };
          const expected = precedence.sources.reduce(
            (enabled, source) => values[source] ?? enabled, profile === "compact",
          );
          const valueLabel = (value: boolean | null) => value === null ? "unset" : String(value);
          cases.push({
            name: `Decision table · inline precedence · ${profile} · ${precedence.sources.map(source => `${source}=${valueLabel(values[source])}`).join(" ")}`,
            schema: fromSchema === null ? schema : {
              ...schema, "x-tacit-format": { defaults: { inlineLists: fromSchema } },
            },
            options: {
              schemaFormat: true,
              formatConfig: { profile, ...(fromSidecar === null ? {} : { defaults: { inlineLists: fromSidecar } }) },
              ...(explicit === null ? {} : { inlineLists: explicit }),
            },
            input: precedence.block,
            value: { tags: precedence.items },
            text: expected ? precedence.inline : precedence.block,
          });
        }
      }
    }
  }

  return [{ path: "conformance/draft-0.10/generated-formatter.json",
    text: "[\n" + cases.map(entry => "  " + JSON.stringify(entry)).join(",\n") + "\n]" }];
};
