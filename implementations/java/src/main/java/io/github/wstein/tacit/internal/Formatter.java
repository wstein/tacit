package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Render.*;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Full layout choices passed to the Core writer. */
public final class Formatter implements Writer.Layouts {
  private record PackingField(String token, List<String> ordinary) {}

  private record PositionTokens(String space, String comma, Value value) {}

  private record Prefix(List<String> keys, Map<String, Value> rest) {}

  private final FormatConfig config;
  private final boolean sourceComments;
  private final Set<List<String>> boundaries;

  private Formatter(FormatConfig config, boolean sourceComments, Set<List<String>> boundaries) {
    this.config = config;
    this.sourceComments = sourceComments;
    this.boundaries = boundaries;
  }

  public static String encode(Value value, Schema schema, FormatOptions options) {
    return encode(value, schema, options, false, Set.of());
  }

  public static String format(String input, Schema schema, FormatOptions options) {
    FormatComments.Source source = FormatComments.decode(input, schema);
    if (!options.overrides().containsKey("schemaRef") && source.trace().reference != null) {
      var flags = new LinkedHashMap<>(options.overrides());
      flags.put("schemaRef", new Str(source.trace().reference));
      options = new FormatOptions(options.sidecar(), options.schemaFormat(), flags);
    }
    String output =
        encode(source.value(), schema, options, !source.comments().isEmpty(), source.boundaries());
    return source.comments().isEmpty()
        ? output
        : FormatComments.restore(output, input, source, schema);
  }

  static String encode(
      Value value,
      Schema schema,
      FormatOptions options,
      boolean sourceComments,
      Set<List<String>> boundaries) {
    FormatConfig config = FormatConfig.resolve(schema, value, options);
    return Writer.encode(
        value, schema, config.coreOptions(), new Formatter(config, sourceComments, boundaries));
  }

  @Override
  public void validateLocal(Resolved schema, List<String> path) {
    config.checkLocal(schema, path);
  }

  @Override
  public String layout(List<String> path) {
    return config.layout(path);
  }

  @Override
  public List<String> notes(Resolved schema, int indent) {
    var result = new ArrayList<String>();
    if (!config.flag("comments")) return result;
    for (String key : List.of("title", "description")) {
      if (!(schema.keyword(key) instanceof Str str)) continue;
      String text = str.value().replace("\r\n", "\n").replace('\r', '\n').strip();
      if (text.isEmpty()) continue;
      for (String line : text.split("\n", -1)) {
        String content = line.stripTrailing();
        result.add(pad(indent, content.isEmpty() ? "#" : "# " + safeComment(content)));
      }
    }
    return result;
  }

  private static String safeComment(String text) {
    var result = new StringBuilder();
    text.codePoints()
        .forEach(
            cp -> {
              if (cp != '\t' && Generated.control(cp)) result.append(String.format("\\u%04x", cp));
              else result.appendCodePoint(cp);
            });
    return result.toString();
  }

  private List<String> columnNotes(Writer writer, List<String> keys, Resolved item, int indent) {
    var result = new ArrayList<String>();
    if (!writer.annotate || !config.flag("comments")) return result;
    for (String key : keys) {
      var annotations = new ArrayList<String>();
      for (String setting : List.of("title", "description")) {
        if (item.child(key).keyword(setting) instanceof Str str) {
          String content = str.value().strip().replaceAll("(?U)\\s+", " ");
          if (!content.isEmpty()) annotations.add(safeComment(content));
        }
      }
      if (!annotations.isEmpty())
        result.add(pad(indent, "# " + key + ": " + String.join(" - ", annotations)));
    }
    return result;
  }

  @Override
  public List<String> rowCells(List<List<String>> rows, int indent) {
    List<String> aligned = align(rows, indent);
    return aligned.stream().allMatch(this::fits) ? aligned : null;
  }

  @Override
  public boolean compact() {
    return config.flag("compact");
  }

  @Override
  public boolean emptyCollections() {
    return config.configured() || compact() || config.explicitlySet("emptyCollections")
        ? !config.setting("emptyCollections").equals("implicit-when-safe")
        : false;
  }

  @Override
  public boolean inlineEnabled(String option, List<String> path) {
    String layout = layout(path);
    return !commentedChildren(path)
        && (layout.equals("inline") || layout.equals("auto") && config.flag(option, compact()));
  }

  @Override
  public boolean allowInlineMap(List<String> path) {
    return !config.setting("packing").equals("records")
        || layout(path).equals("inline")
        || config.flag("inlineMaps");
  }

  @Override
  public boolean explicitAssignments() {
    return config.setting("assignmentSeparator").equals("equals")
        || (compact() && !config.configured());
  }

