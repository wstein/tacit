package io.github.wstein.tacit;

import io.github.wstein.tacit.internal.Generated;
import io.github.wstein.tacit.internal.Json;

/** Core writer options. Table output uses unaligned cells. */
public record EncodeOptions(
    String keyColon,
    String booleanStyle,
    String listSeparator,
    boolean markers,
    boolean inlineLists,
    boolean inlineMaps,
    boolean flatBrackets,
    boolean tables,
    String schemaRef) {
  public EncodeOptions {
    if (schemaRef != null) Json.requireUnicodeScalars(schemaRef);
    Generated.requireEnum("keyColon", keyColon);
    Generated.requireEnum("booleanStyle", booleanStyle);
    Generated.requireEnum("listSeparator", listSeparator);
  }

  public static EncodeOptions defaults() {
    return builder().build();
  }

  public static Builder builder() {
    return new Builder();
  }

  public static final class Builder {
    private String keyColon = Generated.defaultString("keyColon");
    private String booleanStyle = Generated.defaultString("booleanStyle");
    private String listSeparator = Generated.defaultString("listSeparator");
    private boolean markers = Generated.defaultBoolean("markers");
    private boolean inlineLists = Generated.defaultBoolean("inlineLists");
    private boolean inlineMaps = Generated.defaultBoolean("inlineMaps");
    private boolean flatBrackets;
    private boolean tables = Generated.defaultBoolean("tables");
    private String schemaRef;

    private Builder() {}

    public Builder keyColon(String value) {
      keyColon = value;
      return this;
    }

    public Builder booleanStyle(String value) {
      booleanStyle = value;
      return this;
    }

    public Builder listSeparator(String value) {
      listSeparator = value;
      return this;
    }

    public Builder markers(boolean value) {
      markers = value;
      return this;
    }

    public Builder inlineLists(boolean value) {
      inlineLists = value;
      return this;
    }

    public Builder inlineMaps(boolean value) {
      inlineMaps = value;
      return this;
    }

    public Builder flatBrackets(boolean value) {
      flatBrackets = value;
      return this;
    }

    public Builder tables(boolean value) {
      tables = value;
      return this;
    }

    public Builder schemaRef(String value) {
      schemaRef = value;
      return this;
    }

    public EncodeOptions build() {
      return new EncodeOptions(
          keyColon,
          booleanStyle,
          listSeparator,
          markers,
          inlineLists,
          inlineMaps,
          flatBrackets,
          tables,
          schemaRef);
    }
  }
}
