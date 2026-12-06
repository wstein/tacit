package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Lexer.*;
import static io.github.wstein.tacit.internal.SchemaResolver.syntax;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

final class Bracketed {
  private record Word(String spelling) implements Tree {}

  private record Sequence(List<Tree> items) implements Tree {}

  private record Entry(String key, Tree tree) {}

  private record Members(List<Entry> items, boolean arguments) implements Tree {}

  private sealed interface Tree permits Word, Sequence, Members {}

  private enum Kind {
    ITEM,
    GAP,
    COMMA,
    COLON,
    EQUALS
  }

  private record Part(Kind kind, String raw, Tree tree) {}

  private record Item(Tree tree, int next) {}

  private final String source;
  private final int line;
  private int index;

  private Bracketed(String source, int line) {
    this.source = source;
    this.line = line;
  }

  static Value inline(String text, Resolved schema, int line) {
    if (!opener(text) || !schema.containers()) {
      if (text.indexOf('\n') >= 0) throw syntax(line, "value and indented block");
      return schema.scalar(text, line, false);
    }
    var parser = new Bracketed(text, line);
    Tree tree = parser.container();
    if (parser.index != text.length()) throw parser.error("unexpected text after closing bracket");
    return parser.typed(tree, schema);
  }

  private TacitException error(String detail) {
    return syntax(line, "invalid bracketed Tacit: " + detail);
  }

  private static boolean gap(char c) {
    return c == ' ' || c == '\n';
  }

  private Kind punctuation(int at) {
    char current = source.charAt(at);
    if (current == '=') return Kind.EQUALS;
    if (Generated.CONDITIONAL_SEPARATORS.indexOf(current) >= 0
        && (at + 1 == source.length()
            || gap(source.charAt(at + 1))
            || closing(source.charAt(at + 1)))) {
      return current == ',' ? Kind.COMMA : Kind.COLON;
    }
    return null;
  }

  private List<Part> parts(char close) {
    var parts = new ArrayList<Part>();
    while (index < source.length()) {
      char c = source.charAt(index);
      int start = index;
      if (c == close) {
        index++;
        return parts;
      }
      if (gap(c)) {
        while (index < source.length() && gap(source.charAt(index))) index++;
        parts.add(new Part(Kind.GAP, source.substring(start, index), null));
      } else if (opening(c)) {
        Tree tree = container();
        parts.add(new Part(Kind.ITEM, source.substring(start, index), tree));
      } else if (c == '"') {
        index = quoteEnd(source, index, line);
        String raw = source.substring(start, index);
        unquote(raw, line);
        parts.add(new Part(Kind.ITEM, raw, new Word(raw)));
      } else {
        Kind punctuation = punctuation(index);
        if (punctuation != null) {
          index++;
          parts.add(new Part(punctuation, source.substring(start, index), null));
          continue;
        }
        while (index < source.length()) {
          char token = source.charAt(index);
          if (opening(token)
              || closing(token)
              || token == '"'
              || Generated.control(token)
              || (protectedSpace(token) && token != Generated.BOM)
              || punctuation(index) != null) break;
          index++;
        }
        if (start == index) throw error("invalid or incomplete token");
        String raw = source.substring(start, index);
        parts.add(new Part(Kind.ITEM, raw, new Word(raw)));
      }
    }
    throw error("unclosed container");
  }

  private static Kind kind(List<Part> parts, int index) {
    return index < parts.size() ? parts.get(index).kind : null;
  }

  private static int skip(List<Part> parts, int index) {
    return kind(parts, index) == Kind.GAP ? index + 1 : index;
  }

  private String pairHint(List<Part> parts, String key, int separator, boolean comma, boolean map) {
    int start = separator + 1;
    var value = new StringBuilder();
    if (kind(parts, start) == Kind.GAP) {
      String padding = parts.get(start++).raw;
      int first = 0;
      while (first < padding.length() && padding.charAt(first) == ' ') first++;
      value.append(padding.substring(first));
    }
    for (int i = start; i < parts.size(); i++) {
      Part part = parts.get(i);
      if (part.kind == (comma ? Kind.COMMA : Kind.GAP)) break;
      value.append(part.raw);
    }
    String raw = value.toString();
    if (raw.isEmpty() || raw.contains("\n") || raw.codePointCount(0, raw.length()) > 20) raw = "…";
    return map
        ? "use `{" + key + ": " + raw + "}` or `(" + key + "=" + raw + ")`"
        : "use `" + key + "=" + raw + "`";
  }

