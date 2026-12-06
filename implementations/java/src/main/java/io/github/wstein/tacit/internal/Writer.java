package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Lexer.*;
import static io.github.wstein.tacit.internal.Render.*;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** The base and Core writer. Aligned tables and other formatter layouts live outside Core. */
public final class Writer {
  private final EncodeOptions options;

  private Writer(EncodeOptions options) {
    this.options = options;
  }

  public static String encode(Value value, Schema schema, EncodeOptions options) {
    Resolved root = new SchemaResolver(schema).root();
    validate(value, root);
    return new Writer(options).document(value, root);
  }

  private static void validate(Value value, Resolved schema) {
    schema.positions();
    if (!(value instanceof Str)) schema.checked(value, 1);
    if (value instanceof Obj object)
      object.entries().forEach((key, child) -> validate(child, schema.child(key)));
    else if (value instanceof Arr array) {
      Resolved item = schema.item();
      array.values().forEach(child -> validate(child, item));
    }
  }

  private String document(Value value, Resolved schema) {
    List<String> body = block(value, schema, 0);
    if (value instanceof Str str) {
      String text = str.value();
      if (Json.shape(text) || headerLike(text)) body = List.of(Json.quote(text));
      else {
        List<String> block = textBlock(value, schema);
        if (block != null) body = block;
      }
    } else if (nonempty(value) && !explicit(value, schema) && ambiguous(body, schema)) {
      body = List.of(bracket(value, schema, options));
    }
    var lines = new ArrayList<String>();
    String reference = options.schemaRef();
    if (reference != null && !schema.hasProperty("$schema")) {
      String key = options.keyColon().equals("prefer") ? "$schema:" : "$schema";
      if (reference.isEmpty()
          || reference.startsWith("\"")
          || reference.startsWith("#")
          || reference.codePoints().anyMatch(c -> protectedSpace(c) || Generated.control(c))) {
        reference = Json.quote(reference);
      }
      lines.add(key + " " + reference);
    }
    lines.addAll(body);
    return String.join("\n", lines) + "\n";
  }

  private static boolean nonempty(Value value) {
    return value instanceof Obj object && !object.entries().isEmpty()
        || value instanceof Arr array && !array.values().isEmpty();
  }

  private boolean markers(Value value, Resolved schema) {
    return options.markers() && value instanceof Arr && schema.item().only("object");
  }

  private boolean explicit(Value value, Resolved schema) {
    return table(value, schema, 0) != null || markers(value, schema) || flat(value, schema) != null;
  }

  private static boolean ambiguous(List<String> lines, Resolved schema) {
    if (lines.size() == 1) {
      String line = lines.getFirst();
      return Json.shape(line) || opener(line) || schema.booleanAlias(line);
    }
    String joined = String.join("\n", lines);
    return opener(joined) && Json.shape(joined);
  }

  private String flat(Value value, Resolved schema) {
    if (!options.flatBrackets()) return null;
    if (value instanceof Arr array
        && !array.values().isEmpty()
        && array.values().stream().allMatch(Render::scalar)) {
      Resolved item = schema.item();
      return "["
          + String.join(
              " ",
              array.values().stream()
                  .map(child -> emit(child, item, options, Position.BRACKET))
                  .toList())
          + "]";
    }
    if (value instanceof Obj object
        && !object.entries().isEmpty()
        && object.entries().entrySet().stream()
            .allMatch(
                entry ->
                    scalar(entry.getValue())
                        && keyToken(entry.getKey()).equals(entry.getKey())
                        && !entry.getKey().contains(",")
                        && !entry.getKey().contains(":"))) {
      var parts = new ArrayList<String>();
      object
          .entries()
          .forEach(
              (key, child) ->
                  parts.add(
                      key + ": " + emit(child, schema.child(key), options, Position.BRACKET)));
      return "{" + String.join(", ", parts) + "}";
    }
    return null;
  }

