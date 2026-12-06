package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.Formatter;
import io.github.wstein.tacit.internal.Json;
import io.github.wstein.tacit.internal.Typer;
import io.github.wstein.tacit.internal.Writer;

/** Public entry points for the dependency-free Tacit Core codec. */
public final class Tacit {
  private Tacit() {}

  public static Value decode(String source, Schema schema) {
    return Typer.decode(source, schema);
  }

  public static String encode(Value value, Schema schema, EncodeOptions options) {
    return Writer.encode(value, schema, options);
  }

  public static String encode(Value value, Schema schema) {
    return encode(value, schema, EncodeOptions.defaults());
  }

  /** Encode with the full formatter: widths, layout paths, and schema formatting settings. */
  public static String encode(Value value, Schema schema, FormatOptions options) {
    return Formatter.encode(value, schema, options);
  }

  /** Format Tacit while preserving source comments and its schema header. */
  public static String format(String source, Schema schema, FormatOptions options) {
    return Formatter.format(source, schema, options);
  }

  public static String format(String source, Schema schema) {
    return format(source, schema, FormatOptions.defaults());
  }

  public static Value parseJson(String source) {
    return Json.parse(source);
  }

  public static String writeJson(Value value) {
    return Json.write(value);
  }
}