  @Override
  public boolean fits(String text) {
    return points(text) <= config.width("lineWidth", Long.MAX_VALUE);
  }

  @Override
  public boolean listFits(String text) {
    return fits(text) && DisplayWidth.measure(text) <= config.width("listWidth", Long.MAX_VALUE);
  }

  @Override
  public List<String> fields(Writer writer, List<Writer.Field> fields, int indent) {
    boolean pack =
        (compact() || writer.record && config.flag("inlineMaps"))
            && !List.of("block", "named", "positional").contains(writer.layout())
            && (!config.setting("packing").equals("records") || writer.record);
    if (!pack) return Writer.ordinary(fields);
    var result = new ArrayList<String>();
    var pending = new ArrayList<PackingField>();
    long width = indent;
    for (Writer.Field field : fields) {
      String key = field.key();
      if (!field.annotations().isEmpty()
          || !keyToken(key).equals(key)
          || !scalar(field.value())
          || commentBefore(writer.child(key).path)) {
        flush(result, pending, indent);
        result.addAll(field.lines());
        width = indent;
        continue;
      }
      String token =
          key + "=" + emit(field.value(), field.schema(), writer.options, Position.ASSIGNED);
      long next = width + points(token) + (pending.isEmpty() ? 0 : 1);
      if (!pending.isEmpty() && next > config.width("lineWidth", Long.MAX_VALUE)) {
        flush(result, pending, indent);
        next = indent + (long) points(token);
      }
      pending.add(new PackingField(token, field.lines()));
      width = next;
    }
    flush(result, pending, indent);
    return result;
  }

  private static void flush(List<String> result, List<PackingField> pending, int indent) {
    if (pending.size() == 1) result.addAll(pending.getFirst().ordinary);
    else if (!pending.isEmpty())
      result.add(pad(indent, String.join(" ", pending.stream().map(PackingField::token).toList())));
    pending.clear();
  }

  @Override
  public List<String> hoist(Writer writer, String head, List<String> lines) {
    if (!compact()
        || config.explicitlyFalse("inlineMaps")
        || writer.layout().equals("block")
        || commentedChildren(writer.path)
        || lines.size() < 2) return null;
    String first = Lexer.trimSpaces(lines.getFirst());
    String packed = head + first;
    return Parser.assignments(first, 1).isEmpty() || !fits(packed)
        ? null
        : prepend(packed, lines.subList(1, lines.size()));
  }

  @Override
  public List<String> wrap(Writer writer, List<String> words, Resolved schema, int indent) {
    long limit = config.width("listWidth", 0);
    if (limit == 0
        || commentedChildren(writer.path)
        || schema.allows("string")
        || schema.containers()
        || !words.stream().allMatch(Render::simpleWord)) return null;
    var lines = new ArrayList<String>();
    var pending = new ArrayList<String>();
    long width = indent;
    for (String word : words) {
      int size = DisplayWidth.measure(word);
      long next = width + size + (pending.isEmpty() ? 0 : 1);
      if (!pending.isEmpty() && next > limit) {
        lines.add(pad(indent, String.join(" ", pending)));
        pending.clear();
        next = indent + (long) size;
      }
      pending.add(word);
      width = next;
    }
    if (!pending.isEmpty()) lines.add(pad(indent, String.join(" ", pending)));
    return lines;
  }

  @Override
  public List<String> member(Writer writer, Value value, Resolved schema, int indent, String head) {
    List<String> shorthand = schemaShorthand(writer, value, schema, indent, head);
    if (shorthand != null) return shorthand;
    return positional(writer, value, schema, indent, head);
  }

  private List<String> schemaShorthand(
      Writer writer, Value value, Resolved schema, int indent, String head) {
    if (!compact() || writer.layout().equals("block") || commentedChildren(writer.path))
      return null;
    String syntax = SchemaResolver.string(schema.keyword("x-tacit-schema-syntax"));
    if ("subschema".equals(syntax) && value instanceof Obj object && !object.entries().isEmpty()) {
      var rest = new LinkedHashMap<>(object.entries());
      String key = rest.keySet().iterator().next();
      Value first = rest.remove(key);
      if (!List.of("type", "enum").contains(key)) return null;
      String words = key.equals("type") ? typeWords(first, true) : enumWords(first, schema);
      if (words == null || !writer.notes(schema.child(key), 0).isEmpty()) return null;
      Writer child = writer.child(key);
      if (child.layout().equals("block") || commentedChildren(child.path)) return null;
      String line = head + (key.equals("enum") ? "enum " : "") + words;
      if (!fits(line)) return null;
      if (key.equals("type") && config.setting("schemaKeywordPacking").equals("inline")) {
        String suffix = keywordAssignments(writer, rest, schema);
        if (suffix != null && fits(line + suffix)) return List.of(line + suffix);
      }
      return prepend(line, writer.fields(rest, schema, indent + 2));
    }
    String words =
        switch (syntax == null ? "" : syntax) {
          case "enum" -> enumWords(value, schema);
          case "type" -> typeWords(value, false);
          default -> null;
        };
    return words != null && fits(head + words) ? List.of(head + words) : null;
  }