  private String inline(Value value, Resolved schema) {
    if (value instanceof Arr array
        && options.inlineLists()
        && schema.allows("array")
        && !schema.allows("object")
        && !schema.allows("string")
        && !array.values().isEmpty()
        && array.values().stream().allMatch(Render::scalar)
        && !schema.item().containers()) {
      Resolved item = schema.item();
      List<String> words =
          array.values().stream()
              .map(child -> emit(child, item, options, Position.INLINE))
              .toList();
      boolean savesQuotes = false;
      boolean commaInValue = false;
      for (int i = 0; i < words.size(); i++) {
        if (array.values().get(i) instanceof Str str) {
          String text = str.value();
          if (text.contains(", ")) commaInValue = true;
          if (words.get(i).equals(text)
              && text.contains(" ")
              && commaWord(text)
              && !boundaryQuote(text, true)) savesQuotes = true;
        }
      }
      boolean comma =
          words.size() > 1
              && (options.listSeparator().equals("comma")
                  || (options.listSeparator().equals("auto") && savesQuotes && !commaInValue));
      var parts = new ArrayList<String>();
      for (int i = 0; i < words.size(); i++) {
        String token = words.get(i);
        if (array.values().get(i) instanceof Str str && str.value().equals(token)) {
          boolean safe =
              comma
                  ? commaWord(token)
                  : simpleWord(token) && !token.startsWith(",") && !token.endsWith(",");
          if (!safe || boundaryQuote(token, true)) token = Json.quote(token);
        }
        parts.add(token);
      }
      String result = String.join(comma ? ", " : " ", parts);
      return (words.size() == 1 && result.startsWith("\"")) || schema.literal(result)
          ? null
          : result;
    }
    if (value instanceof Obj object
        && options.inlineMaps()
        && !object.entries().isEmpty()
        && (!schema.allows("string") || object.entries().size() > 1)
        && object.entries().entrySet().stream()
            .allMatch(
                entry ->
                    scalar(entry.getValue()) && keyToken(entry.getKey()).equals(entry.getKey()))) {
      String first = object.entries().keySet().iterator().next();
      boolean shorthand = schema.keyword("x-tacit-schema-syntax").equals(new Str("subschema"));
      boolean separate =
          !schema.allows("string")
              && (schema.positions().isEmpty() || schema.hasProperty(first))
              && (!shorthand || object.entries().keySet().stream().allMatch(schema::hasProperty));
      var parts = new ArrayList<String>();
      for (var entry : object.entries().entrySet()) {
        String token =
            emit(entry.getValue(), schema.child(entry.getKey()), options, Position.ASSIGNED);
        if (separate
            && entry.getValue() instanceof Str str
            && str.value().equals(token)
            && token.contains("=")) token = Json.quote(token);
        parts.add(entry.getKey() + (separate ? " " : "=") + token);
      }
      return String.join(" ", parts);
    }
    return null;
  }

  private static List<String> textBlock(Value value, Resolved schema) {
    if (value instanceof Str str && schema.only("string")) {
      String text = str.value();
      if (!edgeSpace(text)
          && text.codePoints().noneMatch(c -> Generated.control(c) && c != '\t' && c != '\n')
          && text.contains("\n")) {
        List<String> lines = text.lines().toList();
        if (!lines.getFirst().startsWith("#")
            && !lines.getLast().startsWith("#")
            && lines.stream().noneMatch(line -> line.endsWith(" "))) return lines;
      }
    }
    return null;
  }

  private List<String> table(Value value, Resolved schema, int indent) {
    if (!options.tables()
        || !schema.only("array")
        || !schema.item().only("object")
        || !(value instanceof Arr rows)
        || rows.values().isEmpty()) return null;
    Resolved item = schema.item();
    List<String> keys = new ArrayList<>(SchemaResolver.entries(rows.values().getFirst()).keySet());
    if (keys.size() < 2
        || keys.stream().anyMatch(key -> !keyToken(key).equals(key) || key.contains(":")))
      return null;
    var lines = new ArrayList<String>();
    lines.add(pad(indent, String.join("  ", keys)));
    for (Value valueRow : rows.values()) {
      Map<String, Value> row = SchemaResolver.entries(valueRow);
      if (!new ArrayList<>(row.keySet()).equals(keys)
          || !row.values().stream().allMatch(Render::scalar)) return null;
      var cells = new ArrayList<String>();
      for (String key : keys)
        cells.add(emit(row.get(key), item.child(key), options, Position.CELL));
      if (headerLike(cells.getFirst() + " ") && row.get(keys.getFirst()) instanceof Str str)
        cells.set(0, Json.quote(str.value()));
      lines.add(pad(indent, String.join("  ", cells)));
    }
    return lines;
  }

