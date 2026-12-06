package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.Generated;
import io.github.wstein.tacit.internal.Json;
import java.util.Objects;

/** A JSON Schema document together with its explicit resolution settings. */
public record Schema(Value value, DecodeOptions options) {
  public Schema {
    Objects.requireNonNull(value);
    Objects.requireNonNull(options);
  }

  public static Schema fromValue(Value value) {
    return fromValue(value, DecodeOptions.defaults());
  }

  public static Schema fromValue(Value value, DecodeOptions options) {
    return new Schema(value, options);
  }

  /** The bundled JSON Schema meta-light schema. */
  public static Schema metaLight() {
    return fromValue(Json.parse(Generated.META_LIGHT));
  }
}
