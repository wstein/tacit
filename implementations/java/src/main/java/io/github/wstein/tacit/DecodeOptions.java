package io.github.wstein.tacit;

import java.util.List;
import java.util.Objects;

/** Options for interpreting schemas and reading documents. */
public record DecodeOptions(List<Value> registry, String draft, boolean strict) {
  public DecodeOptions {
    registry = List.copyOf(registry);
    Objects.requireNonNull(draft);
  }

  public static DecodeOptions defaults() {
    return builder().build();
  }

  public static Builder builder() {
    return new Builder();
  }

  public static final class Builder {
    private List<Value> registry = List.of();
    private String draft = "";
    private boolean strict;

    private Builder() {}

    public Builder registry(List<Value> value) {
      registry = value;
      return this;
    }

    public Builder draft(String value) {
      draft = value;
      return this;
    }

    public Builder strict(boolean value) {
      strict = value;
      return this;
    }

    public DecodeOptions build() {
      return new DecodeOptions(registry, draft, strict);
    }
  }
}
