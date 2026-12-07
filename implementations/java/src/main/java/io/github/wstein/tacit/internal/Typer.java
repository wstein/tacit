package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Bracketed.inline;
import static io.github.wstein.tacit.internal.Lexer.*;
import static io.github.wstein.tacit.internal.Parser.*;
import static io.github.wstein.tacit.internal.SchemaResolver.*;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Select Tacit forms according to the effective schema, then type their values. */
public final class Typer {
  private static final String SCHEMA_SYNTAX = "x-tacit-schema-syntax";
  private final List<Line> lines;

  private final FormatComments.Trace trace;
  private final List<String> path;

  private Typer(List<Line> lines, FormatComments.Trace trace, List<String> path) {
    this.lines = lines;
    this.trace = trace;
    this.path = path;
  }

  private Typer at(Object segment) {
    if (trace == null) return this;
    var child = new ArrayList<>(path);
    child.add(segment.toString());
    return new Typer(lines, trace, List.copyOf(child));
  }

  private void anchor(int line) {
    if (trace != null) trace.anchor("value", path, line);
  }

  private Span foldTracked(String text, int start, int end) {
    return foldTracked(text, start, end, false);
  }

  private Span foldTracked(String text, int start, int end, boolean root) {
    Span span = fold(text, lines, start, end, root);
    if (trace != null) {
      for (int i = start + 1; i < span.next(); i++) {
        trace.owners.put(lines.get(i).number(), lines.get(start).number());
      }
    }
    return span;
  }

  public static Value decode(String source, Schema schema) {
    return decode(source, schema, null);
  }

  static Value decode(String source, Schema schema, FormatComments.Trace trace) {
    var lines = lines(source);
    TacitException control = null;
    for (Line line : lines) {
      control = rawControl(line, false);
      if (control != null) break;
    }
    try {
      Value value = new Typer(lines, trace, List.of()).document(new SchemaResolver(schema));
      if (control != null) throw control;
      return value;
    } catch (TacitException error) {
      if (control == null || error == control) throw error;
      int before = Integer.compare(error.line(), control.line());
      if (before == 0)
        before = Integer.compare(error.column().orElse(0), control.column().orElse(0));
      if (error.detail().equals(TAB_ERROR) && before < 0
          || error.detail().startsWith("control character U+") && before == 0) throw error;
      throw control;
    }
  }

  private Value document(SchemaResolver resolver) {
    Resolved root = resolver.root();
    root.positions();
    int last = lines.size();
    int first = next(0, last);
    if (first < last
        && lines.get(first).indent() == 0
        && !root.hasProperty("$schema")
        && Render.headerLike(lines.get(first).body())) {
      Line line = structural(lines.get(first));
      String header = keyValue(line.body(), line.number()).token();
      String reference = header.startsWith("\"") ? unquote(header, line.number()) : header;
      resolver.checkHeader(reference);
      if (trace != null) {
        trace.reference = reference;
        trace.anchor("header", path, line.number());
      }
      first = next(first + 1, last);
    }
    if (first == last) return empty(root, 1);
    Line line = structural(lines.get(first));
    Span span =
        opener(line.body()) && root.containers()
            ? foldTracked(line.body(), first, last, true)
            : new Span(line.body(), first + 1);
    String body = span.text();
    if (next(span.next(), last) == last) {
      if (root.only("array")
          && root.item().only("array")
          && words(body, ' ', 2, line.number()).size() > 1) {
        return array(root, first, last, false);
      }
      if (opener(body)
          || completeQuote(body, line.number())
          || Json.isNumber(body)
          || List.of("true", "false", "null").contains(body)
          || root.booleanAlias(body)
          || !root.containers()) {
        anchor(line.number());
        return inline(body, root, line.number());
      }
    }
    if (!root.containers() && !root.allows("string"))
      throw syntax(line.number(), "block not allowed for this schema");
    return block(root, first, last);
  }

  private int next(int start, int end) {
    while (start < end && lines.get(start).trivia()) start++;
    return start;
  }

