package io.github.wstein.tacit.internal;

import static org.junit.jupiter.api.Assertions.assertEquals;

import io.github.wstein.tacit.*;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.Test;

class FormatCommentsTest {
  @Test
  void preservesSharedCommentFixturesAndIsIdempotent() throws IOException {
    var fixture =
        (Obj) Tacit.parseJson(Files.readString(Path.of("../fixtures/format-comments.json")));
    var schema =
        schema(
            """
        {"type":"object","properties":{
          "name":{"type":"string"},
          "address":{"type":"object","properties":{"city":{"type":"string"}}},
          "tags":{"type":"array","items":{"type":"string"}},
          "bio":{"type":"string"}
        }}
        """);
    for (List<String> keys :
        List.of(
            List.of("input", "text"),
            List.of("multilineInput", "multilineText"),
            List.of("scalarRowsInput", "scalarRowsText"))) {
      String source = ((Str) fixture.entries().get(keys.getFirst())).value();
      String expected = ((Str) fixture.entries().get(keys.getLast())).value();
      check(source, expected, schema, FormatOptions.defaults());
    }
  }

  @Test
  void preservesCommentsAtCompactMemberBoundaries() {
    check(
        "# start\na: x\n# before b\nb: y\nc: z\n# end\n",
        "# start\na x\n# before b\nb y\nc z\n# end\n",
        schema("{\"type\":\"object\"}"),
        enabled("compact"));
  }

  @Test
  void keepsCommentsWithTableRecords() {
    check(
        "# heading\nn  score\n東京  1\n# next row\nx  2\n# end\n",
        "# heading\nn     score\n東京  1\n# next row\nx     2\n# end\n",
        schema(
            """
            {"type":"array","items":{"type":"object","properties":{
              "n":{"type":"string"},"score":{"type":"integer"}
            }}}
            """),
        enabled("tables"));
  }

  @Test
  void avoidsDuplicatingGeneratedAnnotations() {
    var schema =
        schema(
            """
        {"type":"object","title":"Example","properties":{"a":{"type":"string","title":"First field"}}}
        """);
    for (String text :
        List.of(
            "# Example\n# First field\n# handwritten\na x\n",
            "# handwritten\n# Example\n# First field\na x\n")) {
      check(text, text, schema, enabled("comments"));
    }
  }

  @Test
  void keepsCommentedPositionalFieldsNamed() {
    check(
        "address\n    zip: 10115\n    # where they live\n    city: Berlin\n",
        "address\n  zip 10115\n  # where they live\n  city Berlin\n",
        schema(
            """
            {"type":"object","properties":{"address":{"type":"object",
              "x-tacit-positional":["zip","city"],
              "properties":{"zip":{"type":"string"},"city":{"type":"string"}}
            }}}
            """),
        enabled("positional"));
  }

  @Test
  void rejectsReattachmentThatChangesValue() {
    var schema = schema("{\"type\":\"string\"}");
    String source = "# start\nAda\n";
    assertEquals(
        source,
        FormatComments.restore("Mallory\n", source, FormatComments.decode(source, schema), schema));
  }

  private static Schema schema(String source) {
    return Schema.fromValue(Tacit.parseJson(source));
  }

  private static FormatOptions enabled(String option) {
    return FormatOptions.builder().option(option, new Bool(true)).build();
  }

  private static void check(String input, String expected, Schema schema, FormatOptions options) {
    assertEquals(expected, Tacit.format(input, schema, options));
    assertEquals(expected, Tacit.format(expected, schema, options));
    assertEquals(Tacit.decode(input, schema), Tacit.decode(expected, schema));
  }
}
