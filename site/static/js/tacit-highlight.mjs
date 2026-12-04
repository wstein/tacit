const styles = {
  comment: "comment",
  entity: "key",
  keyword: "header",
  punctuation: "marker",
  string: "string",
};

// The TextMate grammar uses only match rules supported by both regex engines.
export function compilePatterns(grammar) {
  return grammar.patterns.map(({ match, name }) => ({
    pattern: new RegExp(match, "gmu"),
    style: styles[name.split(".")[0]],
  }));
}

export function* tokenizeTacit(source, rules) {
  let offset = 0;
  while (offset < source.length) {
    let next;
    let style;
    for (const rule of rules) {
      rule.pattern.lastIndex = offset;
      const match = rule.pattern.exec(source);
      if (match && (!next || match.index < next.index)) {
        next = match;
        style = rule.style;
        if (match.index === offset) break;
      }
    }
    if (!next) {
      yield { text: source.slice(offset) };
      return;
    }
    if (next.index > offset) yield { text: source.slice(offset, next.index) };
    yield { text: next[0], style };
    offset = next.index + next[0].length;
  }
}