  private int children(int start, int end, int indent) {
    while (start < end && (lines.get(start).trivia() || lines.get(start).indent() > indent))
      start++;
    return start;
  }

  private static Value empty(Resolved schema, int line) {
    if (schema.allows("object")) return new Obj(Map.of());
    if (schema.allows("array")) return new Arr(List.of());
    if (schema.allows("string")) return new Str("");
    throw syntax(line, "missing value");
  }

  private static boolean shorthand(Resolved schema, String form) {
    return schema.keyword(SCHEMA_SYNTAX).equals(new Str(form));
  }

  private static Value scalarList(String text, Resolved item, int line) {
    return new Arr(
        inlineTokens(text, line).stream().map(token -> inline(token, item, line)).toList());
  }

  private static Value typeNames(List<String> tokens, int line) {
    if (tokens.isEmpty() || (tokens.size() == 1 && tokens.getFirst().startsWith("\""))) return null;
    var names = new ArrayList<Value>();
    for (String token : tokens) {
      String name = token.startsWith("\"") ? unquote(token, line) : token;
      if (!Generated.SCHEMA_TYPES.contains(name)) return null;
      names.add(new Str(name));
    }
    return names.size() == 1 ? names.getFirst() : new Arr(names);
  }

  private static Obj schemaHead(String text, Resolved schema, int line) {
    if (text.startsWith("enum "))
      return new Obj(
          Map.of("enum", scalarList(trimSpaces(text.substring(5)), schema.untyped(), line)));
    List<String> tokens = words(text.startsWith("type ") ? text.substring(5) : text, ' ', 1, line);
    int assigned = 0;
    while (assigned < tokens.size() && assignment(tokens.get(assigned), line) == null) assigned++;
    List<String> prefix = tokens.subList(0, assigned);
    Value names = typeNames(prefix, line);
    var head = new LinkedHashMap<String, Value>();
    if (names != null) head.put("type", names);
    else if (prefix.size() == 1) {
      String candidate = prefix.getFirst();
      if (!candidate.startsWith("\"")
          && !opener(candidate)
          && (candidate.contains("#") || candidate.contains("/") || candidate.contains(":"))) {
        head.put("$ref", new Str(candidate));
      }
    }
    if (!head.isEmpty()) {
      var tail = assignments(String.join(" ", tokens.subList(assigned, tokens.size())), line);
      if (assigned < tokens.size() && tail.isEmpty())
        throw syntax(line, "invalid named schema assignment");
      merge(head, named(tail, schema, line).entries(), line);
      return new Obj(head);
    }
    if (assigned == 1 && assigned < tokens.size()) throw syntax(line, "invalid JSON Schema type");
    return null;
  }

  private static List<Pair> bareRecordPairs(String text, Resolved schema, int line) {
    if (text.startsWith("\"") || words(text, ' ', 2, line).size() > 1) return List.of();
    var tokens = words(text, ' ', 1, line);
    if (tokens.size() < 4 || tokens.size() % 2 != 0) return List.of();
    var pairs = new ArrayList<Pair>();
    for (int i = 0; i < tokens.size(); i += 2) {
      String key = tokens.get(i);
      if (key.length() > 1 && key.endsWith(":")) key = key.substring(0, key.length() - 1);
      if (!schema.hasProperty(key)) return List.of();
      pairs.add(new Pair(key, tokens.get(i + 1)));
    }
    Resolved first = schema.child(pairs.getFirst().key());
    return first.allows("string") || first.containers() ? List.of() : pairs;
  }

  private static void insert(Map<String, Value> values, String name, Value value, int line) {
    if (values.putIfAbsent(name, value) != null) throw syntax(line, "duplicate key " + name);
  }

  private static void merge(Map<String, Value> into, Map<String, Value> from, int line) {
    from.forEach((key, value) -> insert(into, key, value, line));
  }

