package io.github.wstein.tacit.internal;

import java.util.regex.Pattern;

/** Translate the portable schema pattern dialect to Java regular expressions. */
final class SchemaPattern {
  private static final String SPACE =
      "\\u0009-\\u000d \\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff";
  private static final String NONSPACE =
      "\\x{0}-\\u0008\\u000e-\\u001f\\u0021-\\u009f\\u00a1-\\u167f"
          + "\\u1681-\\u1fff\\u200b-\\u2027\\u202a-\\u202e\\u2030-\\u205e"
          + "\\u2060-\\u2fff\\u3001-\\ufefe\\uff00-\\x{10ffff}";
  private static final String WORD = "[A-Za-z0-9_]";
  private static final String BOUNDARY =
      "(?:(?<!" + WORD + ")(?=" + WORD + ")|(?<=" + WORD + ")(?!" + WORD + "))";
  private static final String IDENTITY = "^$\\.*+?()[]{}|/";
  private static final Pattern REPEAT = Pattern.compile("\\{[0-9]+(?:,[0-9]*)?\\}");

  private final String pattern;
  private final StringBuilder translated = new StringBuilder();
  private int position;

  private SchemaPattern(String pattern) {
    this.pattern = pattern;
  }

  static Pattern compile(String pattern) {
    return new SchemaPattern(pattern).translate();
  }

  private boolean at(char ch) {
    return position < pattern.length() && pattern.charAt(position) == ch;
  }

  private boolean take(char ch) {
    if (!at(ch)) return false;
    position++;
    return true;
  }

  private Pattern translate() {
    if (pattern.codePointCount(0, pattern.length()) > 4096)
      throw new IllegalArgumentException("pattern exceeds 4096 characters");
    int groups = 0;
    boolean inClass = false;
    Boolean classLeft = null;
    boolean classRange = false;
    boolean atom = false;
    boolean quantified = false;
    while (position < pattern.length()) {
      char ch = pattern.charAt(position++);
      if (ch == '\\') {
        boolean isLiteral =
            position >= pattern.length() || "dDwWsS".indexOf(pattern.charAt(position)) < 0;
        atom = escape(inClass);
        if (inClass) {
          if (classRange && !isLiteral)
            throw new IllegalArgumentException("class ranges require two literal endpoints");
          classLeft = classRange ? null : isLiteral;
          classRange = false;
        }
        quantified = false;
      } else if (inClass) {
        if (ch == ']') {
          translated.append(ch);
          inClass = false;
          atom = true;
          quantified = false;
        } else if (ch == '-' && classLeft != null && !at(']')) {
          if (!classLeft)
            throw new IllegalArgumentException("class ranges require two literal endpoints");
          translated.append(ch);
          classLeft = null;
          classRange = true;
        } else {
          int point = pattern.codePointAt(position - 1);
          position += Character.charCount(point) - 1;
          literal(point);
          classLeft = classRange ? null : Boolean.TRUE;
          classRange = false;
        }
      } else if (ch == '[') {
        boolean negative = take('^');
        if (take(']')) {
          translated.append(negative ? "[\\s\\S]" : "(?!)");
          atom = true;
          quantified = false;
        } else {
          translated.append(negative ? "[^" : "[");
          inClass = true;
          classLeft = null;
          classRange = false;
        }
      } else if (ch == '(') {
        if (take('?') && !take(':')) throw new IllegalArgumentException("unsupported group");
        if (++groups > 64) throw new IllegalArgumentException("group nesting exceeds 64 levels");
        translated.append("(?:");
        atom = false;
      } else if (ch == ')') {
        if (--groups < 0) throw new IllegalArgumentException("unmatched closing parenthesis");
        translated.append(ch);
        atom = true;
        quantified = false;
      } else if ("^$|".indexOf(ch) >= 0) {
        translated.append(ch == '^' ? "\\A" : ch == '$' ? "\\z" : "|");
        atom = false;
      } else if ("*+?{".indexOf(ch) >= 0) {
        if (!atom || quantified) throw new IllegalArgumentException("invalid quantifier");
        if (ch == '{') {
          var count = REPEAT.matcher(pattern).region(position - 1, pattern.length());
          if (!count.lookingAt()) throw new IllegalArgumentException("invalid repetition");
          String spelling = count.group();
          translated.append('{');
          String[] bounds = spelling.substring(1, spelling.length() - 1).split(",", -1);
          for (int i = 0; i < bounds.length; i++) {
            if (i > 0) translated.append(',');
            if (!bounds[i].isEmpty()) translated.append(bound(bounds[i]));
          }
          translated.append('}');
          position = count.end();
        } else {
          translated.append(ch);
        }
        if (take('?')) translated.append('?');
        quantified = true;
      } else if (ch == ']' || ch == '}') {
        throw new IllegalArgumentException("unmatched closing delimiter");
      } else {
        if (ch == '.') translated.append("[^\\n\\r\\u2028\\u2029]");
        else {
          int point = pattern.codePointAt(position - 1);
          position += Character.charCount(point) - 1;
          literal(point);
        }
        atom = true;
        quantified = false;
      }
    }
    if (inClass || groups != 0) throw new IllegalArgumentException("unclosed class or group");
    return Pattern.compile(translated.toString());
  }

