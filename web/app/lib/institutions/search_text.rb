# frozen_string_literal: true

module Institutions
  # 医療機関の辞書の検索の文字（DS-04 21.3）。辞書の行の search_text と、画面で入れた文字を同じ形にそろえる:
  # NFKC（全角の英数字・半角のカナをそろえる）・小文字・空白を除く・ひらがなをカタカナに・異体字（髙→高 など）をそろえる。
  # 行の search_text は 施設名・フリガナ・英語名・医療機関コード・都道府県・所在地 をそろえて空白でつなぐ（入れた文字は空白で
  # 区切った語ごとにそろえるので、語が行の項目をまたいで当たることはない）
  module SearchText
    PREFECTURES = %w[北海道 青森県 岩手県 宮城県 秋田県 山形県 福島県 茨城県 栃木県 群馬県 埼玉県 千葉県 東京都 神奈川県 新潟県 富山県
                     石川県 福井県 山梨県 長野県 岐阜県 静岡県 愛知県 三重県 滋賀県 京都府 大阪府 兵庫県 奈良県 和歌山県 鳥取県 島根県
                     岡山県 広島県 山口県 徳島県 香川県 愛媛県 高知県 福岡県 佐賀県 長崎県 熊本県 大分県 宮崎県 鹿児島県 沖縄県].freeze
    VARIANTS = { "髙" => "高", "﨑" => "崎", "德" => "徳", "濵" => "浜", "邊" => "辺", "邉" => "辺", "齋" => "斎", "齊" => "斉",
                 "ヶ" => "ケ", "ヵ" => "カ" }.freeze
    VARIANT_PATTERN = Regexp.union(VARIANTS.keys)
    MAX_TERMS = 5

    module_function

    def prefecture_name(code) = (PREFECTURES[code.to_i - 1] if code.to_i.between?(1, 47))

    def normalize(text)
      text.to_s.unicode_normalize(:nfkc).downcase.gsub(/[[:space:]]+/, "").tr("ぁ-ゖ", "ァ-ヶ").gsub(VARIANT_PATTERN, VARIANTS)
    end

    # 辞書の行の search_text
    def build(code:, name_ja:, name_en:, name_kana:, prefecture_code:, address:)
      [ name_ja, name_kana, name_en, code, prefecture_name(prefecture_code), address ].map { normalize(_1) }.reject(&:empty?).join(" ")
    end

    # 画面で入れた文字の語（空白で区切る。5 語まで）
    def terms(query) = query.to_s.unicode_normalize(:nfkc).split(/[[:space:]]+/).map { normalize(_1) }.reject(&:empty?).uniq.first(MAX_TERMS)
  end
end
