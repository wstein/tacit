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
    $._space, $._line_indent, $._indent, $._dedent, $.comment, $._blank, $._close_list, $._close_map, $._close_arguments, $._comment_indent, $._newline,
  ],
  rules: {
    document: $ => seq(repeat(choice($.comment, $._blank)),
      optional(seq(choice(alias($._header_line, $.line), $.line), repeat(choice($.line, $.comment, $._blank))))),
    _header_line: $ => seq($._line_indent, $.schema_header, optional($.inline_comment), $._newline),
    line: $ => seq($._line_indent, choice($.marked_line, $.content), optional($.inline_comment), $._newline,
      optional($.block)),
    block: $ => seq(choice($._indent, alias($._comment_indent, $._newline, $.comment)), repeat(choice($.line, $.comment, $._blank)), $._dedent),
    schema_header: $ => seq(choice("$schema", "$schema:"), / +/, choice($.string, $.word)),
    marked_line: $ => seq("-", optional(seq(/ +/, $.content))),
    content: $ => seq($._line_piece, repeat(seq(choice(/ +/, $._line_comma), $._line_piece))),
    _line_piece: $ => choice($.container, $.string, $.word, $.assignment, $.quoted_key, $.equals_word),
    quoted_key: $ => seq($.string, ":"),
    assignment: $ => seq(field("key", choice($.word, $.string)), "=", field("value", choice($.container, $.string, $.assignment_value, $.spaced_assignment_value))),
    assignment_value: () => token(/[^ \t\r\n"\[{(][^ \t\r\n]*/),
    spaced_assignment_value: $ => seq(/ +/, choice($.string, $.word)),
    word: () => token(/[^ \t\r\n"\[{(=#][^ \t\r\n=]*/),
    equals_word: () => token(/=[^ \t\r\n"\[{(]*/),
    _line_comma: () => token(/, +/),
    inline_comment: () => / +#[^\r\n]*/,
    container: $ => choice($.list, $.map, $.arguments),
    list: $ => choice(
      framed($, alias($._space_list, "["), spaced($, $._space_value), alias($._close_list, "]")),
      framed($, alias($._comma_list, "["), commaSeparated($._comma_value, $.comma), alias($._close_list, "]")),
    ),
    map: $ => choice(
      framed($, alias($._space_map, "{"), spaced($, $.pair), alias($._close_map, "}")),
      framed($, alias($._comma_map, "{"), commaSeparated(alias($._comma_pair, $.pair), $.comma), alias($._close_map, "}")),
    ),
    arguments: $ => choice(
      framed($, alias($._space_arguments, "("), optional(ordered($._space_value, $.named_argument, $._space)), alias($._close_arguments, ")")),
      framed($, alias($._comma_arguments, "("), ordered($._comma_value, alias($._comma_named, $.named_argument), $.comma), alias($._close_arguments, ")")),
    ),
    pair: $ => seq(field("key", $._key), $.colon, field("value", $._space_value)),
    _comma_pair: $ => seq(field("key", $._key), $.colon, field("value", $._comma_value)),
    named_argument: $ => seq(field("key", $._key), "=", field("value", $._space_value)),
    _comma_named: $ => seq(field("key", $._key), "=", field("value", $._comma_value)),
    _key: $ => choice($.string, $.bare),
    _space_value: $ => choice($.container, $.string, $.bare),
    _comma_value: $ => choice($.container, $.string, $.multiword),
    string: () => /"(?:[^"\\\u0000-\u001f\u007f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"/,
  },
});
