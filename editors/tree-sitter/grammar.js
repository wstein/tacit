// Explicit containers from the Draft 0.10 PEG. The scanner distinguishes
// separator punctuation from literal punctuation and selects each level's mode.
const spaced = ($, entry) => optional(seq(entry, repeat(seq($._space, entry))));
const commaSeparated = (entry, separator) => seq(entry, repeat(seq(separator, entry)));
const framed = ($, opener, body, closer) => seq(opener, optional($._space), body, optional($._space), closer);

const ordered = (position, named, separator) => choice(
  commaSeparated(named, separator),
  seq(commaSeparated(position, separator), optional(seq(separator, commaSeparated(named, separator)))),
);

module.exports = grammar({
  name: "tacit",
  extras: () => [],
  externals: $ => [
    $._space_list, $._comma_list, $._space_map, $._comma_map,
    $._space_arguments, $._comma_arguments,
    $.bare, $.multiword, $.colon, $.comma,
  ],
  rules: {
    explicit_value: $ => seq($.container, optional(/\r?\n/)),
    container: $ => choice($.list, $.map, $.arguments),
    list: $ => choice(
      framed($, alias($._space_list, "["), spaced($, $._space_value), "]"),
      framed($, alias($._comma_list, "["), commaSeparated($._comma_value, $.comma), "]"),
    ),
    map: $ => choice(
      framed($, alias($._space_map, "{"), spaced($, $.pair), "}"),
      framed($, alias($._comma_map, "{"), commaSeparated(alias($._comma_pair, $.pair), $.comma), "}"),
    ),
    arguments: $ => choice(
      framed($, alias($._space_arguments, "("), optional(ordered($._space_value, $.named_argument, $._space)), ")"),
      framed($, alias($._comma_arguments, "("), ordered($._comma_value, alias($._comma_named, $.named_argument), $.comma), ")"),
    ),
    pair: $ => seq(field("key", $._key), $.colon, field("value", $._space_value)),
    _comma_pair: $ => seq(field("key", $._key), $.colon, field("value", $._comma_value)),
    named_argument: $ => seq(field("key", $._key), "=", field("value", $._space_value)),
    _comma_named: $ => seq(field("key", $._key), "=", field("value", $._comma_value)),
    _key: $ => choice($.string, $.bare),
    _space_value: $ => choice($.container, $.string, $.bare),
    _comma_value: $ => choice($.container, $.string, $.multiword),
    _space: () => / +/,
    string: () => /"(?:[^"\\\u0000-\u001f\u007f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"/,
  },
});
