# frozen_string_literal: true

# CSV の書き出し（RFC 4180。UTF-8 の BOM 付き、改行は CRLF）。Ruby 同梱の csv gem を Gemfile に足さずに済む小さな部品
#
#   CsvText.generate([ %w[版 種類], [ "r1", "draft" ] ])
#
# 表計算ソフトの式として解釈されないよう、= + - @ タブ CR で始まる値の前に ' を付ける（CSV の式の注入の対策）
module CsvText
  BOM = "\u{FEFF}"
  FORMULA = /\A[=+\-@\t\r]/

  module_function

  def generate(rows)
    BOM + rows.map { |row| row.map { cell(_1) }.join(",") }.join("\r\n") + "\r\n"
  end

  def cell(value)
    s = value.nil? ? "" : value.to_s
    s = "'#{s}" if FORMULA.match?(s)
    s.match?(/[",\r\n]/) ? "\"#{s.gsub('"', '""')}\"" : s
  end
end
