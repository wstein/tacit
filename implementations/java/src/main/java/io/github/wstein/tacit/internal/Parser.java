package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.Lexer.*;
import static io.github.wstein.tacit.internal.SchemaResolver.syntax;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;

final class Parser {
  private Parser() {}

  static final String SPACED_EQUALS = "remove the spaces around `=` or use `: `";

  record Pair(String key, String token) {}

  record Span(String text, int next) {}

  static int boundary(String source, int start, int line) {
    var closers = new ArrayDeque<Character>();
    closers.push(matching(source.charAt(start)));
    for (int index = start + 1; index < source.length(); ) {
      char c = source.charAt(index);
      if (c == '"') {
        index = quoteEnd(source, index, line);
        continue;
      }
      if (opening(c)) closers.push(matching(c));
      if (closing(c)) {
        if (closers.pop() != c) return -1;
        if (closers.isEmpty()) return index + 1;
      }
      index++;
    }
    return -1;
  }

  static Span fold(String text, List<Line> lines, int start, int end, boolean root) {
    Line opening = lines.get(start);
    var stack = new ArrayDeque<Character>();
    if (!pending(text, stack, opening.number())) {
      if (root
          && lines.subList(start + 1, end).stream().anyMatch(line -> !line.trivia())
          && boundary(text, 0, opening.number()) < 0) {
        throw syntax(opening.number(), "invalid or unclosed multiline container");
      }
      return new Span(text, start + 1);
    }
    if (stack.isEmpty()) return new Span(text, start + 1);
    var result = new StringBuilder(text);
    for (int index = start + 1; index < end; index++) {
      if (lines.get(index).trivia()) continue;
      Line next = structural(lines.get(index));
      String body = next.body();
      if (body.isEmpty()) continue;
      if (next.indent() <= opening.indent() && !closing(body.charAt(0))) break;
      if (stack.size() == 1
          && result.length() == text.length()
          && next.indent() == opening.indent()
          && body.startsWith(stack.peek() + " ")
          && !body.contains("=")) break;
      if (!pending(body, stack, opening.number())) break;
      result.append('\n').append(body);
      if (stack.isEmpty()) return new Span(result.toString(), index + 1);
    }
    if (root && boundary(text, 0, opening.number()) < 0) {
      throw syntax(opening.number(), "invalid or unclosed multiline container");
    }
    // A failed continuation is tentative until the typer selects a value form.
    return new Span(text, start + 1);
  }

  private static boolean pending(String text, ArrayDeque<Character> stack, int line) {
    for (int index = 0; index < text.length(); ) {
      char c = text.charAt(index);
      boolean boundary = index == 0 || " =[{(".indexOf(text.charAt(index - 1)) >= 0;
      if (c == '"' && (boundary || !stack.isEmpty())) {
        index = quoteEnd(text, index, line);
        continue;
      }
      if (opening(c) && (boundary || !stack.isEmpty())) stack.push(matching(c));
      if (closing(c) && !stack.isEmpty() && stack.pop() != c) return false;
      index++;
    }
    return true;
  }

  static List<String> words(String text, char delimiter, int minSpaces, int line) {
    return words(text, delimiter, minSpaces, line, false);
  }

  static List<String> words(
      String text, char delimiter, int minSpaces, int line, boolean positional) {
    var result = new ArrayList<String>();
    int start = 0;
    for (int index = 0; index < text.length(); ) {
      char c = text.charAt(index);
      boolean boundary = index == start || " =[{(".indexOf(text.charAt(index - 1)) >= 0;
      if (c == '"' && boundary) {
        index = quoteEnd(text, index, line);
        continue;
      }
      if (opening(c)
          && (delimiter != ',' || positional)
          && (index == start
              || text.charAt(index - 1) == '='
              || positional && text.charAt(index - 1) == ' ')) {
        int end = boundary(text, index, line);
        if (end >= 0) {
          index = end;
          continue;
        }
      }
      if (c != delimiter) {
        index++;
        continue;
      }
      int next = index + 1;
      while (next < text.length() && text.charAt(next) == ' ') next++;
      boolean separates =
          delimiter == ' ' ? next - index >= minSpaces : next > index + 1 || next == text.length();
      if (separates) {
        if (index > start || delimiter != ' ') result.add(text.substring(start, index));
        start = delimiter == ' ' ? next : Math.min(index + 2, text.length());
      }
      index = next;
    }
    if (start < text.length() || delimiter != ' ') result.add(text.substring(start));
    return result;
  }

  static Pair keyValue(String text, int line) {
    if (text.isEmpty()) throw syntax(line, "expected a key");
    boolean quoted = text.startsWith("\"");
    int end = quoted ? quoteEnd(text, 0, line) : 0;
    if (!quoted) {
      while (end < text.length()
          && text.charAt(end) != ' '
          && !(end > 0
              && text.charAt(end) == ':'
              && (end + 1 == text.length() || text.charAt(end + 1) == ' '))) end++;
    }
    String key = quoted ? unquote(text.substring(0, end), line) : text.substring(0, end);
    if (!quoted && key.contains("=")) throw syntax(line, "quote object keys containing =");
    if (end < text.length() && text.charAt(end) == ':') end++;
    String tail = text.substring(end);
    if (!tail.isEmpty() && !tail.startsWith(" ")) throw syntax(line, "expected space after key");
    return new Pair(key, trimSpaces(tail));
  }

  static Pair assignment(String token, int line) {
    int end = token.startsWith("\"") ? quoteEnd(token, 0, line) : 0;
    int separator = token.indexOf('=', end);
    if (separator <= 0 || separator == token.length() - 1 || (end > 0 && separator != end))
      return null;
    String spelling = token.substring(0, separator);
    if (!spelling.startsWith("\"") && spelling.codePoints().anyMatch(Lexer::protectedSpace)
        || opener(spelling)) return null;
    return new Pair(
        spelling.startsWith("\"") ? unquote(spelling, line) : spelling,
        token.substring(separator + 1));
  }

  static List<Pair> assignments(String text, int line) {
    var result = new ArrayList<Pair>();
    for (String token : words(text, ' ', 1, line)) {
      Pair pair = assignment(token, line);
      if (pair == null) return List.of();
      result.add(pair);
    }
    return result;
  }

  static List<String> inlineTokens(String text, int line) {
    return inlineTokens(text, line, words(text, ',', 1, line));
  }

  static List<String> inlineTokens(String text, int line, List<String> comma) {
    List<String> selected = comma.size() > 1 ? comma : words(text, ' ', 1, line);
    for (String token : selected) {
      if (token.startsWith("\"")) unquote(token, line);
      else if (token.isEmpty()
          || token.startsWith(",")
          || token.endsWith(",")
          || opener(token)
          || (comma.size() > 1
              && (token.contains("\"") || token.contains(", ") || edgeSpace(token)))) {
        throw syntax(line, "invalid bare inline list item");
      }
    }
    return selected;
  }

  static boolean marker(String text) {
    return text.equals("-") || text.startsWith("- ");
  }
}
