# frozen_string_literal: true

module Tacit
  class Bracketed
    WORD = /[^[:space:]"\[\]{},:=\x00-\x1f\x7f]+/
    TOKEN = /\G(?: +|#{JSON_STRING_TOKEN}|[\[\]{}=]|#{WORD})/

    def self.dump(value, separator = "equals")
      case value
      when Array
        "[" + value.map { |item| dump(item, separator) }.join(" ") + "]"
      when Hash
        glue = separator == "space" ? " " : "="
        entries = value.map do |key, child|
          name = key.match?(/\A#{WORD}\z/) ? key : JSON.generate(key)
          name + glue + dump(child, separator)
        end
        "{" + entries.join(" ") + "}"
      when String
        value.match?(/\A#{WORD}\z/) && !value.match?(NUM) && !value.match?(/\A-?0[0-9]/) &&
          !%w[true false null].include?(value) ? value : JSON.generate(value)
      else
        JSON.generate(value)
      end
    end

    def initialize(text, line, exact_numbers: false)
      @text = text
      @line = line
      @offset = 0
      @exact_numbers = exact_numbers
    end

    def parse
      advance
      result = value
      invalid if @token
      result
    rescue JSON::ParserError
      invalid
    end

    private

    # Recognize only simple flow mappings, without interpreting general YAML.
    def flow_rewrite
      return unless @text.start_with?("{")

      tokens = @text.scan(/: +| +|[\[\]{},]|[A-Za-z][A-Za-z0-9_-]*|(?:0|[1-9][0-9]*)/)
      return unless tokens.join == @text && tokens.any? { |token| token.start_with?(":") }

      parts = tokens.reject { |token| token.start_with?(" ") }.reverse
      result = flow_value(parts, 0)
      result if parts.empty?
    end

    FLOW_AMBIGUOUS = /\A(?:true|false|null|yes|no|on|off|y|n)\z/i

    def flow_value(parts, depth)
      token = parts.pop
      return unless token && depth <= 32

      unless ["{", "["].include?(token)
        return token if token.match?(/\A(?:true|false|null|0|[1-9][0-9]*)\z/)
        return token if token.match?(/\A[A-Za-z]/) && !token.match?(FLOW_AMBIGUOUS)

        return
      end
      map = token == "{"
      closing = map ? "}" : "]"
      return token + parts.pop if parts.last == closing

      entries = []
      keys = {}
      loop do
        key = ""
        if map
          name = parts.pop
          return unless name&.match?(/\A[A-Za-z]/) && !name.match?(FLOW_AMBIGUOUS) &&
                        parts.pop&.start_with?(":") && !keys.key?(name)

          key = name + "="
          keys[name] = true
        end
        child = flow_value(parts, depth + 1)
        return unless child

        entries << key + child
        separator = parts.pop
        return token + entries.join(" ") + closing if separator == closing
        return unless separator == ","
      end
    end

    def invalid(hint = nil)
      rewrite = flow_rewrite if hint
      suggestion = "; use #{rewrite}" if rewrite
      raise Error, "line #{@line}: invalid bracketed Tacit at offset #{@offset} of the bracketed value#{": #{hint}" if hint}#{suggestion}"
    end

    def advance(container = nil)
      @token_start = @offset
      match = TOKEN.match(@text, @offset)
      if !match && @offset < @text.length
        case @text[@offset]
        when "," then invalid("separate entries with spaces")
        when ":"
          hint = if container == :list
                   "Quote values containing a colon, such as URLs"
                 else
                   "separate map keys and values with = or a space. Quote keys and values containing a colon"
                 end
          invalid(hint)
        else invalid
        end
      end
      @token = match&.[](0)
      @offset = match.end(0) if match
    end

    def space(container)
      return false unless @token&.start_with?(" ")
      advance(container)
      true
    end

    def word(container)
      token = @token
      invalid unless token && (token.start_with?('"') || token.match?(/\A#{WORD}\z/))
      advance(container)
      token
    end

    def value(parent = nil)
      if (@token == "[" || @token == "{") &&
         (json = Tacit.json_container_at(@text, @token_start, exact_numbers: @exact_numbers))
        result, @offset = json
        advance(parent)
        return result
      end
      case @token
      when "[" then list(parent)
      when "{" then map(parent)
      else
        token = word(parent)
        return JsonNumber.from_token(token) if @exact_numbers && token.match?(NUM)

        token.start_with?('"') || token.match?(NUM) || %w[true false null].include?(token) ? JSON.parse(token) : token
      end
    end

    def list(parent)
      advance(:list)
      space(:list)
      items = []
      until @token == "]"
        items << value(:list)
        invalid unless space(:list) || @token == "]"
      end
      advance(parent)
      items
    end

    def map(parent)
      advance(:map)
      space(:map)
      entries = {}
      style = nil
      until @token == "}"
        token = word(:map)
        key = token.start_with?('"') ? JSON.parse(token) : token
        separator = @token == "=" ? :equals : :space
        invalid if (style && style != separator) || entries.key?(key)
        style = separator
        if separator == :equals
          advance(:map)
        else
          invalid unless space(:map)
        end
        entries[key] = value(:map)
        invalid unless space(:map) || @token == "}"
      end
      advance(parent)
      entries
    end
  end
end
