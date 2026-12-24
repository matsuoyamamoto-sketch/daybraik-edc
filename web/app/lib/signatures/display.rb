# frozen_string_literal: true

module Signatures
  # 署名・SDV・フリーズとロックの表示の部品。日時は施設の時間帯で表示する（DS-10 4.1: UTC で保存し、施設の時間帯で表示）
  #
  #   Signatures::Display.time(t, "Asia/Tokyo")   # => "2026-12-09 10:12（Asia/Tokyo）"
  module Display
    DEFAULT_ZONE = "Asia/Tokyo"

    module_function

    def time(value, zone_name)
      return nil if value.nil?

      zone = ActiveSupport::TimeZone[zone_name.presence || DEFAULT_ZONE] || ActiveSupport::TimeZone[DEFAULT_ZONE]
      t = value.is_a?(String) ? Time.zone.parse(value) : value
      "#{t.in_time_zone(zone).strftime('%Y-%m-%d %H:%M')}（#{zone.tzinfo.identifier}）"
    end

    # フォームの表示名（「Visit 名 #回 / フォーム名」）
    def form_label(defn, event_oid, repeat_no, form_oid)
      event = DataCapture::Presenter.text(defn&.event(event_oid)&.dig("name")) || event_oid
      form = DataCapture::Presenter.text(defn&.form(form_oid)&.dig("name")) || form_oid
      repeat_no.to_i > 1 ? "#{event} ##{repeat_no} / #{form}" : "#{event} / #{form}"
    end

    # 利用者の表示名（記録に名前を写していない表で使う）
    def user_names(ids)
      ids = ids.compact.uniq
      return {} if ids.empty?

      User.where(id: ids).to_h { [ _1.id, _1.display_name ] }
    end
  end
end
