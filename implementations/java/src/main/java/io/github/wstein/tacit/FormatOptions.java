package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.FormatConfig;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;

/** Explicit format settings, optionally layered over a parsed sidecar and schema defaults. */
public record FormatOptions(Value sidecar, boolean schemaFormat, Map<String, Value> overrides) {
  public FormatOptions {
    Objects.requireNonNull(sidecar);
    overrides = Map.copyOf(overrides);
    FormatConfig.validate(sidecar, overrides);
  }

  public static FormatOptions defaults() {
    return builder().build();
  }

  public static Builder builder() {
    return new Builder();
  }

  public static final class Builder {
    private Value sidecar = Null.INSTANCE;
    private boolean schemaFormat;
    private final Map<String, Value> overrides = new LinkedHashMap<>();

    private Builder() {}

    /** Use a parsed format configuration, normally from a sidecar. */
    public Builder sidecar(Value value) {
      sidecar = value;
      return this;
    }

    /** Read formatting annotations from the supplied schema. */
    public Builder schemaFormat(boolean value) {
      schemaFormat = value;
      return this;
    }

    /** Set an explicit option by its camel-case name in the format option schema. */
    public Builder option(String name, Value value) {
      overrides.put(name, value);
      return this;
    }

    public FormatOptions build() {
      return new FormatOptions(sidecar, schemaFormat, overrides);
    }
  }
}