  private static String typeWords(Value value, boolean single) {
    if (single && value instanceof Str type && Generated.SCHEMA_TYPES.contains(type.value()))
      return type.value();
    if (!(value instanceof Arr array) || array.values().size() <= 1) return null;
    var words = new ArrayList<String>();
    for (Value type : array.values()) {
      if (!(type instanceof Str name) || !Generated.SCHEMA_TYPES.contains(name.value()))
        return null;
      words.add(name.value().equals("null") ? Json.quote(name.value()) : name.value());
    }
    return String.join(" ", words);
  }

  private static String enumWords(Value value, Resolved schema) {
    if (!(value instanceof Arr array)
        || array.values().isEmpty()
        || !array.values().stream().allMatch(Render::scalar)) return null;
    return String.join(
        " ",
        array.values().stream()
            .map(child -> mapToken(child, schema.untyped(), EncodeOptions.defaults()))
            .toList());
  }

  private String keywordAssignments(Writer writer, Map<String, Value> entries, Resolved schema) {
    var result = new StringBuilder();
    for (var entry : entries.entrySet()) {
      String key = entry.getKey();
      Value value = entry.getValue();
      Resolved field = schema.child(key);
      if (key.equals("type")
          || !keyToken(key).equals(key)
          || !simpleWord(key)
          || !scalar(value)
          || !writer.notes(field, 0).isEmpty()) return null;
      result.append(' ').append(key).append('=').append(mapToken(value, field, writer.options));
    }
    return result.toString();
  }

  private static String mapToken(Value value, Resolved schema, EncodeOptions options) {
    String token = emit(value, schema, options, Position.INLINE);
    return value instanceof Str str
            && str.value().equals(token)
            && (!simpleWord(token) || boundaryQuote(token, true))
        ? Json.quote(token)
        : token;
  }

  @Override
  public String markedRef(Writer writer, Value value, Resolved schema, int indent) {
    if (!compact()
        || !new Str("subschema").equals(schema.keyword("x-tacit-schema-syntax"))
        || writer.layout().equals("block")
        || commentedChildren(writer.path)) return null;
    var entries = SchemaResolver.entries(value);
    if (entries.size() != 1 || !(entries.get("$ref") instanceof Str ref)) return null;
    String text = ref.value();
    String line = pad(indent, "- " + text);
    if (!simpleWord(text)
        || text.startsWith("#")
        || !(text.contains("#") || text.contains("/") || text.contains(":"))
        || text.endsWith(":")
        || text.contains("=")
        || !writer.notes(schema.child("$ref"), 0).isEmpty()
        || !fits(line)) return null;
    return line;
  }

  private List<String> positional(
      Writer writer, Value value, Resolved schema, int indent, String head) {
    List<String> fields = positions(writer, value, schema);
    if (fields.isEmpty()) return null;
    var rest = new LinkedHashMap<>(SchemaResolver.entries(value));
    var tokens = new ArrayList<PositionTokens>();
    for (String key : fields) {
      Value child = rest.remove(key);
      String plain = emit(child, schema.child(key), writer.options, Position.MEMBER);
      boolean collision = tokens.isEmpty() && schema.hasProperty(bareKey(plain));
      String space = positionalToken(child, plain, false, collision);
      boolean commaCollision = tokens.isEmpty() && positionCollision(plain + ",", schema);
      String comma = positionalToken(child, plain, true, collision || commaCollision);
      tokens.add(new PositionTokens(space, comma, child));
    }
    boolean autoComma =
        tokens.stream()
                .anyMatch(
                    token ->
                        token.value instanceof Str text
                            && text.value().contains(" ")
                            && token.comma.equals(text.value())
                            && !token.space.equals(text.value()))
            && tokens.stream()
                .noneMatch(token -> token.value instanceof Str text && text.value().contains(", "));
    String separator = config.positionalSeparator(schema);
    String comma = String.join(", ", tokens.stream().map(PositionTokens::comma).toList());
    String space = String.join(" ", tokens.stream().map(PositionTokens::space).toList());
    String preferred =
        (separator.equals("comma") || separator.equals("auto") && autoComma) && fits(head + comma)
            ? comma
            : space;
    if (positionCollision(preferred, schema) || !fits(head + preferred)) return null;
    return prepend(head + preferred, writer.fields(rest, schema, indent + 2));
  }

