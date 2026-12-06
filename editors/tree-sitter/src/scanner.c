#include "tree_sitter/parser.h"
#include <stdlib.h>

enum Token {
  SPACE_LIST, COMMA_LIST, SPACE_MAP, COMMA_MAP, SPACE_ARGUMENTS, COMMA_ARGUMENTS,
  BARE, MULTIWORD, COLON, COMMA, SPACE, LINE_INDENT, INDENT, DEDENT, COMMENT, BLANK, CLOSE_LIST, CLOSE_MAP, CLOSE_ARGUMENTS, COMMENT_INDENT, NEWLINE,
};

enum { MAX_INDENTS = 128 };

typedef struct {
  uint16_t levels[MAX_INDENTS];
  unsigned depth;
  uint16_t physical_indent;
  uint16_t container_indents[MAX_INDENTS];
  int32_t closers[MAX_INDENTS];
  unsigned nesting;
} Scanner;

void *tree_sitter_tacit_external_scanner_create(void) { return calloc(1, sizeof(Scanner)); }
void tree_sitter_tacit_external_scanner_destroy(void *payload) { free(payload); }

unsigned tree_sitter_tacit_external_scanner_serialize(void *payload, char *buffer) {
  Scanner *scanner = payload;
  unsigned length = 0;
  buffer[length++] = scanner->depth;
  buffer[length++] = scanner->nesting;
  buffer[length++] = scanner->physical_indent & 255;
  buffer[length++] = scanner->physical_indent >> 8;
  for (unsigned i = 1; i <= scanner->depth; i++) {
    buffer[length++] = scanner->levels[i] & 255;
    buffer[length++] = scanner->levels[i] >> 8;
  }
  for (unsigned i = 0; i < scanner->nesting; i++) {
    buffer[length++] = scanner->container_indents[i] & 255;
    buffer[length++] = scanner->container_indents[i] >> 8;
    buffer[length++] = (char)scanner->closers[i];
  }
  return length;
}

static uint16_t read_indent(const char *buffer, unsigned *index) {
  uint16_t low = (uint8_t)buffer[(*index)++];
  return low | ((uint16_t)(uint8_t)buffer[(*index)++] << 8);
}

void tree_sitter_tacit_external_scanner_deserialize(void *payload, const char *buffer, unsigned length) {
  Scanner *scanner = payload;
  if (!length) {
    scanner->depth = scanner->nesting = scanner->physical_indent = 0;
    return;
  }
  unsigned index = 0;
  scanner->depth = (uint8_t)buffer[index++];
  scanner->nesting = (uint8_t)buffer[index++];
  scanner->physical_indent = read_indent(buffer, &index);
  for (unsigned i = 1; i <= scanner->depth; i++) {
    scanner->levels[i] = read_indent(buffer, &index);
  }
  for (unsigned i = 0; i < scanner->nesting; i++) {
    scanner->container_indents[i] = read_indent(buffer, &index);
    scanner->closers[i] = (uint8_t)buffer[index++];
  }
}

static void advance(TSLexer *lexer) { lexer->advance(lexer, false); }
static bool opens(int32_t c) { return c == '[' || c == '{' || c == '('; }
static bool closes(int32_t c) { return c == ']' || c == '}' || c == ')'; }
static bool forbidden(int32_t c) {
  return c <= 0x20 || c == 0x7f || c == '"' || c == '=' || opens(c) || closes(c) ||
    c == 0x85 || c == 0xa0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 || c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000;
}

static bool space(int32_t c) { return c == ' ' || c == '\n' || c == '\r'; }

static void skip_comment(TSLexer *lexer) {
  while (!lexer->eof(lexer) && lexer->lookahead != '\n' && lexer->lookahead != '\r')
    advance(lexer);
}

