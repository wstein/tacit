import { JsonNumber, type Json } from "./json.js";

export interface ValidationIssue {
  path: string;
  message: string;
}

export function localSchema(root: Json, reference: string): Json | undefined {
  if (!reference.startsWith("#")) return;
  let pointer: string;
  try { pointer = decodeURIComponent(reference.slice(1)); }
  catch { return; }
  if (pointer === "") return root;
  if (!pointer.startsWith("/")) return;
  let node: Json | undefined = root;
  for (const token of pointer.slice(1).split("/")) {
    const key = token.replace(/~1/g, "/").replace(/~0/g, "~");
    node = node instanceof Map ? node.get(key)
      : Array.isArray(node) && /^(?:0|[1-9]\d*)$/.test(key) ? node[Number(key)] : undefined;
  }
  return node;
}

const childPath = (path: string, key: string | number) =>
  path + "/" + String(key).replace(/~/g, "~0").replace(/\//g, "~1");

function decimal(value: JsonNumber) {
  const [whole, exponent = "0"] = value.source.toLowerCase().split("e");
  const [integer, fraction = ""] = whole.replace(/^-/, "").split(".");
  const digits = (integer + fraction).replace(/^0+/, "");
  return {
    sign: digits ? (whole.startsWith("-") ? -1 : 1) : 0,
    digits: digits.replace(/0+$/, ""),
    magnitude: BigInt(exponent) - BigInt(fraction.length) + BigInt(digits.length),
  };
}

function compare(left: JsonNumber, right: JsonNumber): number {
  const a = decimal(left), b = decimal(right);
  if (a.sign !== b.sign) return a.sign - b.sign;
  if (!a.sign) return 0;
  if (a.magnitude !== b.magnitude) return (a.magnitude < b.magnitude ? -1 : 1) * a.sign;
  return (a.digits === b.digits ? 0 : a.digits < b.digits ? -1 : 1) * a.sign;
}

function isMultiple(value: JsonNumber, divisor: JsonNumber): boolean {
  const a = decimal(value), b = decimal(divisor);
  if (b.sign <= 0) throw new Error("multipleOf must be positive");
  if (a.sign === 0) return true;
  let shift = a.magnitude - BigInt(a.digits.length) - b.magnitude + BigInt(b.digits.length);
  if (shift < 0n) return false;
  const modulus = BigInt(b.digits);
  let remainder = BigInt(a.digits) % modulus;
  let factor = 10n % modulus;
  while (shift > 0n && remainder !== 0n) {
    if (shift % 2n === 1n) remainder = remainder * factor % modulus;
    factor = factor * factor % modulus;
    shift /= 2n;
  }
  return remainder === 0n;
}

const metadata = new Set([
  "$schema", "$id", "$anchor", "$dynamicAnchor", "$vocabulary", "$comment", "$defs", "definitions",
  "title", "description", "default", "examples", "deprecated", "readOnly", "writeOnly",
]);
const assertions = new Set([
  "type", "enum", "const", "required", "minProperties", "maxProperties", "minLength", "maxLength",
  "pattern", "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf",
  "minItems", "maxItems", "uniqueItems", "minContains", "maxContains", "dependentRequired",
]);
const directRules = new Set(["items", "additionalProperties", "not", "if", "then", "else", "contains", "propertyNames"]);
const arrayRules = new Set(["prefixItems", "allOf", "anyOf", "oneOf"]);
const mappedRules = new Set(["properties", "patternProperties", "dependentSchemas"]);

function skippedAssertions(root: Json, start: Json): string[] {
  const skipped = new Set<string>();
  const visited = new Set<Json>();
  const visit = (rule: Json) => {
    if (!(rule instanceof Map) || visited.has(rule)) return;
    visited.add(rule);
    for (const [key, value] of rule) {
      if (metadata.has(key) || assertions.has(key) || key.startsWith("x-")) continue;
      if (key === "$ref" && typeof value === "string") {
        const target = localSchema(root, value);
        if (target === undefined) skipped.add(`$ref ${value}`);
        else visit(target);
      } else if (directRules.has(key) && (value instanceof Map || typeof value === "boolean")) visit(value);
      else if (arrayRules.has(key) && Array.isArray(value)) value.forEach(visit);
      else if (mappedRules.has(key) && value instanceof Map) value.forEach(visit);
      else skipped.add(key);
    }
  };
  visit(start);
  return [...skipped].sort();
}

export function validationCoverage(schema: Json): string[] {
  return skippedAssertions(schema, schema);
}

function equal(left: Json, right: Json): boolean {
  if (left instanceof JsonNumber && right instanceof JsonNumber) return compare(left, right) === 0;
  if (left instanceof Map && right instanceof Map) {
    return left.size === right.size && [...left].every(([key, value]) => right.has(key) && equal(value, right.get(key)!));
  }
  if (Array.isArray(left) && Array.isArray(right)) {
    return left.length === right.length && left.every((item, index) => equal(item, right[index]));
  }
  return left === right;
}

function matchesType(value: Json, type: Json): boolean {
  if (type === "null") return value === null;
  if (type === "object") return value instanceof Map;
  if (type === "array") return Array.isArray(value);
  if (type === "integer") return value instanceof JsonNumber && value.integral;
  if (type === "number") return value instanceof JsonNumber;
  return typeof value === type;
}

/** Check the supported JSON Schema assertions against Tacit's lossless JSON values. */
export function validate(value: Json, schema: Json): ValidationIssue[] {
  const active = new Map<Json, Set<string>>();
  const regexes = new Map<string, RegExp>();
  const coverage = new Map<Json, boolean>();
  const matches = (node: Json, rule: Json, path: string): boolean | undefined => {
    const failures: ValidationIssue[] = [];
    check(node, rule, path, failures);
    if (failures.length) return false;
    if (!coverage.has(rule)) coverage.set(rule, skippedAssertions(schema, rule).length === 0);
    return coverage.get(rule) ? true : undefined;
  };
  const check = (node: Json, rule: Json, path: string, issues: ValidationIssue[]) => {
    if (issues.length >= 20) return;
    const issue = (message: string) => {
      if (issues.length < 20) issues.push({ path, message });
    };
    if (rule === false) { issue("value is forbidden by the schema"); return; }
    if (!(rule instanceof Map)) return;
    const paths = active.get(rule) ?? new Set<string>();
    if (paths.has(path)) throw new Error("cyclic schema reference without a nested value");
    paths.add(path);
    active.set(rule, paths);
    try {
      const ref = rule.get("$ref");
      if (typeof ref === "string") {
        const target = localSchema(schema, ref);
        if (target instanceof Map || typeof target === "boolean") check(node, target, path, issues);
      }

      const type = rule.get("type");
      if (type !== undefined && !(Array.isArray(type) ? type : [type]).some(kind => matchesType(node, kind))) {
        issue(`expected ${Array.isArray(type) ? type.join(" or ") : type}`);
        return;
      }
      const choices = rule.get("enum");
      if (Array.isArray(choices) && !choices.some(option => equal(node, option))) issue("must match an enum value");
      if (rule.has("const") && !equal(node, rule.get("const")!)) issue("must match const");

      for (const keyword of ["allOf", "anyOf", "oneOf"] as const) {
        const branches = rule.get(keyword);
        if (!Array.isArray(branches)) continue;
        if (keyword === "allOf") {
          for (const branch of branches) check(node, branch, path, issues);
        } else {
          const outcomes = branches.map(branch => matches(node, branch, path));
          const count = outcomes.filter(outcome => outcome === true).length;
          const unknown = outcomes.includes(undefined);
          if (keyword === "anyOf" ? count === 0 && !unknown : count > 1 || !unknown && count !== 1) {
            issue(`must satisfy ${keyword}`);
          }
        }
      }
      const not = rule.get("not");
      if (not !== undefined && matches(node, not, path) === true) issue("must not satisfy not");
      const condition = rule.get("if");
      if (condition !== undefined) {
        const selected = matches(node, condition, path);
        if (selected !== undefined) {
          const branch = rule.get(selected ? "then" : "else");
          if (branch !== undefined) check(node, branch, path, issues);
        }
      }

      const limits = (count: number, min: string, max: string) => {
        for (const keyword of [min, max]) {
          const limit = rule.get(keyword);
          if (limit instanceof JsonNumber &&
              compare(new JsonNumber(String(count)), limit) * (keyword === min ? 1 : -1) < 0) {
            issue(`violates ${keyword} ${limit.source}`);
          }
        }
      };
      const regex = (pattern: string) => {
        let compiled = regexes.get(pattern);
        if (!compiled) {
          try { compiled = new RegExp(pattern, "u"); }
          catch { throw new Error(`invalid regular expression ${JSON.stringify(pattern)}`); }
          regexes.set(pattern, compiled);
        }
        return compiled;
      };
      if (typeof node === "string") {
        limits([...node].length, "minLength", "maxLength");
        const pattern = rule.get("pattern");
        if (typeof pattern === "string" && !regex(pattern).test(node)) issue(`does not match pattern ${JSON.stringify(pattern)}`);
      } else if (node instanceof JsonNumber) {
        const multiple = rule.get("multipleOf");
        if (multiple instanceof JsonNumber && !isMultiple(node, multiple)) issue(`violates multipleOf ${multiple.source}`);
        for (const [keyword, sign, strict] of [
          ["minimum", 1, false], ["maximum", -1, false],
          ["exclusiveMinimum", 1, true], ["exclusiveMaximum", -1, true],
        ] as const) {
          const limit = rule.get(keyword);
          if (!(limit instanceof JsonNumber)) continue;
          const order = compare(node, limit) * sign;
          if (order < 0 || (strict && order === 0)) issue(`violates ${keyword} ${limit.source}`);
        }
      } else if (Array.isArray(node)) {
        limits(node.length, "minItems", "maxItems");
        const items = rule.get("items");
        const prefix = rule.get("prefixItems");
        const contains = rule.get("contains");
        if (contains !== undefined) {
          const outcomes = node.map((item, index) => matches(item, contains, childPath(path, index)));
          const certain = outcomes.filter(outcome => outcome === true).length;
          const possible = outcomes.filter(outcome => outcome !== false).length;
          const min = rule.get("minContains"), max = rule.get("maxContains");
          if (compare(new JsonNumber(String(possible)), min instanceof JsonNumber ? min : new JsonNumber("1")) < 0) issue("too few items match contains");
          if (max instanceof JsonNumber && compare(new JsonNumber(String(certain)), max) > 0) issue("too many items match contains");
        }
        if (rule.get("uniqueItems") === true && node.some((item, index) => node.slice(0, index).some(other => equal(item, other)))) {
          issue("items must be unique");
        }
        node.forEach((item, index) => {
          const itemRule = Array.isArray(prefix) && index < prefix.length ? prefix[index] : items;
          if (itemRule !== undefined) check(item, itemRule, childPath(path, index), issues);
        });
      } else if (node instanceof Map) {
        limits(node.size, "minProperties", "maxProperties");
        const required = rule.get("required");
        if (Array.isArray(required)) {
          for (const key of required) {
            if (typeof key === "string" && !node.has(key)) issue(`missing required property ${JSON.stringify(key)}`);
          }
        }
        const dependent = rule.get("dependentRequired");
        if (dependent instanceof Map) {
          for (const [trigger, keys] of dependent) {
            if (!node.has(trigger) || !Array.isArray(keys)) continue;
            for (const key of keys) {
              if (typeof key === "string" && !node.has(key)) issue(`property ${JSON.stringify(trigger)} requires ${JSON.stringify(key)}`);
            }
          }
        }
        const schemas = rule.get("dependentSchemas");
        if (schemas instanceof Map) {
          for (const [trigger, dependency] of schemas) {
            if (node.has(trigger)) check(node, dependency, path, issues);
          }
        }
        const propertyNames = rule.get("propertyNames");
        if (propertyNames !== undefined) {
          for (const key of node.keys()) check(key, propertyNames, childPath(path, key), issues);
        }
        const properties = rule.get("properties");
        const patterns = rule.get("patternProperties");
        const additional = rule.get("additionalProperties");
        for (const [key, item] of node) {
          const location = childPath(path, key);
          const property = properties instanceof Map ? properties.get(key) : undefined;
          if (property !== undefined) check(item, property, location, issues);
          let matched = property !== undefined;
          if (patterns instanceof Map) {
            for (const [pattern, patternRule] of patterns) {
              if (regex(pattern).test(key)) {
                matched = true;
                check(item, patternRule, location, issues);
              }
            }
          }
          if (!matched && additional !== undefined) check(item, additional, location, issues);
        }
      }
    } finally { paths.delete(path); }
  };
  const issues: ValidationIssue[] = [];
  check(value, schema, "", issues);
  return issues;
}
