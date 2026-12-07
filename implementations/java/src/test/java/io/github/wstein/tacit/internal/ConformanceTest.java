package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.FixtureOptions.asString;
import static io.github.wstein.tacit.internal.FixtureOptions.positive;
import static io.github.wstein.tacit.internal.SchemaResolver.get;
import static org.junit.jupiter.api.Assertions.*;

import io.github.wstein.tacit.*;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

class ConformanceTest {
  private static final Path ROOT = Path.of("../..");

  @TestFactory
  List<DynamicTest> sharedCorpus() throws IOException {
    var tests = new ArrayList<DynamicTest>();
    for (String section : List.of("cases", "draft-0.10")) {
      List<Path> files;
      try (var paths = Files.list(ROOT.resolve("conformance").resolve(section))) {
        files = paths.filter(path -> path.toString().endsWith(".json")).sorted().toList();
      }
      for (Path file : files) {
        var fixtures = (Arr) Json.parse(Files.readString(file));
        for (Value value : fixtures.values()) {
          var fixture = (Obj) value;
          String name = asString(get(fixture, "name"), "name");
          tests.add(
              DynamicTest.dynamicTest(name, () -> assertDoesNotThrow(() -> verify(fixture), name)));
        }
      }
    }
    assertFalse(tests.isEmpty(), "shared corpus");
    return tests;
  }

  private static void verify(Obj fixture) {
    var options = new FixtureOptions(get(fixture, "options"));
    var schema = ConformanceDriver.selectedSchema(get(fixture, "schema"), options);
    String input = asString(fixture.entries().getOrDefault("input", get(fixture, "text")), "input");
    String bytes = options.expectedBytes(fixture);
    if (fixture.entries().containsKey("diagnostic")) {
      var expected = (Obj) get(fixture, "diagnostic");
      var kind =
          TacitException.Kind.valueOf(
              asString(get(expected, "kind"), "kind").toUpperCase(Locale.ROOT));
      int line = kind == TacitException.Kind.SCHEMA ? 0 : positive(get(expected, "line"), "line");
      String pointer =
          kind == TacitException.Kind.SCHEMA
              ? asString(get(expected, "schemaPointer"), "schemaPointer")
              : null;
      var actual = assertThrows(TacitException.class, () -> Tacit.decode(input, schema));
      assertEquals(kind, actual.kind(), actual.getMessage());
      assertEquals(line, actual.line(), actual.getMessage());
      assertEquals(pointer, actual.schemaPointer().orElse(null), actual.getMessage());
      if (expected.entries().containsKey("column")) {
        assertEquals(
            positive(get(expected, "column"), "column"),
            actual.column().orElse(0),
            actual.getMessage());
      }
      return;
    }
    assertTrue(fixture.entries().containsKey("value"), "missing expected value");
    Value expected = get(fixture, "value");
    assertEquals(Json.write(expected), Json.write(Tacit.decode(input, schema)));
    if (new Bool(true).equals(get(fixture, "readerOnly"))) return;
    String output = Tacit.encode(expected, schema, options.encode());
    if (bytes != null) assertEquals(bytes, output);
    assertEquals(Json.write(expected), Json.write(Tacit.decode(output, schema)), output);
    if (fixture.entries().get("text") instanceof Str exact) {
      String formatted = Tacit.encode(expected, schema, options.format());
      assertEquals(exact.value(), formatted, "formatter bytes");
      assertEquals(Json.write(expected), Json.write(Tacit.decode(formatted, schema)), formatted);
    }
  }

  @Test
  void bundledMetaLightIsByteExact() throws IOException {
    assertEquals(
        Files.readString(ROOT.resolve("implementations/ruby/lib/meta_light.schema.json")),
        Generated.META_LIGHT);
    assertEquals(
        Json.write(Json.parse(Generated.META_LIGHT)), Json.write(Schema.metaLight().value()));
  }

  @Test
  void detectsDuplicateKeysInLargeObjects() {
    var source = new StringBuilder();
    for (int i = 0; i < 20_000; i++) source.append("key").append(i).append(" value\n");
    var schema = Schema.fromValue(Null.INSTANCE);
    assertTimeout(
        Duration.ofSeconds(2),
        () -> {
          var result = (Obj) Tacit.decode(source.toString(), schema);
          assertEquals(20_000, result.entries().size());
          source.append("key0 duplicate\n");
          var error =
              assertThrows(TacitException.class, () -> Tacit.decode(source.toString(), schema));
          assertEquals(TacitException.Kind.SYNTAX, error.kind());
          assertEquals(20_001, error.line());
        });
  }

  @Test
  void proseAtMemberIsSelectedBySchema() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{"a":{"type":"string"},"b":{"type":"array","items":{"type":"string"}}}}
        """));
    assertEquals(
        "{\"a\":\"first second\",\"b\":[\"first\",\"second\"]}",
        Tacit.writeJson(Tacit.decode("a first second\nb first second\n", schema)));
  }

  @Test
  void tablesTakePrecedenceOverMarkersAndFlatBrackets() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"array","items":{"type":"object","properties":{"a":{"type":"integer"},"b":{"type":"integer"}}}}
        """));
    var value = Tacit.parseJson("[{\"a\":1,\"b\":2}]");
    assertEquals(
        "a  b\n1  2\n",
        Tacit.encode(
            value,
            schema,
            EncodeOptions.builder().tables(true).markers(true).flatBrackets(true).build()));
  }

  @Test
  void flatBracketsTakePrecedenceOverInlineMapsAndLists() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{
          "tags":{"type":"array","items":{"type":"string"}},
          "address":{"type":"object","properties":{"zip":{"type":"string"},"city":{"type":"string"}}}}}
        """));
    var value =
        Tacit.parseJson(
            "{\"tags\":[\"admin\",\"dev\"],\"address\":{\"zip\":\"10115\",\"city\":\"Berlin\"}}");
    String text =
        Tacit.encode(
            value,
            schema,
            EncodeOptions.builder().inlineLists(true).inlineMaps(true).flatBrackets(true).build());
    assertEquals("tags [admin dev]\naddress {zip: 10115, city: Berlin}\n", text);
    assertEquals(value, Tacit.decode(text, schema));
  }

  @Test
  void nestedListsFallBackToTheBaseLayout() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{"tags":{"type":"array","items":{"type":"array","items":{"type":"integer"}}}}}
        """));
    var value = Tacit.parseJson("{\"tags\":[[1,2]]}");
    String text =
        Tacit.encode(
            value, schema, EncodeOptions.builder().inlineLists(true).flatBrackets(true).build());
    assertEquals("tags\n  1  2\n", text);
    assertEquals(value, Tacit.decode(text, schema));
  }

  @Test
  void loneColonIsAKeyInBlockAndInlineForms() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{"data":{"type":"object","properties":{":":{"type":"string"}}}}}
        """));
    var value = Tacit.parseJson("{\":\":\"hello\",\"data\":{\":\":\"nested\"}}");
    assertEquals(value, Tacit.decode(": hello\ndata : nested\n", schema));
    assertEquals(value, Tacit.decode(":: hello\ndata\n  :: nested\n", schema));
    assertEquals(
        ": hello\ndata : nested\n",
        Tacit.encode(value, schema, EncodeOptions.builder().inlineMaps(true).build()));
  }
}
