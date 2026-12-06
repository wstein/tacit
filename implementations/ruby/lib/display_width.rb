# frozen_string_literal: true

require_relative "generated_width"

module Tacit
  module DisplayWidth
    def self.measure(text)
      total = 0
      last = 0
      base = nil
      join_next = false
      regional = false

      text.each_codepoint do |point|
        indicator = point.between?(0x1f1e6, 0x1f1ff)
        keycap = point == 0x20e3 && (base == 0x23 || base == 0x2a || base&.between?(0x30, 0x39))

        if point == 0xfe0e || point == 0xfe0f || keycap
          if last.positive?
            adjusted = point == 0xfe0e ? 1 : 2
            total += adjusted - last
            last = adjusted
          end
        elsif !contains?(GeneratedWidth::ZERO, point)
          last = if (join_next && contains?(GeneratedWidth::PICTOGRAPHIC, point)) || (regional && indicator)
            0
          elsif contains?(GeneratedWidth::SPACING, point)
            1
          elsif indicator || contains?(GeneratedWidth::EMOJI, point) || contains?(GeneratedWidth::WIDE, point)
            2
          else
            1
          end
          total += last
          base = point
        end

        join_next = point == 0x200d && !base.nil?
        regional = indicator && !regional
      end
      total
    end

    def self.contains?(ranges, point)
      ranges.bsearch { |range| range.end >= point }&.cover?(point)
    end
    private_class_method :contains?
  end
end