static bool layout(Scanner *scanner, TSLexer *lexer, const bool *valid) {
  unsigned depth = 0;
  lexer->mark_end(lexer);
  while (lexer->lookahead == ' ') { depth++; advance(lexer); }

  if (lexer->lookahead == '#' && (valid[COMMENT] || valid[COMMENT_INDENT])) {
    skip_comment(lexer);
    if (lexer->lookahead == '\r') advance(lexer);
    if (lexer->lookahead == '\n') advance(lexer);

    if (valid[COMMENT_INDENT]) {
      // Preserve the comment's own range unless the next content starts a block.
      // Keep the scanner at this line if no deeper content follows.
      unsigned next_depth = 0;
      lexer->mark_end(lexer);
      while (!lexer->eof(lexer)) {
        while (lexer->lookahead == ' ') { next_depth++; advance(lexer); }
        if (lexer->lookahead != '#' && !space(lexer->lookahead)) break;
        skip_comment(lexer);
        if (lexer->lookahead == '\r') advance(lexer);
        if (lexer->lookahead == '\n') advance(lexer);
        next_depth = 0;
      }
      if (!lexer->eof(lexer) && next_depth > scanner->levels[scanner->depth] &&
          next_depth <= UINT16_MAX && scanner->depth + 1 < MAX_INDENTS) {
        scanner->levels[++scanner->depth] = next_depth;
        lexer->result_symbol = COMMENT_INDENT;
        return true;
      }
    } else {
      lexer->mark_end(lexer);
    }
    lexer->result_symbol = COMMENT;
    return valid[COMMENT];
  }
  if (space(lexer->lookahead) && valid[BLANK]) {
    if (lexer->lookahead == '\r') advance(lexer);
    if (lexer->lookahead != '\n') return false;
    advance(lexer);
    lexer->mark_end(lexer);
    lexer->result_symbol = BLANK;
    return true;
  }
  if (lexer->eof(lexer)) depth = 0;
  uint16_t current = scanner->levels[scanner->depth];
  if (depth < current && valid[DEDENT]) {
    scanner->depth--;
    lexer->result_symbol = DEDENT;
    return true;
  }
  if (lexer->eof(lexer) || space(lexer->lookahead) || lexer->lookahead == '#') return false;
  if (depth > current && valid[INDENT] && scanner->depth + 1 < MAX_INDENTS && depth <= UINT16_MAX) {
    scanner->levels[++scanner->depth] = depth;
    lexer->result_symbol = INDENT;
    return true;
  }
  if (depth == current && valid[LINE_INDENT]) {
    lexer->mark_end(lexer);
    scanner->physical_indent = depth;
    lexer->result_symbol = LINE_INDENT;
    return true;
  }
  return false;
}

static bool skip_space(Scanner *scanner, TSLexer *lexer, uint16_t *indent, bool *hash_prefix, bool mark_hash) {
  unsigned depth = 0;
  *hash_prefix = false;
  bool newline = false;
  while (space(lexer->lookahead)) {
    if (lexer->lookahead == '\n') { newline = true; depth = 0; }
    else if (lexer->lookahead == ' ') depth++;
    advance(lexer);
    if (lexer->lookahead == '#') {
      if (newline) skip_comment(lexer);
      else {
        // A data hash must remain available to the next token after a separator.
        if (mark_hash) lexer->mark_end(lexer);
        advance(lexer);
        if (lexer->lookahead == ' ') skip_comment(lexer);
        else { *hash_prefix = true; break; }
      }
    }
  }
  if (!newline) return true;
  if (depth > UINT16_MAX) return false;
  if (scanner->nesting && !lexer->eof(lexer)) {
    unsigned level = scanner->nesting - 1;
    unsigned required = scanner->container_indents[level];
    if (lexer->lookahead != scanner->closers[level]) required++;
    if (depth < required) return false;
  }
  *indent = (uint16_t)depth;
  return true;
}

// The opener is the token. Look ahead without consuming the body.
static bool own_comma(TSLexer *lexer, int32_t opener) {
  unsigned depth = 0;
  bool quoted = false;
  int32_t previous = opener;
  bool line_start = false;
  while (!lexer->eof(lexer)) {
    int32_t c = lexer->lookahead;
    advance(lexer);
    if (quoted) {
      if (c == '\\' && !lexer->eof(lexer)) advance(lexer);
      else if (c == '"') quoted = false;
    } else if (c == '#' && (line_start || (previous == ' ' && lexer->lookahead == ' '))) skip_comment(lexer);
    else if (c == '"') quoted = true;
    else if (opens(c)) depth++;
    else if (closes(c)) {
      if (!depth) break;
      depth--;
    } else if (c == ',' && !depth && space(lexer->lookahead)) return true;
    line_start = c == '\n' || (line_start && c == ' ');
    previous = c;
  }
  return false;
}

