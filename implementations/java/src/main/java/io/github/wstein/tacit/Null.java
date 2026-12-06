package io.github.wstein.tacit;

/** The JSON null value. */
public record Null() implements Value {
  public static final Null INSTANCE = new Null();
}
