package io.github.wstein.tacit.internal;

import static org.junit.jupiter.api.Assertions.*;

import io.github.wstein.tacit.*;
import java.util.List;
import org.junit.jupiter.api.Test;

class FormatConfigTest {
  @Test
  void mergesExplicitOptionsOverSidecarAndOptInSchemaDefaults() {
    var schema =
        Schema.fromValue(
            Json.parse(
                """
        {"x-tacit-format":{"profile":"compact","defaults":{"inlineLists":true,"tables":true},
        "paths":{"/name":"block","/rows":"groups"}}}
        """));
    var value = Json.parse("{\"name\":[1],\"rows\":[{\"id\":1}]}");
    var sidecar =
        Json.parse(
            """
        {"defaults":{"inlineLists":false,"lineWidth":31},"paths":{"/name":"inline","/absent":"block"}}
        """);
    var config =
        FormatConfig.resolve(
            schema,
            value,
            FormatOptions.builder()
                .sidecar(sidecar)
                .schemaFormat(true)
                .option("tables", new Bool(false))
                .build());
    assertTrue(config.flag("compact"));
    assertFalse(config.coreOptions().inlineLists());
    assertFalse(config.coreOptions().tables());
    assertEquals("inline", config.layout(List.of("name")));
    assertEquals("groups", config.layout(List.of("rows")));
    assertEquals("auto", config.layout(List.of("absent")));
    assertEquals(31, config.width("lineWidth", 100));
    assertFalse(FormatConfig.resolve(schema, value, FormatOptions.defaults()).flag("compact"));
  }

  @Test
  void localPositionalSettingsAndPathLayoutsAreResolvedWithTheirPrecedence() {
    var schema =
        Schema.fromValue(
            Json.parse(
                """
        {"properties":{"a/b":{"type":"object","x-tacit-format":{"positional":true,"positionalSeparator":"comma"}}},
        "x-tacit-format":{"defaults":{"positional":false},"paths":{"/a~1b":"positional"}}}
        """));
    var data = Json.parse("{\"a/b\":{\"x\":1}}");
    var field = new SchemaResolver(schema).root().child("a/b");
    var options =
        FormatOptions.builder().schemaFormat(true).option("positional", new Bool(false)).build();
    var config = FormatConfig.resolve(schema, data, options);
    var path = List.of("a/b");
    config.checkLocal(field, path);
    assertEquals("positional", config.layout(path));
    assertEquals("comma", config.positionalSeparator(field));
    assertFalse(config.positional(field, config.layout(path)));
  }

  @Test
  void objectOnlyPathLayoutsDoNotDisableCompactArrays() {
    var schema =
        Schema.fromValue(
            Json.parse(
                """
        {"type":"object","properties":{"numbers":{"type":"array","items":{"type":"integer"}}}}
        """));
    var value = Json.parse("{\"numbers\":[1,2]}");
    for (String layout : List.of("named", "positional")) {
      var sidecar =
          Json.parse(
              """
          {"profile":"compact","paths":{"/numbers":"%s"}}
          """
                  .formatted(layout));
      var options = FormatOptions.builder().sidecar(sidecar).build();
      assertEquals("numbers 1 2\n", Tacit.encode(value, schema, options));
    }
  }

  @Test
  void validatesPointersAndNestedOptionsAtTheDataPath() {
    var malformed = Json.parse("{\"paths\":{\"/a~2b\":\"inline\"}}");
    assertThrows(
        IllegalArgumentException.class, () -> FormatOptions.builder().sidecar(malformed).build());
    var schema =
        Schema.fromValue(
            Json.parse(
                """
        {"properties":{"a/b":{"x-tacit-format":{"defaults":{"tables":true}}}}}
        """));
    var field = new SchemaResolver(schema).root().child("a/b");
    var config =
        FormatConfig.resolve(
            schema, Json.parse("{\"a/b\":{}}"), FormatOptions.builder().schemaFormat(true).build());
    assertTrue(
        assertThrows(IllegalArgumentException.class, () -> config.checkLocal(field, List.of("a/b")))
            .getMessage()
            .contains("JSON Pointer \"/a~1b\""));
  }
}
