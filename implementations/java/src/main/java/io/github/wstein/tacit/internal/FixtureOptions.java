package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.SchemaResolver.entries;
import static io.github.wstein.tacit.internal.SchemaResolver.get;
import static io.github.wstein.tacit.internal.SchemaResolver.list;
import static io.github.wstein.tacit.internal.SchemaResolver.string;

import io.github.wstein.tacit.*;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

final class FixtureOptions {
  private static final Set<String> FORMATTER_ONLY = Set.of("schemaFormat", "compact", "listWidth");
  private final Map<String, Value> settings;
  private final Map<String, Value> defaults;
  private final boolean formatter;

  FixtureOptions(Value options) {
    settings = options instanceof Null ? Map.of() : object(options, "options");
    boolean formatted = false;
    for (var option : settings.entrySet()) {
      String key = option.getKey();
      Value value = option.getValue();
      switch (key) {
        case "schemaRef", "draft" -> asString(value, key);
        case "registry" -> {
          if (!(value instanceof Arr)) throw error(key, "expected an array");
        }
        case "strict", "flatBrackets", "schemaFormat", "compact" -> asBoolean(value, key);
        case "listWidth" -> integer(value, key, 1, Long.MAX_VALUE);
        case "formatConfig" -> object(value, key);
        default -> formatted |= setting(key, value).tier().equals("formatter");
      }
      formatted |= FORMATTER_ONLY.contains(key);
    }
    Map<String, Value> config = entries(settings.get("formatConfig"));
    for (String key : config.keySet()) {
      if (!Set.of("profile", "paths", "defaults").contains(key))
        throw error(key, "unknown format config key");
    }
    if (config.containsKey("profile")) {
      String profile = asString(config.get("profile"), "profile");
      if (!Generated.PROFILES.contains(profile)) throw error("profile", "unknown profile");
      formatted |= !profile.equals(Generated.DEFAULT_PROFILE);
    }
    if (config.containsKey("paths")) {
      Map<String, Value> paths = object(config.get("paths"), "paths");
      formatted |= !paths.isEmpty();
      for (var entry : paths.entrySet()) {
        String layout = asString(entry.getValue(), "paths");
        if (!Generated.LAYOUTS.contains(layout)) throw error("paths", "unknown layout " + layout);
      }
    }
    defaults =
        config.containsKey("defaults") ? object(config.get("defaults"), "defaults") : Map.of();
    for (var option : defaults.entrySet()) {
      formatted |= setting(option.getKey(), option.getValue()).tier().equals("formatter");
    }
    formatter = formatted;
  }

  EncodeOptions encode() {
    var merged = new LinkedHashMap<>(defaults);
    merged.putAll(settings);
    var builder = EncodeOptions.builder();
    merged.forEach(
        (key, value) -> {
          switch (key) {
            case "booleanStyle" -> builder.booleanStyle(string(value));
            case "keyColon" -> builder.keyColon(string(value));
            case "listSeparator" -> builder.listSeparator(string(value));
            case "inlineMaps" -> builder.inlineMaps(asBoolean(value, key));
            case "inlineLists" -> builder.inlineLists(asBoolean(value, key));
            case "tables" -> builder.tables(asBoolean(value, key));
            case "markers" -> builder.markers(asBoolean(value, key));
            case "flatBrackets" -> builder.flatBrackets(asBoolean(value, key));
            case "schemaRef" -> builder.schemaRef(string(value));
            default -> {
              /* Formatter and reader settings do not select a Core layout. */
            }
          }
        });
    return builder.build();
  }

  FormatOptions format() {
    var builder = FormatOptions.builder();
    settings.forEach(
        (key, value) -> {
          switch (key) {
            case "schemaFormat" -> builder.schemaFormat(asBoolean(value, key));
            case "formatConfig" -> builder.sidecar(value);
            case "strict", "draft", "registry" -> {}
            default -> builder.option(key, value);
          }
        });
    return builder.build();
  }

  DecodeOptions decode() {
    var builder = DecodeOptions.builder();
    if (settings.containsKey("registry")) builder.registry(list(settings.get("registry")));
    if (settings.containsKey("draft")) builder.draft(asString(settings.get("draft"), "draft"));
    if (settings.containsKey("strict")) builder.strict(asBoolean(settings.get("strict"), "strict"));
    return builder.build();
  }

  String expectedBytes(Obj fixture) {
    Value tier = fixture.entries().get("writerTier");
    if (tier != null && !tier.equals(new Str("formatter")) && !tier.equals(new Str("core")))
      throw error("writerTier", "unknown tier");
    if (fixture.entries().containsKey("baseText")) {
      if (asString(get(fixture, "baseTextReason"), "baseTextReason").isBlank()) {
        throw error("baseTextReason", "expected a reason");
      }
      return asString(get(fixture, "baseText"), "baseText");
    }
    if (formatter || new Str("formatter").equals(tier)) return null;
    return fixture.entries().containsKey("text") ? asString(get(fixture, "text"), "text") : null;
  }

  private static Generated.Option setting(String key, Value value) {
    Generated.Option definition = Generated.OPTIONS.get(key);
    if (definition == null) throw error(key, "unknown format option");
    if (!Set.of("core", "formatter").contains(definition.tier()))
      throw error(key, "unknown format tier");
    switch (definition.type()) {
      case "boolean" -> asBoolean(value, key);
      case "string" -> {
        String spelling = asString(value, key);
        if (!definition.choices().contains(spelling)) throw error(key, "unknown value " + spelling);
      }
      case "integer" -> integer(value, key, definition.minimum(), definition.maximum());
      default -> throw error(key, "unknown format type");
    }
    return definition;
  }

  static int positive(Value value, String field) {
    return Math.toIntExact(integer(value, field, 1, Integer.MAX_VALUE));
  }

  private static long integer(Value value, String field, long min, long max) {
    if (!(value instanceof Num number)) throw error(field, "expected an integer");
    try {
      long parsed = Long.parseLong(number.lexeme());
      if (parsed >= min && parsed <= max) return parsed;
    } catch (NumberFormatException ignored) {
      // The fixture uses exact integer lexemes for numeric options.
    }
    throw error(field, "integer is outside the allowed range");
  }

  private static Map<String, Value> object(Value value, String field) {
    if (value instanceof Obj object) return object.entries();
    throw error(field, "expected an object");
  }

  static String asString(Value value, String field) {
    if (value instanceof Str str) return str.value();
    throw error(field, "expected a string");
  }

  static boolean asBoolean(Value value, String field) {
    if (value instanceof Bool bool) return bool.value();
    throw error(field, "expected a Boolean");
  }

  private static IllegalArgumentException error(String field, String detail) {
    return new IllegalArgumentException(field + ": " + detail);
  }
}
