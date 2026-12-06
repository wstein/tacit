const styles = {
  comment: "comment",
  entity: "key",
  keyword: "header",
  "punctuation.definition.container": "bracket",
  "punctuation.definition.list": "marker",
  "punctuation.separator": "separator",
  string: "string",
};

const scopeStyle = name => {
  const prefix = name && Object.keys(styles).find(key => name.startsWith(key + "."));
  return styles[prefix];
};

export function compilePatterns(grammar) {
  const repository = new Map();
  const match = (source, name, captures = {}) => ({
    pattern: new RegExp(source, "dgmu"),
    style: scopeStyle(name),
    captures: Object.entries(captures).map(([index, capture]) => [Number(index), scopeStyle(capture.name)]),
  });
  const compile = rule => {
    if (rule.include) return { include: rule.include.slice(1) };
    if (rule.begin) return {
      ...match(rule.begin, undefined, rule.beginCaptures),
      end: match(rule.end, undefined, rule.endCaptures),
      children: rule.patterns.map(compile),
    };
    return match(rule.match, rule.name, rule.captures);
  };
  for (const [name, rule] of Object.entries(grammar.repository ?? {})) {
    repository.set(name, (rule.patterns ?? [rule]).map(compile));
  }
  function* resolve(rules) {
    for (const rule of rules) {
      if (rule.include) yield* resolve(repository.get(rule.include));
      else yield rule;
    }
  }
  return { root: [...resolve(grammar.patterns.map(compile))], resolve };
}

export function* tokenizeTacit(source, { root, resolve }) {
  const stack = [];
  let offset = 0;
  while (offset < source.length) {
    let next;
    let chosen;
    const context = stack.at(-1);
    const candidates = context ? [context.end, ...resolve(context.children)] : root;
    for (const rule of candidates) {
      rule.pattern.lastIndex = offset;
      const match = rule.pattern.exec(source);
      if (match && (!next || match.index < next.index)) {
        next = match;
        chosen = rule;
        if (match.index === offset) break;
      }
    }
    if (!next) {
      yield { text: source.slice(offset) };
      return;
    }
    if (next.index > offset) yield { text: source.slice(offset, next.index) };
    const end = next.index + next[0].length;
    let cursor = next.index;
    for (const [index, style] of chosen.captures) {
      const range = next.indices[index];
      if (!range) continue;
      const [start, stop] = range;
      if (start > cursor) yield { text: source.slice(cursor, start), style: chosen.style };
      if (stop > start) yield { text: source.slice(start, stop), style };
      cursor = stop;
    }
    if (cursor < end) yield { text: source.slice(cursor, end), style: chosen.style };
    if (chosen === context?.end) stack.pop();
    if (chosen.children) stack.push(chosen);
    offset = end;
  }
}
