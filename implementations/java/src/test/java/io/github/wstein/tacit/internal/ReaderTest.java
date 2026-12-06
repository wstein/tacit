package io.github.wstein.tacit.internal;

import static org.junit.jupiter.api.Assertions.*;

import io.github.wstein.tacit.*;
import org.junit.jupiter.api.Test;

class ReaderTest {
  @Test
  void quotedNamesCanFollowPositionalValuesWithNestedCommas() {
    var schema =
        Schema.fromValue(
            Tacit.parseJson(
                """
        {"type":"object","properties":{"address":{"type":"object",
        "x-tacit-positional":["zip","city"],"properties":{"zip":{"type":"string"},
        "city":{"type":"string"},"geo  point":{"type":"array","items":{"type":"integer"}}}}}}
        """));
    var value = Tacit.decode("address 10115 \"Berlin = Mitte\" \"geo  point\"=[1, 2]\n", schema);
    assertEquals(
        "{\"address\":{\"zip\":\"10115\",\"city\":\"Berlin = Mitte\",\"geo  point\":[1,2]}}",
        Tacit.writeJson(value));
    assertEquals(value, Tacit.decode(Tacit.encode(value, schema), schema));
  }
}
