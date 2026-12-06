package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.SchemaResolver.entries;
import static io.github.wstein.tacit.internal.SchemaResolver.unescape;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Validate and merge the three levels of format settings. */
public final class FormatConfig {
  private static final String ANNOTATION = "x-tacit-format";

  private record Layer(Map<String, Value> defaults, Map<List<String>, String> layouts) {}

  private final Map<String, Value> settings;
  private final Map<List<String>, String> layouts;
  private final Value positionalOverride;
  private final boolean schemaFormat;
  private final boolean configured;

  private FormatConfig(Schema schema, Value data, FormatOptions options) {
    Map<String, Value> root = entries(schema.value());
    boolean usesSchema = options.schemaFormat() && root.containsKey(ANNOTATION);
    Layer annotation = usesSchema ? layer(root.get(ANNOTATION)) : empty();
    Layer sidecar = options.sidecar() instanceof Null ? empty() : layer(options.sidecar());
    var values = new LinkedHashMap<>(annotation.defaults);
    values.putAll(sidecar.defaults);
    Value positionalDefault = values.get("positional");
    values.putAll(options.overrides());
    if (positionalDefault == null) values.remove("positional");
    else values.put("positional", positionalDefault);
    settings = Map.copyOf(values);
    var paths = new LinkedHashMap<>(annotation.layouts);
    paths.putAll(sidecar.layouts);
    paths.entrySet().removeIf(path -> !eligibleLayout(data, path.getKey(), path.getValue()));
    layouts = Map.copyOf(paths);
    positionalOverride = options.overrides().get("positional");
    schemaFormat = options.schemaFormat();
    configured = usesSchema || !(options.sidecar() instanceof Null);
  }

  static FormatConfig resolve(Schema schema, Value data, FormatOptions options) {
    return new FormatConfig(schema, data, options);
  }

  public static void validate(Value sidecar, Map<String, Value> overrides) {
    if (!(sidecar instanceof Null)) layer(sidecar);
    overrides.forEach(
        (key, value) -> {
          switch (key) {
            case "compact", "flatBrackets" -> requireBoolean(key, value);
            case "listWidth" -> integer(key, value, 1, Long.MAX_VALUE);
            case "schemaRef" -> requireString(key, value);
            default -> setting(key, value);
          }
        });
  }

  private static Layer empty() {
    return new Layer(Map.of(), Map.of());
  }

  private static Layer layer(Value value) {
    Map<String, Value> root = object("root", value);
    var defaults = new LinkedHashMap<String, Value>();
    var layouts = new LinkedHashMap<List<String>, String>();
    root.forEach(
        (key, field) -> {
          switch (key) {
            case "profile" -> {
              String profile = requireString(key, field);
              if (!Generated.PROFILES.contains(profile))
                throw invalid("unsupported profile " + Json.quote(profile));
              defaults.put("compact", new Bool(!profile.equals(Generated.DEFAULT_PROFILE)));
            }
            case "defaults" ->
                object("defaults", field)
                    .forEach(
                        (name, setting) -> {
                          setting(name, setting);
                          defaults.put(name, setting);
                        });
            case "paths" ->
                object("paths", field)
                    .forEach(
                        (pointer, layout) -> {
                          String name = requireString("layout at " + Json.quote(pointer), layout);
                          if (!Generated.LAYOUTS.contains(name))
                            throw invalid("unsupported layout at " + Json.quote(pointer));
                          layouts.put(pointer(pointer), name);
                        });
            default -> throw invalid("unsupported root key " + Json.quote(key));
          }
        });
    return new Layer(defaults, layouts);
  }

  private static List<String> pointer(String pointer) {
    if (pointer.isEmpty()) return List.of();
    if (pointer.charAt(0) != '/') throw invalid("invalid JSON Pointer " + Json.quote(pointer));
    for (int i = 0; i < pointer.length(); i++) {
      if (pointer.charAt(i) == '~'
          && (i + 1 == pointer.length()
              || (pointer.charAt(i + 1) != '0' && pointer.charAt(i + 1) != '1'))) {
        throw invalid("invalid JSON Pointer " + Json.quote(pointer));
      }
    }
    var parts = new ArrayList<String>();
    int start = 1;
    for (int i = 1; i <= pointer.length(); i++) {
      if (i == pointer.length() || pointer.charAt(i) == '/') {
        parts.add(unescape(pointer.substring(start, i)));
        start = i + 1;
      }
    }
    return List.copyOf(parts);
  }

  private static boolean eligibleLayout(Value value, List<String> path, String layout) {
    for (String segment : path) {
      if (value instanceof Obj object) value = object.entries().get(segment);
      else if (value instanceof Arr array) {
        try {
          int i = Integer.parseInt(segment);
          if (i < 0 || !Integer.toString(i).equals(segment) || i >= array.values().size())
            return false;
          value = array.values().get(i);
        } catch (NumberFormatException ignored) {
          return false;
        }
      } else return false;
    }
    return value instanceof Obj
        || value instanceof Arr && !layout.equals("positional") && !layout.equals("named");
  }

