# frozen_string_literal: true

require "strscan"

module Tacit
  class JsonNumber < Numeric
    MAX_RATIONAL_SCALE = 100_000
    private_constant :MAX_RATIONAL_SCALE

    attr_reader :source

    def initialize(source)
      raise ArgumentError, "invalid JSON number" unless NUM.match?(source)

      @source = source.dup.freeze
      freeze
    end

    def self.from_token(token)
      token == "-0" || token.match?(/[.eE]/) ? new(token) : Integer(token, 10)
    end

    def integral?
      mantissa, exponent = source.downcase.split("e", 2)
      fraction = mantissa.split(".", 2)[1] || ""
      digits = mantissa.delete("-.")
      return true unless digits.match?(/[1-9]/)

      trailing_zeros = digits[/0*\z/].length
      (exponent || "0").to_i >= fraction.length - trailing_zeros
    end

    def ==(other)
      other.instance_of?(self.class) && source == other.source
    end
    alias eql? ==

    def hash = [self.class, source].hash
    def to_s = source
    def inspect = "#<#{self.class} #{source}>"
    def to_json(*) = source

    def zero?
      !source.split(/[eE]/, 2).first.match?(/[1-9]/)
    end

    def to_r
      return Rational(0) if zero?

      mantissa, exponent = source.split(/[eE]/, 2)
      whole, fraction = mantissa.split(".", 2)
      fraction ||= ""
      scale = (exponent || "0").to_i - fraction.length
      if scale.abs > MAX_RATIONAL_SCALE
        raise RangeError, "JSON number needs more than #{MAX_RATIONAL_SCALE} decimal places to materialize as a Rational"
      end

      coefficient = Integer(whole + fraction, 10)
      scale >= 0 ? Rational(coefficient * 10**scale) : Rational(coefficient, 10**-scale)
    end

    def to_i = to_r.to_i
    def to_f = Float(source)

    def <=>(other)
      return nil unless other.is_a?(Numeric)

      to_r <=> numeric_operand(other)
    end

    def coerce(other)
      raise TypeError, "cannot coerce #{other.class} into #{self.class}" unless other.is_a?(Numeric)

      [numeric_operand(other), to_r]
    end

    def +(other) = to_r + numeric_operand(other)
    def -(other) = to_r - numeric_operand(other)
    def *(other) = to_r * numeric_operand(other)
    def /(other) = to_r / numeric_operand(other)
    def %(other) = to_r % numeric_operand(other)
    def **(other) = to_r**numeric_operand(other)
    def -@ = -to_r

    private

    def numeric_operand(other)
      other.is_a?(Numeric) && other.real? && other.finite? ? other.to_r : other
    end
  end

  # Preserve numeric tokens while leaving string unescaping to Ruby's JSON codec.
  class ExactJson
    NUMBER = /-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/

    def initialize(source, exact_numbers: true)
      @scanner = StringScanner.new(source)
      @exact_numbers = exact_numbers
    end

    def parse
      result = value(0)
      whitespace
      invalid unless @scanner.eos?
      result
    end

    def parse_prefix
      result = value(0)
      [result, @scanner.string.byteslice(0, @scanner.pos).length]
    end

    private

    def invalid
      raise JSON::ParserError, "invalid JSON at byte #{@scanner.pos}"
    end

    def whitespace
      @scanner.skip(/[ \t\r\n]*/)
    end

    def consume(token)
      whitespace
      @scanner.scan(token)
    end

    def value(depth)
      invalid if depth > 100
      whitespace
      return Tacit.parse_json_string(string) if @scanner.peek(1) == '"'
      return object(depth + 1) if @scanner.scan("{")
      return array(depth + 1) if @scanner.scan("[")
      return nil if @scanner.scan("null")
      return true if @scanner.scan("true")
      return false if @scanner.scan("false")

      token = @scanner.scan(NUMBER)
      invalid unless token
      @exact_numbers ? JsonNumber.from_token(token) : JSON.parse(token)
    end

    def string
      whitespace
      @scanner.scan(JSON_STRING_TOKEN) || invalid
    end

    def object(depth)
      result = {}
      return result if consume("}")
      loop do
        key = Tacit.parse_json_string(string)
        invalid if result.key?(key) || !consume(":")
        result[key] = value(depth)
        break unless consume(",")
      end
      invalid unless consume("}")
      result
    end

    def array(depth)
      result = []
      return result if consume("]")
      loop do
        result << value(depth)
        break unless consume(",")
      end
      invalid unless consume("]")
      result
    end
  end

  private_constant :ExactJson

  class UnpairedSurrogateError < JSON::ParserError; end
  private_constant :UnpairedSurrogateError

  SURROGATE_OR_ESCAPE = /\\u[dD][89aAbB][0-9A-Fa-f]{2}\\u[dD][c-fC-F][0-9A-Fa-f]{2}|(\\u[dD][89a-fA-F][0-9A-Fa-f]{2})|\\./m
  private_constant :SURROGATE_OR_ESCAPE

  def self.check_json_string_surrogates(text)
    # Match pairs together and skip other JSON escapes, including \\\\ sequences.
    text.scan(SURROGATE_OR_ESCAPE) do |(unpaired)|
      raise UnpairedSurrogateError, "unpaired Unicode surrogate" if unpaired
    end
  end

  def self.parse_json_string(text)
    check_json_string_surrogates(text)
    JSON.parse(text)
  end

  def self.parse_json(text, exact_numbers: true)
    ExactJson.new(text, exact_numbers: exact_numbers).parse
  end

  def self.json_container_at(text, start = 0, exact_numbers: true)
    return unless text[start] == "[" || text[start] == "{"

    value, length = ExactJson.new(text[start..], exact_numbers: exact_numbers).parse_prefix
    [value, start + length]
  rescue JSON::ParserError
    nil
  end
end
