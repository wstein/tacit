package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Lexer.*;
import static io.github.wstein.tacit.internal.Render.*;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** Core writer. A formatter can supply optional layout choices without changing Core defaults. */
public final class Writer {
  record Field(
      String key, Value value, Resolved schema, List<String> annotations, List<String> lines) {}

  interface Layouts {
    default void validateLocal(Resolved schema, List<String> path) {}

    default String layout(List<String> path) {
      return "auto";
    }

    default boolean compact() {
      return false;
    }

    default boolean emptyCollections() {
      return false;
    }

    default boolean inlineEnabled(String option, List<String> path) {
      return false;
    }

    default boolean allowInlineMap(List<String> path) {
      return true;
    }

    default boolean explicitAssignments() {
      return false;
    }

    default boolean fits(String text) {
      return true;
    }

    default boolean listFits(String text) {
      return true;
    }

    default List<String> notes(Resolved schema, int indent) {
      return List.of();
    }

    default List<String> fields(Writer writer, List<Field> fields, int indent) {
      return ordinary(fields);
    }

    default List<String> rowCells(List<List<String>> rows, int indent) {
      return rows.stream().map(row -> pad(indent, String.join("  ", row))).toList();
    }

    default List<String> table(Writer writer, Value value, Resolved schema, int indent) {
      return null;
    }

    default String brackets(Writer writer, Value value, Resolved schema, String head) {
      return null;
    }

    default List<String> member(
        Writer writer, Value value, Resolved schema, int indent, String head) {
      return null;
    }

    default List<String> hoist(Writer writer, String head, List<String> lines) {
      return null;
    }

    default List<String> wrap(Writer writer, List<String> words, Resolved schema, int indent) {
      return null;
    }

    default String markedRef(Writer writer, Value value, Resolved schema, int indent) {
      return null;
    }
  }

  final EncodeOptions options;
  final List<String> path;
  final boolean record;
  final boolean blocked;
  final boolean annotate;
  private final Layouts layouts;

  private Writer(
      EncodeOptions options,
      Layouts layouts,
      List<String> path,
      boolean record,
      boolean blocked,
      boolean annotate) {
    this.options = options;
    this.layouts = layouts;
    this.path = path;
    this.record = record;
    this.blocked = blocked;
    this.annotate = annotate;
  }

  Writer child(String segment) {
    var child = new ArrayList<>(path);
    child.add(segment);
    return new Writer(options, layouts, List.copyOf(child), false, false, annotate);
  }

  Writer row(int index, boolean grouped) {
    return new Writer(
        options,
        layouts,
        child(Integer.toString(index)).path,
        true,
        false,
        annotate && (!grouped || index == 0));
  }

  private Writer blockCurrent() {
    return new Writer(options, layouts, path, record, true, annotate);
  }

  String layout() {
    return layouts == null ? "auto" : layouts.layout(path);
  }

  List<String> notes(Resolved schema, int indent) {
    return layouts == null || !annotate ? List.of() : layouts.notes(schema, indent);
  }

  private boolean fits(String text) {
    return layouts == null || layouts.fits(text);
  }

  private boolean listFits(String text) {
    return layouts == null || layouts.listFits(text);
  }

  private boolean inlineEnabled(String key) {
    return layouts == null
        ? (key.equals("inlineLists") ? options.inlineLists() : options.inlineMaps())
        : layouts.inlineEnabled(key, path);
  }

  public static String encode(Value value, Schema schema, EncodeOptions options) {
    return encode(value, schema, options, null);
  }

  static String encode(Value value, Schema schema, EncodeOptions options, Layouts layouts) {
    Resolved root = new SchemaResolver(schema).root();
    Writer writer = new Writer(options, layouts, List.of(), false, false, true);
    writer.validate(value, root);
    return writer.document(value, root);
  }

  private void validate(Value value, Resolved schema) {
    schema.positions();
    if (layouts != null) layouts.validateLocal(schema, path);
    if (!(value instanceof Str)) schema.checked(value, 1);
    if (value instanceof Obj object) {
      object
          .entries()
          .forEach((key, childValue) -> child(key).validate(childValue, schema.child(key)));
    } else if (value instanceof Arr array) {
      Resolved item = schema.item();
      for (int i = 0; i < array.values().size(); i++) {
        child(Integer.toString(i)).validate(array.values().get(i), item);
      }
    }
  }