  private static Obj named(List<Pair> pairs, Resolved schema, int line) {
    var values = new LinkedHashMap<String, Value>();
    for (Pair pair : pairs) {
      Resolved field = schema.child(pair.key());
      Obj hint =
          shorthand(field, "subschema") && !opener(pair.token()) && !field.literal(pair.token())
              ? schemaHead(pair.token(), field, line)
              : null;
      insert(values, pair.key(), hint != null ? hint : inline(pair.token(), field, line), line);
    }
    return new Obj(values);
  }

  private static Value objectAtom(String text, Resolved schema, int line) {
    if (shorthand(schema, "subschema")) {
      Obj head = schemaHead(text, schema, line);
      if (head != null) return head;
    }
    List<Pair> packed = assignments(text, line);
    if (!packed.isEmpty()) return named(packed, schema, line);
    List<String> tokens = words(text, ' ', 1, line);
    List<String> positions = schema.positions();
    if (tokens.isEmpty()) return empty(schema, line);
    if (!positions.isEmpty() && !schema.hasProperty(tokens.getFirst())) {
      List<String> commaTokens = words(text, ',', 1, line, true);
      boolean comma = commaTokens.size() > 1;
      List<String> selected = comma ? inlineTokens(text, line, commaTokens) : tokens;
      var pairs = new ArrayList<Pair>();
      boolean named = false;
      for (int i = 0; i < selected.size(); i++) {
        String token = selected.get(i);
        boolean quoted = token.startsWith("\"");
        Pair assignment = assignment(token, line);
        if (comma && (assignment != null || !quoted && token.contains("=")))
          throw syntax(line, "comma positional values cannot use named assignments");
        if (assignment != null) {
          pairs.add(assignment);
          named = true;
        } else {
          if (opener(token))
            throw syntax(line, "quote a positional string starting with a bracket");
          if (named || !quoted && token.contains("="))
            throw syntax(line, "positional value after a named value");
          if (i >= positions.size()) throw syntax(line, "too many positional arguments");
          pairs.add(new Pair(positions.get(i), token));
        }
      }
      return named(pairs, schema, line);
    }
    if (tokens.size() <= 1) return inline(text, schema, line);
    if (tokens.size() % 2 != 0) throw syntax(line, "expected key and value pairs");
    var pairs = new ArrayList<Pair>();
    for (int i = 0; i < tokens.size(); i += 2) {
      String key = tokens.get(i);
      if (key.startsWith("\"")) key = unquote(key, line);
      else {
        if (key.codePoints().anyMatch(Lexer::protectedSpace) || key.contains("="))
          throw syntax(line, "invalid inline map pair");
        if (key.length() > 1 && key.endsWith(":")) key = key.substring(0, key.length() - 1);
      }
      String payload = tokens.get(i + 1);
      if (!payload.startsWith("\"") && payload.contains("="))
        throw syntax(line, "quote values containing =");
      if (shorthand(schema, "subschema") && !schema.hasProperty(key))
        throw syntax(line, "unknown schema keyword");
      pairs.add(new Pair(key, payload));
    }
    return named(pairs, schema, line);
  }

  private static Value memberAtom(String text, Resolved schema, int line) {
    boolean quoted = completeQuote(text, line);
    if (opener(text) || quoted || schema.literal(text)) {
      try {
        return inline(text, schema, line);
      } catch (TacitException error) {
        if (schema.allows("array")
            && !schema.allows("object")
            && !schema.allows("string")
            && !opener(text)
            && !quoted) return scalarList(text, schema.item(), line);
        throw error;
      }
    }
    if (shorthand(schema, "type")) {
      Value names = typeNames(words(text, ' ', 1, line), line);
      if (names != null) return names;
    }
    if (shorthand(schema, "enum")) return scalarList(text, schema.untyped(), line);
    if (shorthand(schema, "subschema")) {
      Obj head = schemaHead(text, schema, line);
      if (head != null) return head;
    }
    if (schema.allows("array")
        && !schema.allows("string")
        && !schema.allows("object")
        && !schema.item().containers()) {
      return scalarList(text, schema.item(), line);
    }
    if (schema.allows("object")) {
      List<Pair> packed = assignments(text, line);
      if (packed.size() > 1 || (!schema.allows("string") && !packed.isEmpty()))
        return named(packed, schema, line);
      if (!schema.allows("string")) {
        if (text.startsWith("=")) throw syntax(line, SPACED_EQUALS);
        return objectAtom(text, schema, line);
      }
    }
    return inline(text, schema, line);
  }

