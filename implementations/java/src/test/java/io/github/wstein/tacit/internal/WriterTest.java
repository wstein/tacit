package io.github.wstein.tacit.internal;

import static org.junit.jupiter.api.Assertions.assertEquals;

import io.github.wstein.tacit.Bool;
import io.github.wstein.tacit.EncodeOptions;
import io.github.wstein.tacit.FormatOptions;
import io.github.wstein.tacit.Num;
import io.github.wstein.tacit.Schema;
import io.github.wstein.tacit.Str;
import io.github.wstein.tacit.Tacit;
import org.junit.jupiter.api.Test;

class WriterTest {
  @Test
  void delimitersInKeysPreventFlatBracketMaps() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{"rows":{"type":"object"}}}
        """));
    var value = Tacit.parseJson("{\"rows\":{\")\":\"x\",\"a]b\":\"y\",\"z\":\"foo\"}}");

    String text = Tacit.encode(value, schema, EncodeOptions.builder().flatBrackets(true).build());

    assertEquals("rows\n  ) x\n  a]b y\n  z foo\n", text);
    assertEquals(value, Tacit.decode(text, schema));
  }

  @Test
  void embeddedQuoteInAHeadingKeyPreventsTables() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"array","items":{"type":"object"}}
        """));
    var value = Tacit.parseJson("[{\"x\\\"y\":\"one\",\"x\":\"two\"}]");

    String text = Tacit.encode(value, schema, EncodeOptions.builder().tables(true).build());

    assertEquals("x\"y one\nx two\n", text);
    assertEquals(value, Tacit.decode(text, schema));
  }

  @Test
  void raggedScalarRowsAlignAndFallBackWhenTooWide() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"array","items":{"type":"array","items":{"type":"integer"}}}
        """));
    var value = Tacit.parseJson("[[1],[2,345]]");
    String rows = Tacit.encode(value, schema, FormatOptions.defaults());
    assertEquals("1\n2  345\n", rows);
    assertEquals(value, Tacit.decode(rows, schema));

    var width = FormatOptions.builder().option("lineWidth", new Num("4")).build();
    String marked = Tacit.encode(value, schema, width);
    assertEquals("-\n  1\n-\n  2\n  345\n", marked);
    assertEquals(value, Tacit.decode(marked, schema));
  }

  @Test
  void nestedBracketsFallBackForQuotedTypeOverrides() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{"row":{"type":"object","properties":{"a":{"type":"integer"}}}}}
        """));
    var value = Tacit.parseJson("{\"row\":{\"a\":\"hello\"}}");
    var options =
        FormatOptions.builder()
            .sidecar(Tacit.parseJson("{\"defaults\":{\"inlineContainers\":\"bracketed\"}}"))
            .build();
    String text = Tacit.encode(value, schema, options);
    assertEquals("row\n  a \"hello\"\n", text);
    assertEquals(value, Tacit.decode(text, schema));
  }

  @Test
  void tableFallbackQuotesKeyWithStructuralLookingQuote() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"array","items":{"type":"object","additionalProperties":{"type":"string"}}}
        """));
    var options = FormatOptions.builder().option("tables", new Bool(true)).build();
    for (String opener : new String[] {"(", "[", "{"}) {
      String key = Tacit.writeJson(new Str("a" + opener + "\"b"));
      var value = Tacit.parseJson("[{" + key + ":\"r\",\"zz\":\"q\"}]");
      String expected = key + " r\nzz q\n";
      String formatted = Tacit.encode(value, schema, options);
      assertEquals(expected, formatted);
      assertEquals(value, Tacit.decode(formatted, schema));
      assertEquals(
          expected, Tacit.encode(value, schema, EncodeOptions.builder().tables(true).build()));
    }
  }

  @Test
  void compactFlatTableQuotesMultiwordFinalCell() {
    var schema =
        Schema.fromValue(Tacit.parseJson("{\"type\":\"array\",\"items\":{\"type\":\"object\"}}"));
    var value = Tacit.parseJson("[{\"id\":1,\"note\":\"gift wrap\"}]");
    var compact =
        FormatOptions.builder()
            .sidecar(Tacit.parseJson("{\"profile\":\"compact\"}"))
            .option("tables", new Bool(true))
            .build();
    var readable = FormatOptions.builder().option("tables", new Bool(true)).build();
    String text = Tacit.encode(value, schema, compact);

    assertEquals("id  note\n1   \"gift wrap\"\n", text);
    assertEquals(value, Tacit.decode(text, schema));
    assertEquals("id  note\n1   gift wrap\n", Tacit.encode(value, schema, readable));
  }

  @Test
  void compactScalarRowsQuoteMultiwordCells() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"array","items":{"type":"array","items":{"type":"string"}}}
        """));
    var value = Tacit.parseJson("[[\"item\",\"gift wrap\"]]");
    var compact =
        FormatOptions.builder().sidecar(Tacit.parseJson("{\"profile\":\"compact\"}")).build();
    String text = Tacit.encode(value, schema, compact);

    assertEquals("item  \"gift wrap\"\n", text);
    assertEquals(value, Tacit.decode(text, schema));
    assertEquals("item  gift wrap\n", Tacit.encode(value, schema, FormatOptions.builder().build()));
  }
}