  private List<String> positions(Writer writer, Value value, Resolved schema) {
    if (!(value instanceof Obj object)
        || !config.positional(schema, writer.layout())
        || writer.layout().equals("named")
        || writer.layout().equals("block")) return List.of();
    List<String> fields = schema.positions();
    if (fields.isEmpty() || fields.size() > object.entries().size()) return List.of();
    List<String> first = object.entries().keySet().stream().limit(fields.size()).toList();
    if (!first.equals(fields)) return List.of();
    for (String key : first) {
      if (!scalar(object.entries().get(key))
          || !writer.notes(schema.child(key), 0).isEmpty()
          || commentBefore(writer.child(key).path)) return List.of();
    }
    return fields;
  }

  private boolean positionalDescendant(Writer writer, Value value, Resolved schema) {
    if (value instanceof Obj object) {
      for (var entry : object.entries().entrySet()) {
        Writer child = writer.child(entry.getKey());
        Resolved field = schema.child(entry.getKey());
        if (!positions(child, entry.getValue(), field).isEmpty()
            || positionalDescendant(child, entry.getValue(), field)) return true;
      }
    } else if (value instanceof Arr array) {
      Resolved item = schema.item();
      for (int i = 0; i < array.values().size(); i++) {
        if (positionalDescendant(writer.child(Integer.toString(i)), array.values().get(i), item))
          return true;
      }
    }
    return false;
  }

  private static String bareKey(String key) {
    return key.length() > 1 && key.endsWith(":") ? key.substring(0, key.length() - 1) : key;
  }

  private static boolean positionCollision(String text, Resolved schema) {
    int space = text.indexOf(' ');
    return schema.hasProperty(bareKey(space < 0 ? text : text.substring(0, space)));
  }

  private static String positionalToken(
      Value value, String token, boolean comma, boolean collision) {
    if (!(value instanceof Str str) || !str.value().equals(token)) return token;
    boolean quote =
        collision
            || token.contains("=")
            || boundaryQuote(token, false)
            || token.startsWith(",")
            || token.endsWith(",")
            || (comma ? token.contains(", ") || token.contains("\"") : token.contains(" "));
    return quote ? Json.quote(str.value()) : token;
  }

  @Override
  public String brackets(Writer writer, Value value, Resolved schema, String head) {
    boolean nested =
        config.setting("inlineContainers").equals("bracketed") && !config.flag("comments");
    if (sourceComments
        || (!nested && !writer.options.flatBrackets())
        || !Set.of("auto", "inline").contains(writer.layout())
        || config.descendantLayout(writer.path, Set.of("auto", "inline"))
        || positionalDescendant(writer, value, schema)
        || !bracketTypeMatches(value, schema)) return null;
    String result = nested ? nested(value) : writer.flat(value, schema);
    return result != null && points(head + result) <= config.width("lineWidth", 100)
        ? result
        : null;
  }

  private static boolean bracketTypeMatches(Value value, Resolved schema) {
    if (!schema.allows(SchemaResolver.kind(value))) return false;
    return switch (value) {
      case Obj object ->
          object.entries().entrySet().stream()
              .allMatch(
                  field -> bracketTypeMatches(field.getValue(), schema.child(field.getKey())));
      case Arr array ->
          array.values().stream().allMatch(item -> bracketTypeMatches(item, schema.item()));
      default -> true;
    };
  }

  private String nested(Value value) {
    return switch (value) {
      case Arr values ->
          "["
              + String.join(
                  config.setting("listSeparator").equals("comma") ? ", " : " ",
                  values.values().stream().map(this::nested).toList())
              + "]";
      case Obj object -> {
        var items = new ArrayList<String>();
        object
            .entries()
            .forEach(
                (key, child) ->
                    items.add((bracketWord(key) ? key : Json.quote(key)) + ": " + nested(child)));
        yield "{" + String.join(", ", items) + "}";
      }
      case Str str ->
          bracketWord(str.value())
                  && !Json.isNumber(str.value())
                  && !leadingZero(str.value())
                  && !Set.of("true", "false", "null").contains(str.value())
              ? str.value()
              : Json.quote(str.value());
      default -> Json.write(value);
    };
  }

  private static boolean leadingZero(String text) {
    int first = text.startsWith("-") ? 1 : 0;
    return text.length() > first + 1
        && text.charAt(first) == '0'
        && text.charAt(first + 1) >= '0'
        && text.charAt(first + 1) <= '9';
  }

