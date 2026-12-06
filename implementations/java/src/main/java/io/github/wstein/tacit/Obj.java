package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.Json;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;

/** An immutable object whose iteration order is its member order. */
public record Obj(Map<String, Value> entries) implements Value {
  public Obj {
    var copy = new LinkedHashMap<String, Value>();
    entries.forEach(
        (key, value) -> copy.put(Json.requireUnicodeScalars(key), Objects.requireNonNull(value)));
    entries = Collections.unmodifiableMap(copy);
  }
}
