# frozen_string_literal: true

module Sites
  # plan の変更を書く（DS-04 6.3 の順: 試験への追加（準備中）→ 属性の変更 → 状態の変更）と、行ごとの監査証跡。
  # Db::Scope.write の中で、plan を計算し直して確かめた直後に呼ぶ（ApplyBulk・AddStudySite・ChangeRequests::Approve）
  #
  #   Sites::Writer.apply!(plan, reason:)                 # 画面の取り込み・UAT の MCP（reason は nil のこともある）
  #   Sites::Writer.apply!(plan, reason:, request: cr)    # 申請の承認（記録の理由と new_value に申請 ID。DS-04 5 章）
  #
  # 計算の後に他の人が施設を変えていれば（lock_version の不一致・施設番号や医療機関コードの重複）STALE_OBJECT で全体を取り消す
  module Writer
    module_function

    def apply!(plan, reason:, request: nil)
      study = plan.study
      note = request ? "#{request.label}: #{reason}" : reason.presence
      sites = {}
      plan.changes.each do |c|
        case c["kind"]
        when "add" then sites[c["site"]] = add!(study, c, note, request)
        when "change" then update!(study, sites[c["site"]] ||= locked!(study, c), c, note, request)
        when "status" then change_status!(study, sites[c["site"]] ||= locked!(study, c), c, note, request)
        end
      end
      sites.values
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STALE_OBJECT, I18n.t("sites.plan.digest_mismatch"))
    end

    # 施設の ID（site_id）と、医療機関コードを省いたときの S＋6 桁は DB が入れる（作った後に読み直す）
    def add!(study, c, note, request)
      attrs = c.slice("institution_code", *StudySite::NAMES, *StudySite::CHECKS).symbolize_keys
      ss = StudySite.create!(study_id: study.id, site_code: c["site"], **attrs, timezone: c["timezone"]).reload
      Audit.record(action: "study_site.add", study:, target: ss, target_ref: ss.site_code,
                   new_value: { site_code: ss.site_code, institution_code: ss.institution_code, name_ja: ss.name_ja,
                                name_en: ss.name_en, **attrs.slice(*StudySite::CHECKS.map(&:to_sym)), timezone: ss.timezone,
                                change_request: request&.id }.compact,
                   reason: note)
      ss
    end

    def update!(study, ss, c, note, request)
      ss.update!(c["after"])
      Audit.record(action: "study_site.update", study:, target: ss, target_ref: ss.site_code, old_value: c["before"],
                   new_value: c["after"].merge(request ? { "change_request" => request.id } : {}), reason: note)
    end

    def change_status!(study, ss, c, note, request)
      ss.update!(status: c["to"])
      Audit.record(action: "study_site.status_change", study:, target: ss, target_ref: ss.site_code,
                   old_value: { status: c["from"] }, new_value: { status: c["to"], change_request: request&.id }.compact,
                   reason: note)
      Notice.queue_status(study, ss, from: c["from"], to: c["to"])
    end

    # 既存の施設は行ロックを取り、計算したときの lock_version と同じであること
    def locked!(study, c)
      ss = StudySite.lock.find_by(study_id: study.id, id: c["id"])
      raise ServiceError.new(:STALE_OBJECT, I18n.t("sites.plan.digest_mismatch")) if ss.nil? || ss.lock_version != c["lock_version"]

      ss
    end

    # 試験の施設の行をまとめて行ロックする（同じ試験の一括の適用・承認を直列にする。計算し直す前に呼ぶ）
    def lock_study!(study_id)
      ApplicationRecord.lease_connection.select_values("SELECT id FROM study_sites WHERE study_id = $1 ORDER BY id FOR UPDATE",
                                                       "Sites::Writer", [ study_id ])
    end
  end
end
