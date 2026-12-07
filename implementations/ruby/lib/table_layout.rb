# frozen_string_literal: true

module Tacit
  module TableLayout
    def self.render(rows, prefix)
      widths = Array.new(rows.map(&:size).max) do |column|
        rows.map { |row| Tacit.width(row[column].to_s) }.max
      end

      rows.map do |row|
        cells = row.each_with_index.map do |cell, column|
          cell + " " * (widths[column] - Tacit.width(cell))
        end
        prefix + cells.join("  ").rstrip
      end
    end
  end
  private_constant :TableLayout
end
