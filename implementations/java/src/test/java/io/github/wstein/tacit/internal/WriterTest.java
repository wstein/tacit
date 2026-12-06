package io.github.wstein.tacit.internal;

import static org.junit.jupiter.api.Assertions.assertEquals;

import io.github.wstein.tacit.EncodeOptions;
import io.github.wstein.tacit.Schema;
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
}
