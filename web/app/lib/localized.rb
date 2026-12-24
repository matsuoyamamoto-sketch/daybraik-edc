# frozen_string_literal: true

# 言語で文を選ぶ（日本語と英語）。英語の文がないときの戻り方は使う所ごとに違い、そろえると画面・出力の中身が変わるため、
# 形ごとに分けている（同じ形の所だけがここを使う。DataCapture::Presenter.text・Exports::Dummy#text・Exports::Package#label_text は
# それぞれ別の形なので、それぞれのクラスに残している）
module Localized
  module_function

  # 日本語と英語の 2 つの値: 英語の言語で英語があれば英語、ほかは日本語（日本語が空でもそのまま）
  def pick(ja, en, locale = I18n.locale) = locale.to_s == "en" && en.present? ? en : ja

  # 人の名前: 英語の言語で英語の名前があれば英語、なければ日本語、どちらも空ならログイン ID
  def person(ja, en, login) = (I18n.locale == :en && en.presence) || ja.presence || login

  # 出力のラベル（日本語と英語の 2 つの値）: その言語の値、空ならもう一方の言語の値
  def label(ja, en, lang) = (lang.to_s == "en" ? en.presence || ja : ja.presence || en)

  # {ja, en} の文: その言語の文、空なら日本語（日本語は空でもそのまま）
  def text(value, lang) = value[lang.to_s].presence || value["ja"]

  # {ja, en} の文: その言語 → 日本語 → 英語の順で、nil でない最初の値（空の文字列もそのまま返す）
  def first_text(value, lang) = value[lang] || value["ja"] || value["en"]
end
