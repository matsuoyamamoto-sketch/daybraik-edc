# frozen_string_literal: true

# 画面に出す文の区切りと括弧を、利用者の言語で（日本語は「・」「、」と全角の括弧、英語は ", " と半角の括弧。
# 2026-12-21 のユーザーの決定。言語ファイルの app.text）。画面の部品は同じものを frontend.common の dot・comma・paren に持つ
#
#   ListText.join(%w[A B])          # => "A・B"（英語 "A, B"）
#   ListText.join(%w[A B], :comma)  # => "A、B"（英語 "A, B"）
#   ListText.paren("x")             # => "（x）"（英語 " (x)"）
module ListText
  module_function

  def join(items, sep = :dot) = items.join(I18n.t("app.text.#{sep}"))
  def paren(text) = I18n.t("app.text.paren", text:)
end