bool tree_sitter_tacit_external_scanner_scan(void *payload, TSLexer *lexer, const bool *valid) {
  Scanner *scanner = payload;
  uint16_t indent = scanner->physical_indent;
  if ((lexer->get_column(lexer) == 0 || lexer->eof(lexer)) &&
      (valid[LINE_INDENT] || valid[INDENT] || valid[DEDENT] || valid[COMMENT] || valid[BLANK] || valid[COMMENT_INDENT]))
    return layout(scanner, lexer, valid);

  int32_t first = lexer->lookahead;
  bool hash_prefix = false;
  if (closes(first)) {
    enum Token closer = first == ']' ? CLOSE_LIST : first == '}' ? CLOSE_MAP : CLOSE_ARGUMENTS;
    if (!valid[closer] || !scanner->nesting || scanner->closers[scanner->nesting - 1] != first) return false;
    scanner->nesting--;
    advance(lexer);
    lexer->mark_end(lexer);
    lexer->result_symbol = closer;
    return true;
  }
  if (opens(first)) {
    enum Token mode = first == '[' ? SPACE_LIST : first == '{' ? SPACE_MAP : SPACE_ARGUMENTS;
    if (!valid[mode] && !valid[mode + 1]) return false;
    advance(lexer);
    lexer->mark_end(lexer);
    mode += own_comma(lexer, first);
    if (!valid[mode] || scanner->nesting == MAX_INDENTS) return false;
    scanner->container_indents[scanner->nesting] = indent;
    scanner->closers[scanner->nesting++] = first == '[' ? ']' : first == '{' ? '}' : ')';
    lexer->result_symbol = mode;
    return true;
  }

  if (valid[NEWLINE] && (space(first) || lexer->eof(lexer))) {
    while (lexer->lookahead == ' ') advance(lexer);
    if (lexer->lookahead == '\r') advance(lexer);
    if (lexer->lookahead == '\n') advance(lexer);
    else if (!lexer->eof(lexer)) return false;
    lexer->mark_end(lexer);
    lexer->result_symbol = NEWLINE;
    return true;
  }

  if (space(first) && (valid[COLON] || valid[COMMA] || valid[SPACE])) {
    if (!skip_space(scanner, lexer, &indent, &hash_prefix, true)) return false;
    if (!hash_prefix) lexer->mark_end(lexer);
    int32_t c = hash_prefix ? '#' : lexer->lookahead;
    if ((c != ':' || !valid[COLON]) && (c != ',' || !valid[COMMA])) {
      if (valid[SPACE]) scanner->physical_indent = indent;
      lexer->result_symbol = SPACE;
      return valid[SPACE];
    }
    advance(lexer);
    if (!space(lexer->lookahead)) {
      if (valid[SPACE]) scanner->physical_indent = indent;
      lexer->result_symbol = SPACE;
      return valid[SPACE];
    }
    if (!skip_space(scanner, lexer, &indent, &hash_prefix, true)) return false;
    scanner->physical_indent = indent;
    if (!hash_prefix) lexer->mark_end(lexer);
    lexer->result_symbol = c == ':' ? COLON : COMMA;
    return true;
  }

  uint16_t marked_indent = indent;
  bool read = false;
  bool interior_space = false;
  while (!forbidden(lexer->lookahead)) {
    int32_t c = lexer->lookahead;
    advance(lexer);
    if ((c == ':' || c == ',') &&
        (space(lexer->lookahead) || closes(lexer->lookahead) || lexer->eof(lexer))) {
      if (!read) {
        enum Token separator = c == ':' ? COLON : COMMA;
        if (!valid[separator] || !space(lexer->lookahead)) return false;
        if (!skip_space(scanner, lexer, &indent, &hash_prefix, true)) return false;
        scanner->physical_indent = indent;
        if (!hash_prefix) lexer->mark_end(lexer);
        lexer->result_symbol = separator;
        return true;
      }
      break;
    }
    read = true;
    marked_indent = indent;
    lexer->mark_end(lexer);
    if (space(lexer->lookahead) && valid[MULTIWORD]) {
      if (!skip_space(scanner, lexer, &indent, &hash_prefix, false)) break;
      if (hash_prefix) {
        interior_space = true;
        marked_indent = indent;
        lexer->mark_end(lexer);
      } else if (!forbidden(lexer->lookahead)) interior_space = true;
    }
  }

  if (!read) return false;
  if (valid[BARE] && (!valid[MULTIWORD] || (!interior_space &&
      (lexer->lookahead == '=' || lexer->lookahead == ':')))) {
    scanner->physical_indent = marked_indent;
    lexer->result_symbol = BARE;
    return true;
  }
  if (!valid[MULTIWORD]) return false;
  scanner->physical_indent = marked_indent;
  lexer->result_symbol = MULTIWORD;
  return true;
}