  private Str textBlock(int first, int last) {
    while (last > first && lines.get(last - 1).trivia()) last--;
    int indent = lines.get(first).indent();
    var content = new ArrayList<String>();
    for (int i = first; i < last; i++) {
      Line line = lines.get(i);
      if (line.body().startsWith("#") && line.indent() < indent) continue;
      TacitException invalid = rawControl(line, true);
      if (invalid != null) throw invalid;
      String raw = trimEnd(line.raw());
      if (!raw.isEmpty() && line.indent() < indent)
        throw syntax(line.number(), "text block dedented");
      if (trace != null) trace.literal.add(line.number());
      content.add(raw.substring(Math.min(indent, raw.length())));
    }
    return new Str(String.join("\n", content));
  }

  private Value member(String text, Resolved schema, int first, int last, int line) {
    anchor(line);
    schema.positions();
    int child = next(first, last);
    if (text.isEmpty()) {
      if (child == last) return empty(schema, line);
      if (schema.allows("string") && !schema.containers()) {
        int parentIndent = lines.get(first - 1).indent();
        while (first < child) {
          Line candidate = lines.get(first);
          if (candidate.body().startsWith("#") && candidate.indent() > parentIndent) break;
          first++;
        }
        return textBlock(first, last);
      }
      if (!schema.containers()) throw syntax(line, "block not allowed for this schema");
      return block(schema, child, last);
    }
    Value value = memberAtom(text, schema, line);
    if (child == last) return value;
    if (value instanceof Obj object && !opener(text))
      return object(schema, child, last, object.entries(), true);
    throw syntax(line, "value and indented block");
  }

  private Obj object(
      Resolved schema, int first, int last, Map<String, Value> initial, boolean record) {
    var result = new LinkedHashMap<>(initial);
    int indent = lines.get(first).indent();
    for (int index = first; index < last; ) {
      Line line = structural(lines.get(index));
      int number = line.number();
      if (line.indent() != indent) throw syntax(number, "inconsistent indentation");
      if (marker(line.body())) throw syntax(number, "list item in object");
      String key = "";
      try {
        if (!line.body().startsWith("\"") || !line.body().contains("="))
          key = keyValue(line.body(), number).key();
      } catch (TacitException ignored) {
        // A packed assignment does not use a key-line prefix.
      }
      Resolved field = schema.child(key);
      Span span =
          field.containers() || line.body().contains("=")
              ? foldTracked(line.body(), index, last)
              : new Span(line.body(), index + 1);
      int stop = children(span.next(), last, indent);
      int child = next(span.next(), stop);
      List<Pair> packed = assignments(span.text(), number);
      if (packed.isEmpty()) {
        Pair pair = keyValue(span.text(), number);
        Resolved slot = schema.child(pair.key());
        if (pair.token().isEmpty() && line.inlineComment() && !slot.containers() && child == stop) {
          throw syntax(
              number,
              slot.allows("string")
                  ? "value starts a comment; quote it"
                  : "missing value; # starts a comment");
        }
        if (pair.token().startsWith("=")) throw syntax(number, SPACED_EQUALS);
        var bare = bareRecordPairs(span.text(), schema, number);
        if (!bare.isEmpty()) {
          var pairs = named(bare, schema, number).entries();
          pairs.keySet().forEach(name -> at(name).anchor(number));
          if (child < stop && !record) throw syntax(number, "value and indented block");
          merge(result, pairs, number);
          if (child < stop) {
            var continued = object(schema, child, stop, result, false).entries();
            result.putAll(continued);
          }
        } else {
          if (result.containsKey(pair.key())) throw syntax(number, "duplicate key " + pair.key());
          result.put(
              pair.key(), at(pair.key()).member(pair.token(), slot, span.next(), stop, number));
        }
      } else {
        var pairs = named(packed, schema, number).entries();
        pairs.keySet().forEach(name -> at(name).anchor(number));
        if (child < stop && !record) throw syntax(number, "value and indented block");
        merge(result, pairs, number);
        if (child < stop) {
          var continued = object(schema, child, stop, result, false).entries();
          result.putAll(continued);
        }
      }
      index = next(stop, last);
    }
    return new Obj(result);
  }

