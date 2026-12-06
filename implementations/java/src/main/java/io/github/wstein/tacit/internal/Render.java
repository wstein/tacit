package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Lexer.*;
import static io.github.wstein.tacit.internal.Parser.assignments;

import io.github.wstein.tacit.*;
import io.github.wstein.tacit.internal.SchemaResolver.Resolved;
import java.util.ArrayList;
import java.util.List;

final class Render {
  private Render() {}

  enum Position {
    LINE,
    MEMBER,
    CELL,
    INLINE,
    BRACKET,
    ASSIGNED
  }

  static String pad(int indent, String text) {
    return " ".repeat(indent) + text;
  }

  static boolean scalar(Value value) {
    return !(value instanceof Arr || value instanceof Obj);
  }

  static boolean headerLike(String text) {
    return text.startsWith("$schema ") || text.startsWith("$schema: ");
  }

  static boolean simpleWord(String text) {
    return !text.isEmpty()
        && !text.startsWith("\"")
        && !opener(text)
        && !text.contains(" ")
        && text.codePoints().noneMatch(Generated::control);
  }

  static boolean boundaryQuote(String text, boolean onlyUnclosed) {
    for (int i = 0; i < text.length(); i++) {
      if (!opening(text.charAt(i))
          || (i > 0 && text.charAt(i - 1) != ' ' && text.charAt(i - 1) != '=')) continue;
      if (!onlyUnclosed) return true;
      try {
        if (Parser.boundary(text, i, 1) < 0) return true;
      } catch (TacitException invalid) {
        return true;
      }
    }
    return false;
  }

  static String keyToken(String key) {
    return key.isEmpty()
            || List.of("-", "$schema").contains(key)
            || (key.length() > 1 && key.endsWith(":"))
            || "#\"[{(".indexOf(key.charAt(0)) >= 0
            // The token scanner treats a quote immediately after an opener as structural.
            || key.contains("(\"")
            || key.contains("[\"")
            || key.contains("{\"")
            || key.codePoints().anyMatch(c -> protectedSpace(c) || Generated.control(c) || c == '=')
        ? Json.quote(key)
        : key;
  }

  static boolean bareToken(String text) {
    return text.codePoints()
        .noneMatch(
            c ->
                protectedSpace(c)
                    || Generated.control(c)
                    || Generated.DELIMITERS.indexOf(c) >= 0
                    || Generated.CONDITIONAL_SEPARATORS.indexOf(c) >= 0
                    || c == '"');
  }

  private static boolean packedString(String text) {
    try {
      return assignments(text, 1).size() > 1;
    } catch (TacitException error) {
      return false;
    }
  }

  static String emit(Value value, Resolved schema, EncodeOptions options, Position position) {
    if (value instanceof Bool bool && !schema.allows("string") && position != Position.BRACKET) {
      return switch (options.booleanStyle()) {
        case "yes-no" -> bool.value() ? "yes" : "no";
        case "on-off" -> bool.value() ? "on" : "off";
        default -> Json.write(value);
      };
    }
    if (value instanceof Str str) {
      String text = str.value();
      boolean quote =
          text.isEmpty()
              || text.equals("-")
              || edgeSpace(text)
              || "\"=#".indexOf(text.charAt(0)) >= 0
              || text.contains(" #")
              || text.codePoints().anyMatch(Generated::control)
              || !schema.allows("string")
              || schema.literal(text)
              || (opener(text) && schema.containers())
              || (position == Position.MEMBER && boundaryQuote(text, true))
              || (schema.allows("object") && packedString(text))
              || ((position == Position.LINE
                      || position == Position.CELL
                      || position == Position.INLINE)
                  && text.startsWith("- "))
              || (position == Position.LINE && headerLike(text))
              || (position == Position.CELL && (text.contains("  ") || boundaryQuote(text, false)))
              || (position == Position.BRACKET && !bareToken(text))
              || (position == Position.ASSIGNED
                  && (text.contains(" ") || text.contains("\"") || boundaryQuote(text, false)));
      return quote ? Json.quote(text) : text;
    }
    return Json.write(value);
  }

  static String bracket(Value value, Resolved schema, EncodeOptions options) {
    return switch (value) {
      case Arr values -> {
        Resolved item = schema.item();
        var children =
            values.values().stream().map(child -> bracket(child, item, options)).toList();
        yield "[" + String.join(" ", children) + "]";
      }
      case Obj object -> {
        var parts = new ArrayList<String>();
        object
            .entries()
            .forEach(
                (key, child) ->
                    parts.add(
                        (bareToken(key) ? keyToken(key) : Json.quote(key))
                            + ": "
                            + bracket(child, schema.child(key), options)));
        yield "{" + String.join(", ", parts) + "}";
      }
      case Str str -> {
        String text = str.value();
        int start = text.startsWith("-") ? 1 : 0;
        boolean leadingZero =
            text.length() > start + 1
                && text.charAt(start) == '0'
                && text.charAt(start + 1) >= '0'
                && text.charAt(start + 1) <= '9';
        yield Json.isNumber(text) || leadingZero || List.of("true", "false", "null").contains(text)
            ? Json.quote(text)
            : emit(value, schema, options, Position.BRACKET);
      }
      default -> emit(value, schema, options, Position.BRACKET);
    };
  }

  static boolean commaWord(String text) {
    return !edgeSpace(text)
        && !text.startsWith(",")
        && !text.endsWith(",")
        && !text.contains(", ")
        && !text.contains("\"")
        && !opener(text)
        && text.codePoints().noneMatch(Generated::control);
  }
}
