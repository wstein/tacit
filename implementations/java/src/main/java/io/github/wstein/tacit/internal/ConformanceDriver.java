package io.github.wstein.tacit.internal;

import static io.github.wstein.tacit.internal.FixtureOptions.asString;
import static io.github.wstein.tacit.internal.SchemaResolver.get;

import io.github.wstein.tacit.*;
import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;

/** JSON Lines bridge for running the cross-language corpus against Java. */
public final class ConformanceDriver {
  private ConformanceDriver() {}

  public static void main(String[] args) throws IOException {
    var input = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
    for (String line; (line = input.readLine()) != null; ) {
      System.out.println(Json.write(dispatch((Obj) Json.parse(line))));
    }
  }

  private static Obj dispatch(Obj request) {
    var result = new LinkedHashMap<String, Value>();
    try {
      if (get(request, "fixture") instanceof Obj fixture) {
        var options = new FixtureOptions(get(fixture, "options"));
        Schema schema = selectedSchema(get(fixture, "schema"), options);
        String input =
            asString(fixture.entries().getOrDefault("input", get(fixture, "text")), "input");
        Value value = Tacit.decode(input, schema);
        String encoded = Tacit.encode(value, schema, options.encode());
        result.put("value", value);
        result.put("text", new Str(encoded));
        result.put("roundtrip", Tacit.decode(encoded, schema));
      } else {
        var options = new FixtureOptions(get(request, "options"));
        Schema schema = selectedSchema(get(request, "schema"), options);
        if (request.entries().containsKey("text"))
          result.put("value", Tacit.decode(asString(get(request, "text"), "text"), schema));
        if (request.entries().containsKey("value"))
          result.put(
              "text", new Str(Tacit.encode(get(request, "value"), schema, options.encode())));
        if (request.entries().containsKey("recordSource")) {
          result.put(
              "record",
              Tacit.decode(asString(get(request, "recordSource"), "recordSource"), schema));
        }
      }
    } catch (TacitException error) {
      result.put("diagnostic", diagnostic(error));
    }
    return new Obj(result);
  }

  static Schema selectedSchema(Value value, FixtureOptions options) {
    if (value.equals(new Str("meta-light"))) value = Schema.metaLight().value();
    return Schema.fromValue(value, options.decode());
  }

  private static Obj diagnostic(TacitException error) {
    var result = new LinkedHashMap<String, Value>();
    result.put("kind", new Str(error.kind().name().toLowerCase(java.util.Locale.ROOT)));
    if (error.line() > 0) result.put("line", new Num(Integer.toString(error.line())));
    error.column().ifPresent(column -> result.put("column", new Num(Integer.toString(column))));
    error.schemaPointer().ifPresent(pointer -> result.put("schemaPointer", new Str(pointer)));
    result.put("detail", new Str(error.detail()));
    return new Obj(result);
  }
}