  private Value markedItem(String payload, Resolved item, Line line, int first, int last) {
    int number = line.number();
    int child = next(first, last);
    if (payload.isEmpty()) return member("", item, first, last, number);
    boolean subschema = shorthand(item, "subschema");
    if (!completeQuote(payload, number)
        && !item.literal(payload)
        && !opener(payload)
        && (subschema || (item.allows("object") && !item.allows("string")))) {
      if (subschema && assignments(payload, number).isEmpty()) {
        String prefix = payload.split(" ", 2)[0];
        if (!prefix.startsWith("\"")
            && !prefix.endsWith(":")
            && (Generated.SCHEMA_TYPES.contains(prefix)
                || prefix.contains("#")
                || prefix.contains("/")
                || prefix.contains(":"))) {
          Obj head = schemaHead(payload, item, number);
          if (head == null) throw syntax(number, "invalid marked subschema shorthand");
          return child == last ? head : object(item, child, last, head.entries(), true);
        }
        Pair property = keyValue(payload, number);
        if (property.token().isEmpty() && !item.hasProperty(property.key()))
          throw syntax(number, "unknown schema keyword");
      }
      int indent = line.indent() + 2;
      var recordLines = new ArrayList<Line>();
      recordLines.add(
          new Line(number, indent, payload, Render.pad(indent, payload), line.inlineComment()));
      recordLines.addAll(lines.subList(first, last));
      return new Typer(recordLines, trace, path)
          .object(item, 0, recordLines.size(), Map.of(), true);
    }
    if (child < last) throw syntax(number, "value and indented block");
    return inline(payload, item, number);
  }

  private Arr array(Resolved schema, int first, int last, boolean marked) {
    int indent = lines.get(first).indent();
    Resolved item = schema.item();
    var result = new ArrayList<Value>();
    for (int index = first; index < last; ) {
      Line line = structural(lines.get(index));
      boolean foldable = marked || !item.only("array") || item.item().containers();
      Span span =
          foldable && item.containers()
              ? foldTracked(line.body(), index, last)
              : new Span(line.body(), index + 1);
      String body = span.text();
      if (line.indent() != indent || marked != marker(body)) {
        throw syntax(line.number(), "inconsistent list indentation or marker");
      }
      int stop = children(span.next(), last, indent);
      if (!marked && (!item.containers() || item.only("array"))) {
        int child = next(span.next(), stop);
        if (child < stop) throw syntax(lines.get(child).number(), "inconsistent indentation");
      }
      Typer element = at(result.size());
      element.anchor(line.number());
      if (marked)
        result.add(
            element.markedItem(trimSpaces(body.substring(1)), item, line, span.next(), stop));
      else if (item.only("array")) {
        Resolved cell = item.item();
        result.add(
            new Arr(
                words(body, ' ', 2, line.number()).stream()
                    .map(token -> inline(token, cell, line.number()))
                    .toList()));
      } else if (!item.allows("string") && !item.containers() && !opener(body)) {
        for (String token : words(body, ' ', 1, line.number())) {
          at(result.size()).anchor(line.number());
          result.add(inline(token, item, line.number()));
        }
      } else result.add(element.member(body, item, span.next(), stop, line.number()));
      index = next(stop, last);
    }
    return new Arr(result);
  }