  private List<String> member(String key, Value value, Resolved parent, int indent) {
    Resolved schema = parent.child(key);
    boolean colon =
        !key.equals("$schema")
            && (options.keyColon().equals("prefer")
                || (options.keyColon().equals("maps") && !parent.hasProperty(key)));
    String spelling =
        parent.literal(key) || parent.booleanAlias(key) ? Json.quote(key) : keyToken(key);
    String name = pad(indent, spelling + (colon ? ":" : ""));
    List<String> table = table(value, schema, indent + 2);
    if (table != null) return prepend(name, table);
    String flat = markers(value, schema) ? null : flat(value, schema);
    if (flat != null) return List.of(name + " " + flat);
    String inline = inline(value, schema);
    if (inline != null) return List.of(name + " " + inline);
    List<String> text = textBlock(value, schema);
    if (text != null)
      return prepend(
          name, text.stream().map(line -> line.isEmpty() ? "" : pad(indent + 2, line)).toList());
    if (nonempty(value)) return prepend(name, block(value, schema, indent + 2));
    if (value instanceof Obj && schema.allows("object")
        || value instanceof Arr && schema.allows("array") && !schema.allows("object")
        || value.equals(new Str("")) && schema.only("string")) return List.of(name);
    return List.of(name + " " + emit(value, schema, options, Position.MEMBER));
  }

  private static List<String> prepend(String first, List<String> rest) {
    var lines = new ArrayList<String>();
    lines.add(first);
    lines.addAll(rest);
    return lines;
  }

  private List<String> marked(List<Value> items, Resolved schema, int indent) {
    var out = new ArrayList<String>();
    for (Value item : items) {
      if (nonempty(item)) {
        String bracket = item instanceof Arr ? flat(item, schema) : null;
        if (bracket != null) out.add(pad(indent, "- " + bracket));
        else {
          List<String> lines = block(item, schema, indent + 2);
          String first = trimSpaces(lines.getFirst());
          if (item instanceof Obj
              && schema.allows("object")
              && !schema.allows("string")
              && !opener(first)) {
            out.add(pad(indent, "- " + first));
            out.addAll(lines.subList(1, lines.size()));
          } else {
            out.add(pad(indent, "-"));
            out.addAll(lines);
          }
        }
      } else if (item instanceof Obj && schema.allows("object")
          || item instanceof Arr && schema.allows("array") && !schema.allows("object")
          || item.equals(new Str("")) && schema.only("string")) {
        out.add(pad(indent, "-"));
      } else out.add(pad(indent, "- " + emit(item, schema, options, Position.MEMBER)));
    }
    return out;
  }

  private List<String> block(Value value, Resolved schema, int indent) {
    List<String> table = table(value, schema, indent);
    if (table != null) return table;
    String flat = markers(value, schema) ? null : flat(value, schema);
    if (flat != null) return List.of(pad(indent, flat));
    return switch (value) {
      case Obj object -> {
        if (object.entries().isEmpty()) yield List.of(pad(indent, "{}"));
        var lines = new ArrayList<String>();
        object.entries().forEach((key, child) -> lines.addAll(member(key, child, schema, indent)));
        yield lines;
      }
      case Arr array -> array(array.values(), schema, indent);
      case Str str when schema.containers() -> List.of(pad(indent, Json.quote(str.value())));
      default -> List.of(pad(indent, emit(value, schema, options, Position.LINE)));
    };
  }

  private List<String> array(List<Value> items, Resolved schema, int indent) {
    if (items.isEmpty()) return List.of(pad(indent, "[]"));
    Resolved item = schema.item();
    if (!schema.allows("object")
        && item.only("object")
        && !options.markers()
        && items.stream().allMatch(value -> value instanceof Obj obj && !obj.entries().isEmpty())) {
      var lines = new ArrayList<String>();
      for (Value value : items) {
        if (!lines.isEmpty()) lines.add("");
        lines.addAll(block(value, item, indent));
      }
      return lines;
    }
    if (!schema.allows("object")
        && item.only("array")
        && !item.item().containers()
        && items.stream()
            .allMatch(
                value ->
                    value instanceof Arr row
                        && !row.values().isEmpty()
                        && row.values().stream().allMatch(Render::scalar))) {
      Resolved cell = item.item();
      var lines = new ArrayList<String>();
      for (Value value : items) {
        List<Value> row = ((Arr) value).values();
        var tokens =
            new ArrayList<>(
                row.stream().map(entry -> emit(entry, cell, options, Position.CELL)).toList());
        if (headerLike(tokens.getFirst() + " ") && row.getFirst() instanceof Str str)
          tokens.set(0, Json.quote(str.value()));
        lines.add(pad(indent, String.join("  ", tokens)));
      }
      return lines;
    }
    if (!schema.allows("object")
        && !item.only("object")
        && items.stream().allMatch(Render::scalar)) {
      return items.stream()
          .map(value -> pad(indent, emit(value, item, options, Position.LINE)))
          .toList();
    }
    return marked(items, item, indent);
  }
}
