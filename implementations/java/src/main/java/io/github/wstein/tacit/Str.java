package io.github.wstein.tacit;

import java.util.Objects;

/** A Unicode string. */
public record Str(String value) implements Value {
  public Str {
    Objects.requireNonNull(value);
  }
}
