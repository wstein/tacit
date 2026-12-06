package io.github.wstein.tacit.internal;

import io.github.wstein.tacit.*;
import java.util.ArrayList;
import java.util.LinkedHashMap;

/** Minimal JSON interop preserving ordered objects and numeric lexemes. */
public final class Json {
  private Json() {}

  public static Value parse(String source) {
    var parser = new Reader(source);
    Value value = parser.value();
    parser.space();
    if (parser.index != source.length()) throw parser.error();
    return value;
  }

  private static boolean digit(char c) {
    return c >= '0' && c <= '9';
  }

  static int numberEnd(String source, int start) {
    int length = source.length();
    int position = start;
    if (position < length && source.charAt(position) == '-') position++;
    if (position == length || !digit(source.charAt(position))) return start;
    if (source.charAt(position) == '0') position++;
    else while (position < length && digit(source.charAt(position))) position++;
    if (position < length && source.charAt(position) == '.') {
      int fraction = ++position;
      while (position < length && digit(source.charAt(position))) position++;
      if (position == fraction) return start;
    }
    if (position < length && (source.charAt(position) == 'e' || source.charAt(position) == 'E')) {
      position++;
      if (position < length && (source.charAt(position) == '+' || source.charAt(position) == '-'))
        position++;
      int exponent = position;
      while (position < length && digit(source.charAt(position))) position++;
      if (position == exponent) return start;
    }
    return position;
  }

  public static boolean isNumber(String source) {
    return !source.isEmpty() && numberEnd(source, 0) == source.length();
  }

  static boolean integral(String source) {
    int exponent = source.indexOf('e');
    if (exponent < 0) exponent = source.indexOf('E');
    String coefficient = exponent < 0 ? source : source.substring(0, exponent);
    String digits = coefficient.replace(".", "").replace("-", "");
    int last = digits.length() - 1;
    while (last >= 0 && digits.charAt(last) == '0') last--;
    if (last < 0) return true;
    int dot = coefficient.indexOf('.');
    long minimum = (dot < 0 ? 0 : coefficient.length() - dot - 1) - (digits.length() - last - 1L);
    if (exponent < 0) return minimum <= 0;
    String exponentString = source.substring(exponent + 1);
    try {
      return Long.parseLong(exponentString) >= minimum;
    } catch (NumberFormatException largeExponent) {
      return !exponentString.startsWith("-");
    }
  }

  static int unpairedSurrogate(String value) {
    for (int i = 0; i < value.length(); i++) {
      char point = value.charAt(i);
      if (Character.isHighSurrogate(point)) {
        if (i + 1 == value.length() || !Character.isLowSurrogate(value.charAt(i + 1))) return i;
        i++;
      } else if (Character.isLowSurrogate(point)) return i;
    }
    return -1;
  }

  public static String requireUnicodeScalars(String value) {
    int index = unpairedSurrogate(value);
    if (index >= 0) throw new IllegalArgumentException("Unpaired surrogate at offset " + index);
    return value;
  }

  static boolean shape(String source) {
    try {
      parse(source);
      return true;
    } catch (IllegalArgumentException ignored) {
      return false;
    }
  }

  private static final class Reader {
    private final String source;
    private int index;

    private Reader(String source) {
      this.source = source;
    }

    private IllegalArgumentException error() {
      return new IllegalArgumentException("Invalid JSON at offset " + index);
    }

    private void space() {
      while (index < source.length() && " \t\r\n".indexOf(source.charAt(index)) >= 0) index++;
    }

    private boolean take(char token) {
      if (index == source.length() || source.charAt(index) != token) return false;
      index++;
      return true;
    }

    private void expect(char token) {
      if (!take(token)) throw error();
    }

