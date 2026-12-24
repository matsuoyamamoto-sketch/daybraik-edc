# frozen_string_literal: true

module Mcp
  # SDK の入力検査を止める（DS-08 決定 5）。SDK の検査は文面だけのエラーを返し、MCP 設計書 5.1 の形（error.code・request_id・箇所）に
  # ならないため。検査は Mcp::Dispatcher が json_schemer で行う。tools/list に出るスキーマは元のまま（to_h は変えない）。
  # SDK の内部メソッドを上書きしているため、SDK を上げるたびに RSpec の「入力の検査」で動きを確かめる（DS-08 5 章）
  class InputSchema < MCP::Tool::InputSchema
    def missing_required_arguments(_arguments) = []
    def validate_arguments(_arguments) = nil
  end
end
