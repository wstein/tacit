package io.github.wstein.tacit.internal;

import io.github.wstein.tacit.Arr;
import io.github.wstein.tacit.Num;
import io.github.wstein.tacit.Str;
import io.github.wstein.tacit.Value;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;

/** Conformance bridge for measuring all Unicode scalars and an array of sequences. */
public final class DisplayWidthDriver {
  private DisplayWidthDriver() {}

  public static void main(String[] args) throws IOException {
    byte[] widths = new byte[0x110000 - 0x800];
    int index = 0;
    for (int point = 0; point <= 0x10FFFF; point++) {
      if (point < 0xD800 || point > 0xDFFF) widths[index++] = (byte) DisplayWidth.scalar(point);
    }
    System.out.write(widths);
    Arr sequences = (Arr) Json.parse(new String(System.in.readAllBytes(), StandardCharsets.UTF_8));
    var result = new ArrayList<Value>();
    for (Value value : sequences.values()) {
      result.add(new Num(Integer.toString(DisplayWidth.measure(((Str) value).value()))));
    }
    System.out.write((Json.write(new Arr(result)) + "\n").getBytes(StandardCharsets.UTF_8));
  }
}
