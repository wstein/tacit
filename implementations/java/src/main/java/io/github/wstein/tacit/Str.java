package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.Json;

/** A Unicode string. */
public record Str(String value) implements Value {
  public Str {
    Json.requireUnicodeScalars(value);
  }
}
