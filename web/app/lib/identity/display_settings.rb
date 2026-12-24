# frozen_string_literal: true

module Identity
  # 利用者の表示の設定（言語・タイムゾーン。DS-01 9 章、DS-02 3.1。段階 20 の 20-6。2026-12-19 のユーザーの決定）の選択肢。
  # タイムゾーンは IANA の国・地域の地域名（tzinfo）すべてと UTC を、検索できる一覧に出す（今の UTC との差を付ける）
  module DisplaySettings
    LOCALES = { "ja" => "日本語", "en" => "English" }.freeze
    DEFAULT_TIME_ZONE = "Asia/Tokyo"

    module_function

    def time_zones = @time_zones ||= ([ "UTC" ] + TZInfo::Timezone.all_country_zone_identifiers).uniq.sort.freeze
    def time_zone?(name) = time_zones.include?(name)
    def locale_options = LOCALES.map { |value, label| { value:, label: } }

    # 「Asia/Tokyo（UTC+09:00）」。夏時間のある地域は今の差
    def time_zone_options(now = Time.current)
      time_zones.map { |name| { value: name, label: time_zone_label(name, now) } }
    end

    def time_zone_label(name, now = Time.current)
      I18n.t("account.time_zone_option", name:, offset: now.in_time_zone(name).formatted_offset)
    end
  end
end