    private String string() {
      expect('"');
      var output = new StringBuilder();
      while (index < source.length()) {
        char current = source.charAt(index++);
        if (current == '"') return requireUnicodeScalars(output.toString());
        if (current < 32) throw error();
        if (current != '\\') {
          output.append(current);
          continue;
        }
        if (index >= source.length()) throw error();
        switch (source.charAt(index++)) {
          case '"', '\\', '/' -> output.append(source.charAt(index - 1));
          case 'b' -> output.append('\b');
          case 'f' -> output.append('\f');
          case 'n' -> output.append('\n');
          case 'r' -> output.append('\r');
          case 't' -> output.append('\t');
          case 'u' -> {
            int point = 0;
            for (int digit = 0; digit < 4; digit++) {
              if (index >= source.length()) throw error();
              char ch = source.charAt(index++);
              int part = "0123456789abcdefABCDEF".indexOf(ch);
              if (part < 0) throw error();
              point = point * 16 + (part >= 16 ? part - 6 : part);
            }
            output.append((char) point);
          }
          default -> throw error();
        }
      }
      throw error();
    }

    private Value value() {
      space();
      if (index == source.length()) throw error();
      return switch (source.charAt(index)) {
        case '"' -> new Str(string());
        case '{' -> object();
        case '[' -> array();
        case 'n' -> literal("null", Null.INSTANCE);
        case 't' -> literal("true", new Bool(true));
        case 'f' -> literal("false", new Bool(false));
        default -> {
          int end = numberEnd(source, index);
          if (end == index) throw error();
          String lexeme = source.substring(index, end);
          index = end;
          yield new Num(lexeme);
        }
      };
    }

    private Value literal(String spelling, Value result) {
      if (!source.startsWith(spelling, index)) throw error();
      index += spelling.length();
      return result;
    }

    private Obj object() {
      index++;
      var entries = new LinkedHashMap<String, Value>();
      space();
      if (take('}')) return new Obj(entries);
      do {
        space();
        String key = string();
        space();
        expect(':');
        if (entries.putIfAbsent(key, value()) != null) {
          throw new IllegalArgumentException("Duplicate JSON key: " + key);
        }
        space();
      } while (take(','));
      expect('}');
      return new Obj(entries);
    }

    private Arr array() {
      index++;
      var values = new ArrayList<Value>();
      space();
      if (take(']')) return new Arr(values);
      do {
        values.add(value());
        space();
      } while (take(','));
      expect(']');
      return new Arr(values);
    }
  }

  public static String write(Value value) {
    var output = new StringBuilder();
    append(output, value);
    return output.toString();
  }

  private static void append(StringBuilder output, Value value) {
    switch (value) {
      case Null ignored -> output.append("null");
      case Bool bool -> output.append(bool.value());
      case Num number -> output.append(number.lexeme());
      case Str str -> quote(output, str.value(), false);
      case Arr arr -> {
        output.append('[');
        boolean comma = false;
        for (Value item : arr.values()) {
          if (comma) output.append(',');
          append(output, item);
          comma = true;
        }
        output.append(']');
      }
      case Obj obj -> {
        output.append('{');
        boolean comma = false;
        for (var entry : obj.entries().entrySet()) {
          if (comma) output.append(',');
          quote(output, entry.getKey(), false);
          output.append(':');
          append(output, entry.getValue());
          comma = true;
        }
        output.append('}');
      }
    }
  }

  static String quote(String text) {
    var output = new StringBuilder();
    quote(output, text, true);
    return output.toString();
  }

  private static void quote(StringBuilder output, String text, boolean escapeDel) {
    output.append('"');
    for (int i = 0; i < text.length(); i++) {
      char c = text.charAt(i);
      switch (c) {
        case '"' -> output.append("\\\"");
        case '\\' -> output.append("\\\\");
        case '\b' -> output.append("\\b");
        case '\f' -> output.append("\\f");
        case '\n' -> output.append("\\n");
        case '\r' -> output.append("\\r");
        case '\t' -> output.append("\\t");
        default -> {
          if (c < 32 || (escapeDel && c == 127)) output.append(String.format("\\u%04x", (int) c));
          else output.append(c);
        }
      }
    }
    output.append('"');
  }
}