  private String document(Value value, Resolved schema) {
    List<String> body =
        value instanceof Obj object
                && object.entries().isEmpty()
                && schema.allows("object")
                && (layouts == null || !layouts.emptyCollections())
            ? List.of("")
            : table(value, schema, 0);
    if (body == null && !markers(value, schema)) {
      String bracket = brackets(value, schema, "");
      if (bracket != null) body = List.of(bracket);
    }
    if (body == null) {
      if (markers(value, schema) && value instanceof Arr array && !array.values().isEmpty()) {
        body = marked(array.values(), schema.item(), 0);
      } else {
        body = block(value, schema, 0);
        if (value instanceof Str str) {
          String text = str.value();
          if (Json.shape(text) || headerLike(text)) body = List.of(Json.quote(text));
          else {
            List<String> block = textBlock(value, schema);
            if (block != null) body = block;
          }
        } else if (nonempty(value) && ambiguous(body, schema)) {
          body = List.of(bracket(value, schema, options));
        }
      }
    }
    if (value instanceof Arr arr
        && !arr.values().isEmpty()
        && arr.values().getFirst() instanceof Str first
        && !body.isEmpty()
        && first.value().equals(body.getFirst())
        && opener(first.value())) {
      body = new ArrayList<>(body);
      body.set(0, Json.quote(body.getFirst()));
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
    lines.addAll(notes(schema, 0));
    lines.addAll(body);
    return String.join("\n", lines) + "\n";
  }

  static boolean nonempty(Value value) {
    return value instanceof Obj object && !object.entries().isEmpty()
        || value instanceof Arr array && !array.values().isEmpty();
  }

  private boolean markers(Value value, Resolved schema) {
    return value instanceof Arr
        && schema.item().only("object")
        && (layout().equals("markers")
            || (!List.of("block", "groups", "table", "nested-table").contains(layout())
                && options.markers()));
  }

  private String brackets(Value value, Resolved schema, String head) {
    if ((blocked && layouts != null) || !(value instanceof Arr || value instanceof Obj))
      return null;
    return layouts == null ? flat(value, schema) : layouts.brackets(this, value, schema, head);
  }

  private static boolean ambiguous(List<String> lines, Resolved schema) {
    if (lines.size() == 1) {
      String line = lines.getFirst();
      return Json.shape(line) || opener(line) || schema.booleanAlias(line);
    }
    String joined = String.join("\n", lines);
    return opener(joined) && Json.shape(joined);
  }

  String flat(Value value, Resolved schema) {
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
                        && bareToken(entry.getKey()))) {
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

  private String inline(Value value, Resolved schema, String head) {
    if (value instanceof Arr array
        && inlineEnabled("inlineLists")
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
      if (comma) {
        String commaText = inlineWords(array.values(), words, true);
        if (listFits(head + commaText)) return commaText;
      }
      String space = inlineWords(array.values(), words, false);
      return (words.size() > 1 || !space.startsWith("\""))
              && !schema.literal(space)
              && listFits(head + space)
          ? space
          : null;
    }
    if (value instanceof Obj object
        && inlineEnabled("inlineMaps")
        && (layouts == null || schema.allows("object"))
        && !object.entries().isEmpty()
        && (!schema.allows("string") || object.entries().size() > 1)
        && (layouts == null || layouts.allowInlineMap(path))
        && object.entries().entrySet().stream()
            .allMatch(
                entry ->
                    scalar(entry.getValue())
                        && (layouts != null || keyToken(entry.getKey()).equals(entry.getKey()))
                        && notes(schema.child(entry.getKey()), 0).isEmpty())) {
      String first = object.entries().keySet().iterator().next();
      boolean shorthand = schema.keyword("x-tacit-schema-syntax").equals(new Str("subschema"));
      boolean separate =
          !schema.allows("string")
              && (layouts == null || !layouts.explicitAssignments())
              && (schema.positions().isEmpty() || schema.hasProperty(first))
              && object.entries().keySet().stream()
                  .allMatch(
                      key -> keyToken(key).equals(key) && (!shorthand || schema.hasProperty(key)));
      var parts = new ArrayList<String>();
      for (var entry : object.entries().entrySet()) {
        String key = keyToken(entry.getKey());
        Value child = entry.getValue();
        String token = emit(child, schema.child(entry.getKey()), options, Position.ASSIGNED);
        if (separate
            && child instanceof Str str
            && str.value().equals(token)
            && token.contains("=")) {
          token = Json.quote(token);
        }
        parts.add(key + (separate ? " " : "=") + token);
      }
      String text = String.join(" ", parts);
      if (fits(head + text)) return text;
    }
    return null;
  }

  private static String inlineWords(List<Value> values, List<String> words, boolean comma) {
    var parts = new ArrayList<String>();
    for (int i = 0; i < words.size(); i++) {
      String token = words.get(i);
      if (values.get(i) instanceof Str str && str.value().equals(token)) {
        boolean safe =
            comma
                ? commaWord(token)
                : simpleWord(token) && !token.startsWith(",") && !token.endsWith(",");
        if (!safe || boundaryQuote(token, true)) token = Json.quote(token);
      }
      parts.add(token);
    }
    return String.join(comma ? ", " : " ", parts);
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
    if (layouts != null) return layouts.table(this, value, schema, indent);
    if (!options.tables() || !tableType(value, schema)) return null;
    List<List<String>> cells = flatTableCells(((Arr) value).values(), schema.item());
    return cells == null
        ? null
        : cells.stream().map(row -> pad(indent, String.join("  ", row))).toList();
  }

  static boolean tableType(Value value, Resolved schema) {
    return schema.only("array")
        && schema.item().only("object")
        && value instanceof Arr rows
        && !rows.values().isEmpty()
        && rows.values().stream().allMatch(row -> row instanceof Obj && nonempty(row));
  }

  static boolean validHeading(List<String> keys) {
    return keys.size() >= 2
        && keys.stream()
            .allMatch(
                key -> keyToken(key).equals(key) && !key.contains(":") && !key.contains("\""));
  }

  private String scalarRowToken(Value value, Resolved schema) {
    if (layouts != null
        && layouts.compact()
        && value instanceof Str str
        && str.value().contains(" ")) return Json.quote(str.value());
    return emit(value, schema, options, Position.CELL);
  }

  List<List<String>> flatTableCells(List<Value> rows, Resolved item) {
    List<String> keys = new ArrayList<>(SchemaResolver.entries(rows.getFirst()).keySet());
    if (!validHeading(keys)) return null;
    var lines = new ArrayList<List<String>>();
    lines.add(keys);
    for (Value valueRow : rows) {
      Map<String, Value> row = SchemaResolver.entries(valueRow);
      if (!new ArrayList<>(row.keySet()).equals(keys)
          || !row.values().stream().allMatch(Render::scalar)) return null;
      lines.add(tableTokens(keys, row, item, false));
    }
    return lines;
  }

  List<String> tableTokens(
      List<String> keys, Map<String, Value> row, Resolved item, boolean nested) {
    var cells = new ArrayList<String>();
    for (String key : keys) {
      Value value = row.get(key);
      String token = emit(value, item.child(key), options, Position.CELL);
      if (value instanceof Str str
          && str.value().equals(token)
          && (((nested || layouts != null && layouts.compact()) && token.contains(" "))
              || (nested && (token.contains("\"") || boundaryQuote(token, false)))))
        token = Json.quote(token);
      cells.add(token);
    }
    if (headerLike(cells.getFirst() + " ") && row.get(keys.getFirst()) instanceof Str str) {
      cells.set(0, Json.quote(str.value()));
    }
    return cells;
  }

  List<String> fields(Map<String, Value> entries, Resolved schema, int indent) {
    var fields = new ArrayList<Field>();
    entries.forEach(
        (key, value) -> {
          Resolved field = schema.child(key);
          boolean colon =
              !key.equals("$schema")
                  && (options.keyColon().equals("prefer")
                      || (options.keyColon().equals("maps") && !schema.hasProperty(key)));
          String spelling;
          if (key.equals("$schema")
              && indent == 0
              && layouts != null
              && layouts.compact()
              && schema.hasProperty(key)) spelling = key;
          else
            spelling =
                schema.literal(key) || schema.booleanAlias(key) ? Json.quote(key) : keyToken(key);
          List<String> annotations = notes(field, indent);
          var lines = new ArrayList<>(annotations);
          lines.addAll(child(key).member(spelling + (colon ? ":" : ""), value, field, indent));
          fields.add(new Field(key, value, field, annotations, lines));
        });
    return layouts == null ? ordinary(fields) : layouts.fields(this, fields, indent);
  }

  static List<String> ordinary(List<Field> fields) {
    return fields.stream().flatMap(field -> field.lines.stream()).toList();
  }

  private List<String> member(String name, Value value, Resolved schema, int indent) {
    String key = pad(indent, name);
    String head = key + " ";
    if (layouts != null) {
      List<String> form = layouts.member(this, value, schema, indent, head);
      if (form != null) return form;
    }
    List<String> table = table(value, schema, indent + 2);
    if (table != null) return prepend(key, table);
    if (markers(value, schema) && value instanceof Arr arr && !arr.values().isEmpty()) {
      return prepend(key, marked(arr.values(), schema.item(), indent + 2));
    }
    String explicit = brackets(value, schema, head);
    if (explicit != null) return List.of(head + explicit);
    String inline = inline(value, schema, head);
    if (inline != null) return List.of(head + inline);
    List<String> text = textBlock(value, schema);
    if (text != null)
      return prepend(
          key, text.stream().map(line -> line.isEmpty() ? "" : pad(indent + 2, line)).toList());
    if (nonempty(value)) {
      List<String> lines = blockCurrent().block(value, schema, indent + 2);
      List<String> hoist =
          layouts != null && value instanceof Obj ? layouts.hoist(this, head, lines) : null;
      return hoist != null ? hoist : prepend(key, lines);
    }
    boolean implicit = layouts == null || !layouts.emptyCollections();
    if ((implicit
            && (value instanceof Obj && schema.allows("object")
                || value instanceof Arr && schema.allows("array") && !schema.allows("object")))
        || value.equals(new Str(""))
            && (schema.only("string")
                || (layouts != null && schema.allows("string") && !schema.containers())))
      return List.of(key);
    return List.of(head + emit(value, schema, options, Position.MEMBER));
  }

  private static List<String> prepend(String first, List<String> rest) {
    var lines = new ArrayList<String>();
    lines.add(first);
    lines.addAll(rest);
    return lines;
  }

  private List<String> marked(List<Value> items, Resolved schema, int indent) {
    var out = new ArrayList<String>();
    for (int index = 0; index < items.size(); index++) {
      Value item = items.get(index);
      Writer writer = row(index, false);
      if (nonempty(item)) {
        String shortcut =
            layouts != null && item instanceof Obj
                ? layouts.markedRef(writer, item, schema, indent)
                : null;
        if (shortcut != null) {
          out.add(shortcut);
          continue;
        }
        String bracket =
            item instanceof Arr ? writer.brackets(item, schema, pad(indent, "- ")) : null;
        if (bracket != null) out.add(pad(indent, "- " + bracket));
        else {
          List<String> lines = writer.block(item, schema, indent + 2);
          int first = 0;
          while (first < lines.size() && trimSpaces(lines.get(first)).startsWith("#")) first++;
          String text = trimSpaces(lines.get(first));
          if (item instanceof Obj
              && schema.allows("object")
              && !schema.allows("string")
              && !opener(text)) {
            out.addAll(lines.subList(0, first));
            out.add(pad(indent, "- " + text));
            out.addAll(lines.subList(first + 1, lines.size()));
          } else {
            out.add(pad(indent, "-"));
            out.addAll(lines);
          }
        }
      } else {
        String bracket = writer.brackets(item, schema, pad(indent, "- "));
        if (bracket != null) out.add(pad(indent, "- " + bracket));
        else if (item instanceof Arr && schema.allows("array") && !schema.allows("object")
            || item.equals(new Str("")) && schema.only("string")) out.add(pad(indent, "-"));
        else out.add(pad(indent, "- " + emit(item, schema, options, Position.MEMBER)));
      }
    }
    return out;
  }

  private List<String> block(Value value, Resolved schema, int indent) {
    List<String> table = table(value, schema, indent);
    if (table != null) return table;
    String flat = markers(value, schema) ? null : brackets(value, schema, pad(indent, ""));
    if (flat != null) return List.of(pad(indent, flat));
    return switch (value) {
      case Obj object ->
          object.entries().isEmpty()
              ? List.of(pad(indent, "{}"))
              : fields(object.entries(), schema, indent);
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
        && !markers(new Arr(items), schema)
        && items.stream().allMatch(value -> value instanceof Obj obj && !obj.entries().isEmpty())) {
      var lines = new ArrayList<String>();
      for (int i = 0; i < items.size(); i++) {
        if (!lines.isEmpty()) lines.add("");
        List<String> record = row(i, true).block(items.get(i), item, indent);
        lines.add(record.getFirst());
        boolean packed =
            layouts != null && !Parser.assignments(trimSpaces(record.getFirst()), 1).isEmpty();
        for (String line : record.subList(1, record.size())) {
          lines.add(packed && !line.isEmpty() ? "  " + line : line);
        }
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
      var rows = new ArrayList<List<String>>();
      for (Value value : items) {
        List<Value> row = ((Arr) value).values();
        var tokens =
            new ArrayList<>(row.stream().map(entry -> scalarRowToken(entry, cell)).toList());
        if (headerLike(tokens.getFirst() + " ") && row.getFirst() instanceof Str str)
          tokens.set(0, Json.quote(str.value()));
        rows.add(tokens);
      }
      List<String> aligned =
          layouts == null
              ? rows.stream().map(row -> pad(indent, String.join("  ", row))).toList()
              : layouts.rowCells(rows, indent);
      if (aligned != null) return aligned;
    }
    if (!schema.allows("object")
        && !item.only("object")
        && items.stream().allMatch(Render::scalar)) {
      List<String> words =
          items.stream().map(value -> emit(value, item, options, Position.LINE)).toList();
      List<String> wrapped = layouts == null ? null : layouts.wrap(this, words, item, indent);
      return wrapped != null ? wrapped : words.stream().map(word -> pad(indent, word)).toList();
    }
    return marked(items, item, indent);
  }
}
