# frozen_string_literal: true

module Tacit
  # Parse candidate forms without resolving a schema or converting values.
  # The writer uses the same token rules when selecting unambiguous forms.
  module Parser
    LIST_TOKEN_SEPARATOR = / |#{GeneratedSyntax::CONTROLS.source}/.freeze
    private_constant :LIST_TOKEN_SEPARATOR

    # Type names never contain "#", "/" or ":", so such a word is a reference.
    def schema_ref_word?(word)
      !word.start_with?('"', "[", "{", "(") && word.match?(%r{[#/:]})
    end

    def simple_list_word?(text)
      !text.empty? && !text.start_with?('"', "[", "{", "(") && !LIST_TOKEN_SEPARATOR.match?(text)
    end

    def edge_whitespace?(text)
      text.match?(/\A#{PROTECTED_WHITESPACE}|#{PROTECTED_WHITESPACE}\z/)
    end

    def comma_list_word?(text)
      !edge_whitespace?(text) && !text.start_with?(",") && !text.end_with?(",") &&
        !text.include?(", ") && !text.include?('"') && simple_list_word?(text.delete(" "))
    end

    def simple_map_key?(text)
      simple_list_word?(text) && !PROTECTED_WHITESPACE.match?(text) && !text.start_with?("#") &&
        text != "-" && !(text.length > 1 && text.end_with?(":"))
    end

    def bare_assignment_key?(text)
      simple_map_key?(text) && !text.include?("=")
    end

    def bare_map_key(text)
      text.length > 1 ? text.delete_suffix(":") : text
    end

    def assignment_pairs(text, minimum, line: nil, diagnose_first: false)
      return unless text.include?("=")
      pairs = []
      until text.empty?
        diagnose = line && (diagnose_first || !pairs.empty?)
        if text.start_with?('"')
          match = /\A#{JSON_STRING_TOKEN}/.match(text)
          return unless match
          separator = match.end(0)
          if text[separator] != "="
            if diagnose && text[separator..].match?(/\A +=/)
              raise Error, "line #{line}: #{Bracketed::SPACED_EQUALS_HINT}"
            end
            return
          end
          key = Tacit.parse_json_string(match[0])
        else
          separator = text.index("=")
          return unless separator
          key = text[0...separator]
          unless bare_assignment_key?(key)
            trimmed = key.sub(/ +\z/, "")
            if diagnose && trimmed != key && bare_assignment_key?(trimmed)
              raise Error, "line #{line}: #{Bracketed::SPACED_EQUALS_HINT}"
            end
            return
          end
        end
        rest = text[(separator + 1)..]
        if diagnose && rest.start_with?(" ")
          raise Error, "line #{line}: #{Bracketed::SPACED_EQUALS_HINT}"
        end
        if rest.start_with?('"')
          match = /\A#{JSON_STRING_TOKEN}(?= |\z)/.match(rest)
          return unless match
          token = match[0]
          text = rest[token.length..].sub(/\A +/, "")
        elsif rest.start_with?("[", "{", "(")
          boundary = Bracketed.boundary(rest) || Tacit.json_container_at(rest)&.[](1)
          return unless boundary && (boundary == rest.length || rest[boundary] == " ")
          token = rest[0...boundary]
          text = rest[boundary..].sub(/\A +/, "")
        else
          token, _, text = rest.partition(" ")
          return unless simple_list_word?(token)
          text = text.sub(/\A +/, "")
        end
        pairs << [key, token]
      end
      pairs if pairs.length >= minimum
    rescue JSON::ParserError
      nil
    end

    def marker?(text) = text == "-" || text.start_with?("- ")

    private

    def split_key(l)
      text = l.text
      if text.start_with?('"')
        len = json_string_length(text, l)
        key = Tacit.parse_json_string(text[0, len])
        rest = text[len..]
        rest = rest[1..] if rest.start_with?(":") # optional colon: "a b": x
      else
        key, sep, rest = text.partition(" ")
        rest = sep.empty? ? "" : " " + rest
        raise Error, "line #{l.no}: #{Bracketed::SPACED_EQUALS_HINT}" if key.end_with?("=") && rest.start_with?(" ")
        raise Error, "line #{l.no}: quote object keys containing =" if key.include?("=")
        key = key[0...-1] if key.length > 1 && key.end_with?(":") # optional colon: name: x
      end
      raise Error, "line #{l.no}: #{Bracketed::SPACED_EQUALS_HINT}" if rest.match?(/\A(?: +=|= +)/)
      raise Error, "line #{l.no}: expected space after key" unless rest.empty? || rest.start_with?(" ")
      [key, rest.empty? ? nil : rest.sub(/\A +/, "")]
    rescue JSON::ParserError => error
      raise Error, "line #{l.no}: invalid quoted key: #{error.message}"
    end

    # Positional values first, then key=value pairs, as with named arguments.
    # Returns [words, pairs]; nil if the text holds an unquoted word that is
    # neither a plain token nor part of a well-formed assignment tail.
    def positional_split(text, line, allow_commas: false)
      if allow_commas
        comma = comma_separated_tokens(text, line, positional: true)
        return [comma, [], true] if comma
      end
      words = []
      until text.empty?
        if (pairs = assignment_pairs(text, 1))
          return [words, pairs]
        end
        if text.start_with?('"')
          length = json_string_length(text, line)
          word = text[0, length]
          raise Error, "line #{line.no}: invalid quoted positional value" unless QUOTED_JSON_STRING.match?(word)
          raise Error, "line #{line.no}: expected space after quoted value" if length < text.length && text[length] != " "
        else
          length = text.index(" ") || text.length
          word = text[0, length]
          return unless simple_list_word?(word)
          if word.include?("=")
            raise Error, "line #{line.no}: positional value after a named value, or quote #{word.inspect}"
          end
        end
        words << word
        text = text[length..].sub(/\A +/, "")
      end
      [words, []]
    end

    def comma_separated_tokens(text, line, positional: false)
      kind = positional ? "positional" : "list"
      separator = positional ? /(?<![^ =])#{JSON_STRING_TOKEN}|(?<![^ =])[\[{(]|, / : /(?<![^ ])#{JSON_STRING_TOKEN}|, /
      words = []
      start = 0
      container_end = 0
      text.scan(separator) do
        match = Regexp.last_match
        next if match.begin(0) < container_end
        unless match[0] == ", "
          if positional && match[0].length == 1
            container_end = Bracketed.boundary(text, match.begin(0)) || match.end(0)
          end
          next
        end
        words << text[start...match.begin(0)]
        start = match.end(0)
        raise Error, "line #{line.no}: use one space after a #{kind} comma" if text[start] == " "
      end
      unless words.empty?
        words << text[start..]
        unless words.all? { |word| QUOTED_JSON_STRING.match?(word) || (comma_list_word?(word) && (!positional || !word.include?("="))) }
          item = positional ? "positional value" : "list item"
          raise Error, "line #{line.no}: invalid comma-separated #{item}"
        end
        return words
      end
      nil
    end

    def inline_list_tokens(text, line)
      comma = comma_separated_tokens(text, line)
      return comma if comma
      tokens = simple_list_tokens(text, line, reject_bracketed: true)
      if tokens&.any? { |word| word.start_with?(",") || word.end_with?(",") }
        raise Error, "line #{line.no}: leading or trailing comma in inline list item"
      end
      tokens
    end

    def simple_list_tokens(text, line, allow_bracketed_containers: false, reject_bracketed: false)
      words = []
      until text.empty?
        if text.start_with?('"')
          length = json_string_length(text, line)
          if length < text.length && text[length] != " "
            raise Error, "line #{line.no}: expected space after quoted list item"
          end
        elsif allow_bracketed_containers && text.start_with?("[", "{", "(")
          length = Bracketed.boundary(text) || Tacit.json_container_at(text)&.[](1)
          return unless length && (length == text.length || text[length] == " ")
        else
          length = text.index(" ") || text.length
          word = text[0, length]
          if reject_bracketed && word.start_with?("[", "{", "(")
            raise Error, "line #{line.no}: invalid bare inline list item"
          end
          return unless simple_list_word?(word)
        end
        words << text[0, length]
        text = text[length..].sub(/\A +/, "")
      end
      words
    end

    def table_header?(l)
      !l.text.start_with?('"') && l.text.match?(/\A[^#{PROTECTED_WHITESPACE.source[1...-1]}=]+ {2,}[^#{PROTECTED_WHITESPACE.source[1...-1]}]/u)
    end

    def table_keys(line)
      cells(line).map do |key|
        if key.start_with?('"')
          Tacit.parse_json_string(key)
        elsif key.include?("=")
          raise Error, "line #{line.no}: quote object keys containing ="
        else
          key
        end
      end
    rescue JSON::ParserError
      raise Error, "line #{line.no}: invalid quoted table key"
    end

    def cells(l)
      text = l.text
      out = []
      until text.empty?
        if text.start_with?('"')
          len = json_string_length(text, l)
          out << text[0, len]
          text = text[len..]
          raise Error, "line #{l.no}: need 2 spaces between cells" unless text.empty? || text.start_with?("  ")
        else
          boundary = Bracketed.boundary(text) || Tacit.json_container_at(text)&.[](1)
          idx = if boundary && (boundary == text.length || text[boundary, 2] == "  ")
                  boundary
                else
                  text.index(/ {2,}/) || text.length
                end
          out << text[0, idx]
          text = text[idx..]
        end
        text = text.sub(/\A +/, "")
      end
      out
    end

    def json_string_length(text, l)
      i = 1
      while i < text.length
        case text[i]
        when "\\" then i += 2
        when '"' then return i + 1
        else i += 1
        end
      end
      raise Error, "line #{l.no}: unterminated string"
    end
  end
end