  private Item entry(List<Part> parts, int start, char form, boolean comma) {
    if (kind(parts, start) == Kind.COLON && form == '[') {
      throw error("use a map or quote an entry containing colon-space");
    }
    if (kind(parts, start) != Kind.ITEM) throw error("expected an entry");
    Tree tree = parts.get(start).tree;
    int index = start + 1;
    if (comma && tree instanceof Word word && !word.spelling.startsWith("\"")) {
      var text = new StringBuilder(word.spelling);
      while (index < parts.size() && kind(parts, index) != Kind.COMMA) {
        Part part = parts.get(index);
        if (part.kind == Kind.GAP) text.append(part.raw.replace('\n', ' '));
        else if (part.tree instanceof Word suffix && !suffix.spelling.startsWith("\""))
          text.append(suffix.spelling);
        else if (part.kind == Kind.COLON)
          throw error("quote values containing colon-space or use comma-space between entries");
        else throw error("expected a separator between entries");
        index++;
      }
      tree = new Word(trimSpaces(text.toString()));
    }
    if (form == '[' && kind(parts, index) == Kind.COLON)
      throw error("use a map or quote an entry containing colon-space");
    return new Item(tree, index);
  }

  private Tree container() {
    char form = source.charAt(index++);
    List<Part> parts = parts(matching(form));
    boolean comma = false;
    for (int i = 1; i < parts.size(); i++) {
      if (kind(parts, i - 1) == Kind.COMMA && kind(parts, i) == Kind.GAP) comma = true;
    }
    var sequence = new ArrayList<Tree>();
    var members = new ArrayList<Entry>();
    var keys = new HashSet<String>();
    boolean named = false;
    int current = skip(parts, 0);
    while (current < parts.size()) {
      String key = null;
      if (form != '[') {
        int afterKey = skip(parts, current + 1);
        Kind separator = kind(parts, afterKey);
        if (form == '{' || separator == Kind.EQUALS) {
          if (!(parts.get(current).tree instanceof Word word))
            throw error("expected a key before the separator");
          String raw = word.spelling;
          key = raw.startsWith("\"") ? unquote(raw, line) : raw;
          int afterSeparator = skip(parts, afterKey + 1);
          if (form == '{') {
            if (separator == Kind.EQUALS) throw error(pairHint(parts, raw, afterKey, comma, true));
            if (separator != Kind.COLON) throw error("use `{a: 1}` or `(a=1)`");
            if (afterSeparator >= parts.size() || kind(parts, afterSeparator) == Kind.COMMA)
              throw error("expected a value after the map key");
            if (afterSeparator == afterKey + 1)
              throw error(pairHint(parts, raw, afterKey, comma, true));
          } else if (afterKey != current + 1 || afterSeparator != afterKey + 1) {
            throw error(Parser.SPACED_EQUALS);
          }
          current = afterSeparator;
        } else if (separator == Kind.COLON && parts.get(current).tree instanceof Word word) {
          throw error(pairHint(parts, word.spelling, afterKey, comma, false));
        }
      }
      Item value = entry(parts, current, form, comma);
      if (form == '[') sequence.add(value.tree);
      else {
        if (form == '{' && !keys.add(key)) throw error("duplicate map key");
        if (form == '(' && named && key == null)
          throw error("positional argument after a named argument");
        if (key != null) named = true;
        members.add(new Entry(key, value.tree));
      }
      int following = skip(parts, value.next);
      if (following == parts.size()) break;
      if (kind(parts, following) == Kind.COMMA) {
        current = skip(parts, following + 1);
        if (current == parts.size())
          throw error("remove the trailing comma or add an entry after it");
        if (!comma || current == following + 1) throw error("use comma-space between entries");
      } else if (!comma && following > value.next) current = following;
      else throw error("expected a separator between entries");
    }
    return form == '[' ? new Sequence(sequence) : new Members(members, form == '(');
  }

  private Value typed(Tree tree, Resolved schema) {
    return switch (tree) {
      case Word word -> schema.scalar(word.spelling, line, true);
      case Sequence list -> {
        schema.checked(new Arr(List.of()), line);
        Resolved item = schema.item();
        yield new Arr(list.items.stream().map(value -> typed(value, item)).toList());
      }
      case Members object -> {
        schema.checked(new Obj(Map.of()), line);
        List<String> positions = object.arguments ? schema.positions() : List.of();
        var values = new LinkedHashMap<String, Value>();
        for (int i = 0; i < object.items.size(); i++) {
          Entry entry = object.items.get(i);
          String key = entry.key;
          if (key == null) {
            if (i >= positions.size())
              throw error(
                  positions.isEmpty()
                      ? "positional arguments require x-tacit-positional"
                      : "too many positional arguments");
            key = positions.get(i);
          }
          if (values.containsKey(key)) throw error("duplicate map key");
          values.put(key, typed(entry.tree, schema.child(key)));
        }
        yield new Obj(values);
      }
    };
  }
}
