#include "tree_sitter/parser.h"

enum Token {
  SPACE_LIST, COMMA_LIST, SPACE_MAP, COMMA_MAP, SPACE_ARGUMENTS, COMMA_ARGUMENTS,
  BARE, MULTIWORD, COLON, COMMA,
};

void *tree_sitter_tacit_external_scanner_create(void) { return NULL; }
void tree_sitter_tacit_external_scanner_destroy(void *payload) { (void)payload; }
unsigned tree_sitter_tacit_external_scanner_serialize(void *payload, char *buffer) {
  (void)payload; (void)buffer; return 0;
}
void tree_sitter_tacit_external_scanner_deserialize(void *payload, const char *buffer, unsigned length) {
  (void)payload; (void)buffer; (void)length;
}

static void advance(TSLexer *lexer) { lexer->advance(lexer, false); }
static bool opens(int32_t c) { return c == '[' || c == '{' || c == '('; }
static bool closes(int32_t c) { return c == ']' || c == '}' || c == ')'; }
static bool forbidden(int32_t c) {
  return c <= 0x20 || c == 0x7f || c == '"' || c == '=' || opens(c) || closes(c) ||
    c == 0x85 || c == 0xa0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 || c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000;
}

// The opener is the token. Look ahead without consuming the body.
static bool own_comma(TSLexer *lexer) {
  unsigned depth = 0;
  bool quoted = false;
  while (!lexer->eof(lexer) && lexer->lookahead != '\n' && lexer->lookahead != '\r') {
    int32_t c = lexer->lookahead;
    advance(lexer);
    if (quoted) {
      if (c == '\\' && !lexer->eof(lexer)) advance(lexer);
      else if (c == '"') quoted = false;
    } else if (c == '"') quoted = true;
    else if (opens(c)) depth++;
    else if (closes(c)) {
      if (!depth) break;
      depth--;
    } else if (c == ',' && !depth && lexer->lookahead == ' ') return true;
  }
  return false;
}

bool tree_sitter_tacit_external_scanner_scan(void *payload, TSLexer *lexer, const bool *valid) {
  (void)payload;
  int32_t first = lexer->lookahead;
  if (opens(first)) {
    enum Token mode = first == '[' ? SPACE_LIST : first == '{' ? SPACE_MAP : SPACE_ARGUMENTS;
    if (!valid[mode] && !valid[mode + 1]) return false;
    advance(lexer);
    lexer->mark_end(lexer);
    mode += own_comma(lexer);
    if (!valid[mode]) return false;
    lexer->result_symbol = mode;
    return true;
  }

  if (first == ' ' && (valid[COLON] || valid[COMMA])) {
    do { advance(lexer); } while (lexer->lookahead == ' ');
    int32_t c = lexer->lookahead;
    if ((c != ':' || !valid[COLON]) && (c != ',' || !valid[COMMA])) return false;
    advance(lexer);
    if (lexer->lookahead != ' ') return false;
    do { advance(lexer); } while (lexer->lookahead == ' ');
    lexer->mark_end(lexer);
    lexer->result_symbol = c == ':' ? COLON : COMMA;
    return true;
  }

  bool read = false;
  bool interior_space = false;
  while (!forbidden(lexer->lookahead)) {
    int32_t c = lexer->lookahead;
    advance(lexer);
    if ((c == ':' || c == ',') &&
        (lexer->lookahead == ' ' || closes(lexer->lookahead) || lexer->eof(lexer))) {
      if (!read) {
        enum Token separator = c == ':' ? COLON : COMMA;
        if (!valid[separator] || lexer->lookahead != ' ') return false;
        while (lexer->lookahead == ' ') advance(lexer);
        lexer->mark_end(lexer);
        lexer->result_symbol = separator;
        return true;
      }
      break;
    }
    read = true;
    lexer->mark_end(lexer);
    if (lexer->lookahead == ' ' && valid[MULTIWORD]) {
      do { advance(lexer); } while (lexer->lookahead == ' ');
      if (!forbidden(lexer->lookahead)) interior_space = true;
    }
  }

  if (!read) return false;
  if (valid[BARE] && (!valid[MULTIWORD] || (!interior_space &&
      (lexer->lookahead == '=' || lexer->lookahead == ':')))) {
    lexer->result_symbol = BARE;
    return true;
  }
  if (!valid[MULTIWORD]) return false;
  lexer->result_symbol = MULTIWORD;
  return true;
}
