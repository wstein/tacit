package io.github.wstein.tacit.internal;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;

/** RFC 3986 reference resolution for caller-supplied schema resources. */
final class SchemaUri {
  private record Parts(
      String scheme, String authority, String path, String query, String fragment) {}

  private SchemaUri() {}

  static String resourceAddress(String uri) {
    return head(uri, '#');
  }

  private static String head(String text, char delimiter) {
    int index = text.indexOf(delimiter);
    return index < 0 ? text : text.substring(0, index);
  }

  private static String tail(String text, char delimiter) {
    int index = text.indexOf(delimiter);
    return index < 0 ? null : text.substring(index + 1);
  }

  private static boolean alpha(char point) {
    return point >= 'a' && point <= 'z' || point >= 'A' && point <= 'Z';
  }

  private static int schemeEnd(String text) {
    if (text.isEmpty() || !alpha(text.charAt(0))) return -1;
    for (int i = 1; i < text.length(); i++) {
      char point = text.charAt(i);
      if (point == ':') return i;
      if (!alpha(point) && !(point >= '0' && point <= '9') && "+-.".indexOf(point) < 0) return -1;
    }
    return -1;
  }

  private static Parts parts(String text) {
    String address = head(text, '#');
    String path = head(address, '?');
    int schemeEnd = schemeEnd(path);
    String scheme = schemeEnd < 0 ? null : path.substring(0, schemeEnd);
    path = path.substring(schemeEnd + 1);
    String authority = null;
    if (path.startsWith("//")) {
      authority = head(path.substring(2), '/');
      path = path.substring(2 + authority.length());
    }
    return new Parts(scheme, authority, path, tail(address, '?'), tail(text, '#'));
  }

  static String resolveUri(String base, String reference) {
    Parts from = parts(base);
    Parts relative = parts(reference);
    String scheme = relative.scheme == null ? from.scheme : relative.scheme;
    String authority = relative.authority;
    String path = relative.path;
    String query = relative.query;
    if (relative.scheme == null && relative.authority == null) {
      authority = from.authority;
      if (path.isEmpty()) {
        path = from.path;
        if (query == null) query = from.query;
      } else if (!path.startsWith("/")) {
        String directory = from.path.substring(0, from.path.lastIndexOf('/') + 1);
        if (authority != null && from.path.isEmpty()) directory = "/";
        path = removeDotSegments(directory + path);
      } else path = removeDotSegments(path);
    } else path = removeDotSegments(path);
    return (scheme == null ? "" : scheme + ":")
        + (authority == null ? "" : "//" + authority)
        + path
        + (query == null ? "" : "?" + query)
        + (relative.fragment == null ? "" : "#" + relative.fragment);
  }

  private static String removeDotSegments(String path) {
    // Each segment retains its leading slash, including empty segments.
    var segments = new ArrayList<String>();
    for (int i = 0; i < path.length(); ) {
      if (path.startsWith("../", i)) i += 3;
      else if (path.startsWith("./", i) || path.startsWith("/./", i)) i += 2;
      else if (path.startsWith("/../", i)) {
        if (!segments.isEmpty()) segments.removeLast();
        i += 3;
      } else {
        String rest = path.substring(i);
        if (rest.equals(".") || rest.equals("..")) break;
        if (rest.equals("/.") || rest.equals("/..")) {
          if (rest.equals("/..") && !segments.isEmpty()) segments.removeLast();
          segments.add("/");
          break;
        }
        int end = path.indexOf('/', i + 1);
        if (end < 0) end = path.length();
        segments.add(path.substring(i, end));
        i = end;
      }
    }
    return String.join("", segments);
  }

  static String decodeFragment(String fragment) {
    var output = new StringBuilder();
    for (int index = 0; index < fragment.length(); ) {
      char c = fragment.charAt(index);
      if (c != '%') {
        output.append(c);
        index++;
        continue;
      }
      var bytes = new ByteArrayOutputStream();
      do {
        if (index + 2 >= fragment.length()) return null;
        int high = digit(fragment.charAt(index + 1));
        int low = digit(fragment.charAt(index + 2));
        if (high < 0 || low < 0) return null;
        bytes.write(high * 16 + low);
        index += 3;
      } while (index < fragment.length() && fragment.charAt(index) == '%');
      try {
        output.append(
            StandardCharsets.UTF_8
                .newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes.toByteArray())));
      } catch (CharacterCodingException invalid) {
        return null;
      }
    }
    return output.toString();
  }

  private static int digit(char ch) {
    int digit = "0123456789abcdefABCDEF".indexOf(ch);
    return digit >= 16 ? digit - 6 : digit;
  }
}