  static Generated.Option setting(String key, Value value) {
    Generated.Option definition = Generated.OPTIONS.get(key);
    if (definition == null) throw invalid("unsupported defaults key " + Json.quote(key));
    if (!Set.of("core", "formatter").contains(definition.tier()))
      throw invalid("unknown tier for " + key);
    switch (definition.type()) {
      case "boolean" -> requireBoolean(key, value);
      case "string" -> {
        String spelling = requireString(key, value);
        if (!definition.choices().contains(spelling)) {
          throw invalid(
              key
                  + " must be one of "
                  + String.join(", ", definition.choices().stream().sorted().toList()));
        }
      }
      case "integer" -> integer(key, value, definition.minimum(), definition.maximum());
      default -> throw invalid("unknown type for " + key);
    }
    return definition;
  }

  private static boolean requireBoolean(String key, Value value) {
    if (value instanceof Bool bool) return bool.value();
    throw invalid(key + " must be a boolean");
  }

  private static String requireString(String key, Value value) {
    if (value instanceof Str str) return str.value();
    throw invalid(key + " must be a string");
  }

  private static Map<String, Value> object(String key, Value value) {
    if (value instanceof Obj obj) return obj.entries();
    throw invalid(key + " must be an object");
  }

  private static long integer(String key, Value value, long min, long max) {
    if (value instanceof Num number) {
      try {
        long raw = Long.parseLong(number.lexeme());
        if (raw >= min && raw <= max) return raw;
      } catch (NumberFormatException ignored) {
        // Layout widths must be decimal integers and fit the stated bounds.
      }
    }
    throw invalid(key + " must be a positive safe integer");
  }

  private static IllegalArgumentException invalid(String detail) {
    return new IllegalArgumentException("format config: " + detail);
  }

  EncodeOptions coreOptions() {
    var builder =
        EncodeOptions.builder()
            .keyColon(setting("keyColon"))
            .booleanStyle(setting("booleanStyle"))
            .listSeparator(setting("listSeparator"))
            .markers(flag("markers"))
            .inlineLists(flag("inlineLists", flag("compact")))
            .inlineMaps(flag("inlineMaps", flag("compact")))
            .flatBrackets(flag("flatBrackets"))
            .tables(flag("tables"));
    if (settings.get("schemaRef") instanceof Str reference) builder.schemaRef(reference.value());
    return builder.build();
  }

  boolean configured() {
    return configured;
  }

  boolean flag(String key) {
    return flag(key, Generated.OPTIONS.containsKey(key) && Generated.defaultBoolean(key));
  }

  boolean flag(String key, boolean fallback) {
    return settings.get(key) instanceof Bool bool ? bool.value() : fallback;
  }

  boolean explicitlySet(String key) {
    return settings.containsKey(key);
  }

  boolean explicitlyFalse(String key) {
    return new Bool(false).equals(settings.get(key));
  }

  String setting(String key) {
    if (settings.get(key) instanceof Str str) return str.value();
    return Generated.OPTIONS.containsKey(key) ? Generated.defaultString(key) : null;
  }

  long width(String key, long fallback) {
    return settings.get(key) instanceof Num number ? Long.parseLong(number.lexeme()) : fallback;
  }

  String layout(List<String> path) {
    return layouts.getOrDefault(path, "auto");
  }

  boolean descendantLayout(List<String> path, Set<String> compatible) {
    return layouts.entrySet().stream()
        .anyMatch(
            entry ->
                entry.getKey().size() > path.size()
                    && entry.getKey().subList(0, path.size()).equals(path)
                    && !compatible.contains(entry.getValue()));
  }

  void checkLocal(Resolved schema, List<String> path) {
    if (!schemaFormat || path.isEmpty()) return;
    try {
      for (Value node : schema.localFormatNodes()) {
        for (var entry : local(node).entrySet()) {
          if (!Generated.LOCAL_SETTINGS.contains(entry.getKey())) {
            throw invalid("unknown nested x-tacit-format key " + Json.quote(entry.getKey()));
          }
          setting(entry.getKey(), entry.getValue());
        }
      }
    } catch (IllegalArgumentException error) {
      throw new IllegalArgumentException(
          error.getMessage() + " at data JSON Pointer " + Json.quote(dataPointer(path)), error);
    }
  }

  private static String dataPointer(List<String> path) {
    var pointer = new StringBuilder();
    for (String segment : path) pointer.append('/').append(SchemaResolver.escape(segment));
    return pointer.toString();
  }

  private static Map<String, Value> local(Value node) {
    Map<String, Value> entries = object("nested x-tacit-format", node);
    if (!entries.containsKey("defaults")) return entries;
    if (entries.size() != 1)
      throw invalid("nested x-tacit-format must use either direct settings or defaults");
    return object("nested x-tacit-format defaults", entries.get("defaults"));
  }

  private Value local(Resolved schema, String key) {
    if (schemaFormat) {
      for (Value node : schema.localFormatNodes()) {
        Value value = local(node).get(key);
        if (value != null) return value;
      }
    }
    return settings.get(key);
  }

  boolean positional(Resolved schema, String layout) {
    return positionalOverride instanceof Bool bool
        ? bool.value()
        : layout.equals("positional") || new Bool(true).equals(local(schema, "positional"));
  }

  String positionalSeparator(Resolved schema) {
    return local(schema, "positionalSeparator") instanceof Str str
        ? str.value()
        : setting("positionalSeparator");
  }
}
