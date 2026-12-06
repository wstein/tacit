package io.github.wstein.tacit.internal;

import static org.junit.jupiter.api.Assertions.*;

import io.github.wstein.tacit.*;
import java.util.Map;
import org.junit.jupiter.api.Test;

class UnicodeTest {
  @Test
  void jsonAndTacitRejectUnpairedSurrogateEscapes() {
    var schema = Schema.fromValue(Null.INSTANCE);
    for (String token :
        new String[] {"\"\\ud800\"", "\"\\udc00\"", "\"\\ud800a\"", "\"\\ud800\\ud800\""}) {
      assertThrows(IllegalArgumentException.class, () -> Tacit.parseJson(token), token);
      assertThrows(
          IllegalArgumentException.class, () -> Tacit.parseJson("{" + token + ":0}"), token);
      var error =
          assertThrows(
              TacitException.class, () -> Tacit.decode("a " + token + "\n", schema), token);
      assertEquals(TacitException.Kind.SYNTAX, error.kind());
      assertEquals(1, error.line());
    }
  }

  @Test
  void pairedSurrogatesRemainLossless() {
    var schema = Schema.fromValue(Null.INSTANCE);
    Value value = Tacit.parseJson("{\"\\ud83d\\ude00\":\"\\ud801\\udc00\"}");
    assertEquals("{\"😀\":\"𐐀\"}", Tacit.writeJson(value));
    assertEquals(value, Tacit.decode(Tacit.encode(value, schema), schema));
  }

  @Test
  void rawUnpairedSurrogatesCannotEnterTheValueModel() {
    String surrogate = String.valueOf(Character.MIN_HIGH_SURROGATE);
    var schema = Schema.fromValue(Null.INSTANCE);
    assertThrows(IllegalArgumentException.class, () -> new Str(surrogate));
    assertThrows(IllegalArgumentException.class, () -> new Obj(Map.of(surrogate, Null.INSTANCE)));
    assertThrows(
        IllegalArgumentException.class, () -> EncodeOptions.builder().schemaRef(surrogate).build());
    var error = assertThrows(TacitException.class, () -> Tacit.decode("a 😀" + surrogate, schema));
    assertEquals(TacitException.Kind.SYNTAX, error.kind());
    assertEquals(1, error.line());
    assertEquals(4, error.column().orElseThrow());
  }
}