  private Arr records(Resolved schema, int first, int last) {
    Line heading = structural(lines.get(first));
    List<String> columns = words(heading.body(), ' ', 2, heading.number());
    if (columns.size() >= 2
        && columns.getFirst().codePoints().noneMatch(c -> protectedSpace(c) || c == '=' || c == '"')
        && !protectedSpace(columns.get(1).codePointAt(0))) {
      return table(columns, schema, first, last, heading);
    }
    var rows = new ArrayList<Value>();
    int start = first;
    var seen = new HashSet<String>();
    for (int index = first; index < last; ) {
      Line line = structural(lines.get(index));
      if (line.indent() != heading.indent())
        throw syntax(line.number(), "inconsistent indentation");
      List<Pair> packed = assignments(line.body(), line.number());
      if (packed.isEmpty()) packed = bareRecordPairs(line.body(), schema, line.number());
      List<String> keys =
          packed.isEmpty()
              ? List.of(keyValue(line.body(), line.number()).key())
              : packed.stream().map(Pair::key).toList();
      int previous = index - 1;
      while (previous >= start && lines.get(previous).body().startsWith("#")) previous--;
      boolean blank = previous >= start && lines.get(previous).body().isEmpty();
      if (index > start && (blank || keys.stream().anyMatch(seen::contains))) {
        Typer row = at(rows.size());
        row.anchor(lines.get(start).number());
        rows.add(row.object(schema, start, index, Map.of(), true));
        start = index;
        seen.clear();
      }
      seen.addAll(keys);
      index = next(children(index + 1, last, heading.indent()), last);
    }
    Typer row = at(rows.size());
    row.anchor(lines.get(start).number());
    rows.add(row.object(schema, start, last, Map.of(), true));
    return new Arr(rows);
  }

  private Arr table(List<String> columns, Resolved schema, int first, int last, Line heading) {
    if (trace != null) trace.anchor("table", path, heading.number());
    var rows = new ArrayList<Value>();
    var keys = new ArrayList<String>();
    var seen = new HashSet<String>();
    for (String column : columns) {
      String key = column.startsWith("\"") ? unquote(column, heading.number()) : column;
      if (!column.startsWith("\"") && key.contains("="))
        throw syntax(heading.number(), "quote object keys containing =");
      if (!seen.add(key)) throw syntax(heading.number(), "duplicate table column");
      keys.add(key);
    }
    int indent = heading.indent();
    boolean nested =
        lines.subList(first + 1, last).stream()
            .anyMatch(line -> !line.trivia() && line.indent() > indent);
    for (int index = next(first + 1, last); index < last; ) {
      Line line = structural(lines.get(index));
      int stop = children(index + 1, last, indent);
      int child = next(index + 1, stop);
      List<String> cells = words(line.body(), ' ', nested ? 1 : 2, line.number());
      if (cells.size() > keys.size()
          || (!nested && cells.size() != keys.size())
          || line.indent() != indent) {
        throw syntax(line.number(), "incorrect table row");
      }
      var pairs = new ArrayList<Pair>();
      for (int cell = 0; cell < cells.size(); cell++)
        pairs.add(new Pair(keys.get(cell), cells.get(cell)));
      Obj head = named(pairs, schema, line.number());
      Typer row = at(rows.size());
      row.anchor(line.number());
      for (Pair pair : pairs) row.at(pair.key()).anchor(line.number());
      rows.add(child == stop ? head : row.object(schema, child, stop, head.entries(), true));
      index = next(stop, last);
    }
    return new Arr(rows);
  }

  private Value block(Resolved schema, int first, int last) {
    Line line = structural(lines.get(first));
    boolean marked = marker(line.body());
    if (schema.allows("array") && (marked || !schema.allows("object"))) {
      return schema.item().only("object") && !marked
          ? records(schema.item(), first, last)
          : array(schema, first, last, marked);
    }
    if (schema.allows("object")) return object(schema, first, last, Map.of(), false);
    if (schema.allows("string")) return textBlock(first, last);
    throw type(line.number(), "unexpected block");
  }
}
