# frozen_string_literal: true

# サービスの結果（DS-01 3.2）。画面は message を表示し、MCP は MCP 設計書 5.1 の形に変える。
# 成功でも details に画面への補足（例: 復旧コードの残り）を入れられる
Result = Data.define(:value, :code, :message, :details) do
  def self.success(value = nil, details = {}) = new(value:, code: nil, message: nil, details:)
  def self.failure(code, message, details = {}) = new(value: nil, code:, message:, details:)

  def success? = code.nil?
  def failure? = !success?
end
