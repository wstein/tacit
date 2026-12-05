const styles = {
  comment: "comment",
  entity: "key",
  keyword: "header",
  punctuation: "marker",
  string: "string",
};

const scopeStyle = name => name && styles[name.split(".")[0]];

// The TextMate grammar uses match rules and non-overlapping captures.
export function compilePatterns(grammar) {
  return grammar.patterns.map(({ match, name, captures = {} }) => ({
    pattern: new RegExp(match, "dgmu"),
    style: scopeStyle(name),
    captures: Object.entries(captures).map(([index, capture]) => [Number(index), scopeStyle(capture.name)]),
  }));
}

export function* tokenizeTacit(source, rules) {
  let offset = 0;
  while (offset < source.length) {
    let next;
    let chosen;
    for (const rule of rules) {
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
    offset = end;
  }
}
