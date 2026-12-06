package io.github.wstein.tacit;

import java.util.Objects;
import java.util.Optional;
import java.util.OptionalInt;

/** A structured diagnostic. Schema errors carry a pointer and a line of zero. */
public final class TacitException extends RuntimeException {
  private static final long serialVersionUID = 1L;

  public enum Kind {
    SYNTAX,
    TYPE,
    SCHEMA
  }

  private final Kind kind;
  private final int line;
  private final int column;
  private final String schemaPointer;
  private final String detail;

  public TacitException(Kind kind, int line, int column, String schemaPointer, String detail) {
    super(
        kind == Kind.SCHEMA
            ? "schema " + schemaPointer + ": " + detail
            : "line " + line + ": " + detail);
    this.kind = Objects.requireNonNull(kind);
    this.line = line;
    this.column = column;
    this.schemaPointer = schemaPointer;
    this.detail = Objects.requireNonNull(detail);
  }

  public Kind kind() {
    return kind;
  }

  public int line() {
    return line;
  }

  public OptionalInt column() {
    return column > 0 ? OptionalInt.of(column) : OptionalInt.empty();
  }

  public Optional<String> schemaPointer() {
    return Optional.ofNullable(schemaPointer);
  }

  public String detail() {
    return detail;
  }
}
