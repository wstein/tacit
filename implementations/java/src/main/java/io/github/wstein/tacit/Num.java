package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.Json;
import java.math.BigDecimal;

/** A number stored as its exact JSON lexeme. */
public record Num(String lexeme) implements Value {
  public Num {
    if (!Json.isNumber(lexeme))
      throw new IllegalArgumentException("Invalid JSON number: " + lexeme);
  }

  public BigDecimal toBigDecimal() {
    return new BigDecimal(lexeme);
  }

  public double toDouble() {
    return Double.parseDouble(lexeme);
  }
}
