# frozen_string_literal: true

module Tacit
  class PatternProperties
    class Invalid < StandardError; end
    class Unsupported < StandardError; end

    SPACE = "\\u{9}-\\u{d}\\u{20}\\u{a0}\\u{1680}\\u{2000}-\\u{200a}\\u{2028}\\u{2029}\\u{202f}\\u{205f}\\u{3000}\\u{feff}"
    WORD = "a-zA-Z0-9_"
    SETS = { "d" => "0-9", "w" => WORD, "s" => SPACE }.freeze
    BOUNDARY = "(?:(?<![#{WORD}])(?=[#{WORD}])|(?<=[#{WORD}])(?![#{WORD}]))"
    ANY = "[\\s\\S]"

    def self.compile(pattern, pointer)
      new(pattern).compile
    rescue Invalid, RegexpError
      raise SchemaError.new(pointer, "invalid patternProperties expression #{pattern.inspect}")
    rescue Unsupported
      raise SchemaError.new(pointer, "unsupported patternProperties expression #{pattern.inspect}")
    end

    def initialize(pattern)
      raise Unsupported if pattern.length > 4096

      @chars = pattern.chars
      @index = 0
    end

    def compile
      translated = expression(0)
      raise Invalid if peek

      Regexp.new(translated)
    end

    private

    def peek = @chars[@index]

    def take
      char = peek
      @index += 1 if char
      char
    end

    def expression(depth)
      raise Unsupported if depth > 64

      output = +""
      while peek && peek != ")"
        if peek == "|"
          output << take
          next
        end
        atom, assertion = atom(depth)
        suffix = quantifier
        raise Invalid if assertion && !suffix.empty?

        output << atom << suffix
      end
      output
    end

    def atom(depth)
      case char = take
      when "^" then ["\\A", true]
      when "$" then ["\\z", true]
      when "." then '[^\r\n\u{2028}\u{2029}]'
      when "[" then character_class
      when "(" then group(depth)
      when "\\"
        return [BOUNDARY, true] if peek == "b" && take
        return ["(?!#{BOUNDARY})", true] if peek == "B" && take

        escaped(false).first
      when "*", "+", "?", "{", "}", "]" then raise Invalid
      else scalar(char.ord)
      end
    end

    def group(depth)
      if peek == "?"
        take
        raise Unsupported unless take == ":"
      end
      body = expression(depth + 1)
      raise Invalid unless take == ")"

      "(?:#{body})"
    end

    def quantifier
      suffix = case peek
               when "*", "+", "?" then take
               when "{"
                 take
                 lower = digits
                 raise Invalid if lower.empty?

                 upper = peek == "," && take ? digits : nil
                 raise Invalid unless take == "}"
                 raise Invalid if upper && !upper.empty? && upper.to_i < lower.to_i
                 raise Unsupported if lower.to_i > 65535 || upper.to_i > 65535

                 upper ? "{#{lower},#{upper}}" : "{#{lower}}"
               else return ""
               end
      # Laziness never changes whether the expression matches a key.
      take if peek == "?"
      suffix
    end

    def digits
      result = +""
      result << take while peek&.match?(/[0-9]/)
      result
    end

    def character_class
      negate = peek == "^" && take
      members = []
      until peek == "]"
        first, low = class_member
        if peek == "-" && @chars[@index + 1] != "]"
          take
          last, high = class_member
          raise Invalid unless low && high && low <= high

          members << "[#{first}-#{last}]"
        else
          members << first
        end
      end
      take
      return negate ? ANY : "(?!)" if members.empty?

      alternatives = "(?:#{members.join('|')})"
      negate ? "(?:(?!#{alternatives})#{ANY})" : alternatives
    end

    def class_member
      char = take
      raise Invalid unless char
      return escaped(true) if char == "\\"

      [scalar(char.ord), char.ord]
    end

    def escaped(in_class)
      char = take
      raise Invalid unless char
      if (set = SETS[char.downcase])
        return ["[#{'^' if char != char.downcase}#{set}]", nil]
      end
      raise Unsupported if char.match?(/[1-9pkP]/)

      point = case char
              when "b"
                raise Invalid unless in_class
                8
              when "t" then 9
              when "n" then 10
              when "v" then 11
              when "f" then 12
              when "r" then 13
              when "0"
                raise Invalid if peek&.match?(/[0-9]/)
                0
              when "c"
                letter = take
                raise Invalid unless letter&.match?(/[A-Za-z]/)
                letter.ord % 32
              when "x" then hex(2)
              when "u"
                if peek == "{"
                  take
                  digits = +""
                  digits << take while peek&.match?(/[0-9a-fA-F]/)
                  raise Invalid if digits.empty? || take != "}"
                  digits.to_i(16)
                else
                  hex(4)
                end
              else
                raise Invalid unless '^$\\.*+?()[]{}|/'.include?(char) || (in_class && char == "-")
                char.ord
              end
      [scalar(point), point]
    end

    def hex(count)
      digits = count.times.map { take }
      raise Invalid unless digits.all? { |char| char&.match?(/[0-9a-fA-F]/) }

      digits.join.to_i(16)
    end

    def scalar(point)
      raise Invalid if point > 0x10ffff
      raise Unsupported if point.between?(0xd800, 0xdfff)

      "\\u{#{point.to_s(16)}}"
    end
  end

  private_constant :PatternProperties
end
