package io.github.wstein.tacit.internal;

import io.github.wstein.tacit.Str;
import io.github.wstein.tacit.TacitException;
import java.util.ArrayList;
import java.util.List;

final class Lexer {
  private Lexer() {}

  record Line(int number, int indent, String body, String raw, boolean inlineComment) {
    boolean trivia() {
      return body.isEmpty() || body.startsWith("#");
    }
  }

  static final String TAB_ERROR = "Tab is not allowed here. Use a space.";

  static boolean protectedSpace(int point) {
    return point == Generated.BOM || Generated.whitespace(point);
  }

  static String trimSpaces(String text) {
    int start = 0;
    while (start < text.length() && text.charAt(start) == ' ') start++;
    return trimEnd(text.substring(start));
  }

  static String trimEnd(String text) {
    int end = text.length();
    while (end > 0 && text.charAt(end - 1) == ' ') end--;
    return text.substring(0, end);
  }

  static boolean edgeSpace(String value) {
    return !value.isEmpty()
        && (protectedSpace(value.codePointAt(0))
            || protectedSpace(value.codePointBefore(value.length())));
  }

  static List<Line> lines(String source) {
    var lines = new ArrayList<Line>();
    int start = 0;
    int number = 1;
    while (start <= source.length()) {
      int newline = source.indexOf('\n', start);
      int end = newline < 0 ? source.length() : newline;
      if (newline >= 0 && end > start && source.charAt(end - 1) == '\r') end--;
      String raw = source.substring(start, end);
      int surrogate = Json.unpairedSurrogate(raw);
      if (surrogate >= 0) {
        throw new TacitException(
            TacitException.Kind.SYNTAX,
            number,
            raw.codePointCount(0, surrogate) + 1,
            null,
            "unpaired Unicode surrogate");
      }
      int indent = 0;
      while (indent < raw.length() && raw.charAt(indent) == ' ') indent++;
      lines.add(new Line(number++, indent, trimEnd(raw.substring(indent)), raw, false));
      if (newline < 0) break;
      start = newline + 1;
    }
    return lines;
  }

  static int commentOffset(String source) {
    int first = 0;
    while (first < source.length() && source.charAt(first) == ' ') first++;
    if (first < source.length() && source.charAt(first) == '#') return first;
    boolean quote = false;
    for (int index = first; index < source.length(); index++) {
      char ch = source.charAt(index);
      if (quote) {
        if (ch == '\\' && index + 1 < source.length()) index++;
        else if (ch == '"') quote = false;
      } else if (ch == '"' && (index == first || " =[{(".indexOf(source.charAt(index - 1)) >= 0)) {
        quote = true;
      } else if (ch == '#'
          && index > first
          && source.charAt(index - 1) == ' '
          && index + 1 < source.length()
          && source.charAt(index + 1) == ' ') {
        return index;
      }
    }
    return source.length();
  }

  static TacitException rawControl(Line line, boolean textBlock) {
    String raw = line.raw;
    for (int index = 0; index < raw.length(); index++) {
      char ch = raw.charAt(index);
      if (ch != '\t' && Generated.control(ch)) {
        String code = String.format("%04X", (int) ch);
        String detail = "control character U+" + code + " is not allowed";
        if (!textBlock && index < commentOffset(raw)) {
          detail += "; use an escape such as \"\\u" + code + "\" in a quoted string";
        }
        return new TacitException(
            TacitException.Kind.SYNTAX,
            line.number,
            raw.codePointCount(0, index) + 1,
            null,
            detail);
      }
    }
    return null;
  }

  static Line structural(Line line) {
    int comment = commentOffset(line.raw);
    int tab = line.raw.indexOf('\t');
    if (tab >= 0 && tab < comment) {
      throw new TacitException(
          TacitException.Kind.SYNTAX,
          line.number,
          line.raw.codePointCount(0, tab) + 1,
          null,
          TAB_ERROR);
    }
    return new Line(
        line.number,
        line.indent,
        trimEnd(line.raw.substring(line.indent, comment)),
        line.raw,
        line.inlineComment || comment < line.raw.length() && comment > line.indent);
  }

  static int quoteEnd(String source, int start, int line) {
    for (int index = start + 1; index < source.length(); index++) {
      char ch = source.charAt(index);
      if (ch == '"') return index + 1;
      if (ch == '\\' && index + 1 < source.length()) index++;
    }
    throw SchemaResolver.syntax(line, "unterminated quoted string");
  }

  static String unquote(String token, int line) {
    try {
      if (Json.parse(token) instanceof Str str) return str.value();
    } catch (IllegalArgumentException ignored) {
      // The public codec reports a Tacit diagnostic at the container line.
    }
    throw SchemaResolver.syntax(line, "invalid quoted string");
  }

  static boolean completeQuote(String token, int line) {
    return token.startsWith("\"") && quoteEnd(token, 0, line) == token.length();
  }

  static boolean opening(char point) {
    return Generated.DELIMITERS.indexOf(point) >= 0 && "[{(".indexOf(point) >= 0;
  }

  static boolean closing(char point) {
    return Generated.DELIMITERS.indexOf(point) >= 0 && "]})".indexOf(point) >= 0;
  }

  static boolean opener(String value) {
    return !value.isEmpty() && opening(value.charAt(0));
  }

  static char matching(char open) {
    return "]})".charAt("[{(".indexOf(open));
  }
}
