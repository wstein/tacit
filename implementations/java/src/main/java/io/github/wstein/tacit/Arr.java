package io.github.wstein.tacit;

import java.util.List;

/** An immutable array. */
public record Arr(List<Value> values) implements Value {
  public Arr {
    values = List.copyOf(values);
  }
}