  private static boolean bracketWord(String text) {
    return !text.isEmpty() && !text.startsWith("#") && bareToken(text);
  }

  @Override
  public List<String> table(Writer writer, Value value, Resolved schema, int indent) {
    String layout = writer.layout();
    boolean requested =
        layout.equals("table")
            || layout.equals("nested-table")
            || layout.equals("auto") && config.flag("tables");
    if (!requested || !Writer.tableType(value, schema)) return null;
    List<Value> array = ((Arr) value).values();
    for (int i = 0; i < array.size(); i++) {
      Writer row = writer.child(Integer.toString(i));
      if (Set.of("named", "positional", "block").contains(row.layout())
          || commentedChildren(row.path)) return null;
    }
    Resolved item = schema.item();
    List<List<String>> cells =
        layout.equals("nested-table") ? null : writer.flatTableCells(array, item);
    List<String> result =
        cells != null
            ? withColumnNotes(writer, cells, item, indent)
            : !layout.equals("auto") || !config.flag("markers")
                ? nestedTable(writer, array, item, indent)
                : null;
    return result != null && result.stream().allMatch(this::fits) ? result : null;
  }

  private List<String> withColumnNotes(
      Writer writer, List<List<String>> cells, Resolved item, int indent) {
    var lines = columnNotes(writer, cells.getFirst(), item, indent);
    lines.addAll(align(cells, indent));
    return lines;
  }

  private List<String> nestedTable(Writer writer, List<Value> rows, Resolved item, int indent) {
    var prefixes = new ArrayList<Prefix>();
    List<String> longest = List.of();
    boolean extras = false;
    for (Value value : rows) {
      var rest = new LinkedHashMap<>(SchemaResolver.entries(value));
      var keys = new ArrayList<String>();
      for (var field : SchemaResolver.entries(value).entrySet()) {
        if (!keyToken(field.getKey()).equals(field.getKey()) || !scalar(field.getValue())) break;
        keys.add(field.getKey());
        rest.remove(field.getKey());
      }
      if (keys.size() > longest.size()) longest = keys;
      if (!rest.isEmpty()) extras = true;
      prefixes.add(new Prefix(keys, rest));
    }
    if (!extras || !Writer.validHeading(longest)) return null;
    var tokens = new ArrayList<List<String>>();
    tokens.add(longest);
    for (int i = 0; i < prefixes.size(); i++) {
      List<String> keys = prefixes.get(i).keys;
      if (keys.isEmpty() || !keys.equals(longest.subList(0, keys.size()))) return null;
      tokens.add(writer.tableTokens(keys, SchemaResolver.entries(rows.get(i)), item, true));
    }
    List<String> aligned = align(tokens, indent);
    var result = columnNotes(writer, longest, item, indent);
    result.add(aligned.getFirst());
    for (int i = 0; i < prefixes.size(); i++) {
      if (i > 0) result.add("");
      result.add(aligned.get(i + 1));
      result.addAll(writer.row(i, true).fields(prefixes.get(i).rest, item, indent + 2));
    }
    return result;
  }

  private static List<String> align(List<List<String>> rows, int indent) {
    int[] maxima = new int[rows.stream().mapToInt(List::size).max().orElse(0)];
    var widths = new ArrayList<int[]>();
    for (List<String> row : rows) {
      int[] sizes = row.stream().mapToInt(DisplayWidth::measure).toArray();
      widths.add(sizes);
      for (int i = 0; i < sizes.length; i++) maxima[i] = Math.max(maxima[i], sizes[i]);
    }
    var result = new ArrayList<String>();
    for (int i = 0; i < rows.size(); i++) {
      var line = new StringBuilder(" ".repeat(indent));
      List<String> row = rows.get(i);
      for (int j = 0; j < row.size(); j++) {
        line.append(row.get(j));
        if (j + 1 < row.size()) line.append(" ".repeat(2 + maxima[j] - widths.get(i)[j]));
      }
      result.add(line.toString());
    }
    return result;
  }

  private boolean commentBefore(List<String> path) {
    return boundaries.contains(path);
  }

  private boolean commentedChildren(List<String> path) {
    return boundaries.stream()
        .anyMatch(
            child -> child.size() == path.size() + 1 && child.subList(0, path.size()).equals(path));
  }

  private static int points(String text) {
    return text.codePointCount(0, text.length());
  }

  private static List<String> prepend(String head, List<String> lines) {
    var out = new ArrayList<String>();
    out.add(head);
    out.addAll(lines);
    return out;
  }
}
