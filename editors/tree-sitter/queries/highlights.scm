[(comment) (inline_comment)] @comment
(schema_header ["$schema" "$schema:"] @keyword.directive)
(assignment key: (_) @property)
(quoted_key (string) @property)
(pair key: (_) @property)
(named_argument key: (_) @property)
(string) @string
["[" "]" "{" "}" "(" ")"] @punctuation.bracket
[(colon) (comma) "="] @punctuation.delimiter