  private boolean escape(boolean inClass) {
    if (position == pattern.length()) throw new IllegalArgumentException("unfinished escape");
    char ch = pattern.charAt(position++);
    if (ch == 's' || ch == 'S') {
      if (!inClass) translated.append('[');
      translated.append(ch == 's' ? SPACE : NONSPACE);
      if (!inClass) translated.append(']');
    } else if ("dDwWtnrf".indexOf(ch) >= 0) {
      translated.append('\\').append(ch);
    } else if (ch == 'v' || ch == 'b' && inClass) {
      literal(ch == 'v' ? 11 : 8);
    } else if ((ch == 'b' || ch == 'B') && !inClass) {
      if (ch == 'b') translated.append(BOUNDARY);
      else translated.append("(?!").append(BOUNDARY).append(')');
      return false;
    } else if (ch == '0' && (position == pattern.length() || !digit(pattern.charAt(position)))) {
      literal(0);
    } else if (ch == 'c' && position < pattern.length() && asciiLetter(pattern.charAt(position))) {
      literal(pattern.charAt(position++) & 31);
    } else if (ch == 'x' || ch == 'u') {
      boolean braced = ch == 'u' && take('{');
      int end = braced ? pattern.indexOf('}', position) : position + (ch == 'x' ? 2 : 4);
      if (end < 0 || end > pattern.length() || end == position)
        throw new IllegalArgumentException("invalid hexadecimal escape");
      int point = 0;
      for (; position < end; position++) {
        char digit = pattern.charAt(position);
        int value = digit <= 127 ? Character.digit(digit, 16) : -1;
        if (value < 0 || point > 0x10ffff / 16)
          throw new IllegalArgumentException("invalid hexadecimal escape");
        point = point * 16 + value;
      }
      if (braced) position++;
      literal(point);
    } else if (IDENTITY.indexOf(ch) >= 0 || inClass && ch == '-') {
      literal(ch);
    } else {
      throw new IllegalArgumentException("invalid or unsupported escape");
    }
    return true;
  }

  private void literal(int point) {
    if (!Character.isValidCodePoint(point) || point >= 0xd800 && point <= 0xdfff)
      throw new IllegalArgumentException("expected a Unicode scalar escape");
    translated.append("\\x{").append(Integer.toHexString(point)).append('}');
  }

  private static int bound(String digits) {
    int value = 0;
    for (int i = 0; i < digits.length(); i++) {
      value = value * 10 + digits.charAt(i) - '0';
      if (value > 65535) throw new IllegalArgumentException("repetition count exceeds 65,535");
    }
    return value;
  }

  private static boolean digit(char ch) {
    return ch >= '0' && ch <= '9';
  }

  private static boolean asciiLetter(char ch) {
    return ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z';
  }
}
