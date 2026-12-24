# frozen_string_literal: true

module Sites
  # 試験の施設の状態の変更の条件（DS-04 4.1〜4.3。中止は 2026-12-16 から別の状態 cancelled で、準備中に戻せる）。一括の plan と個別の状態の変更が使う。
  # DB のトリガも同じ条件を確かめる（ここは、足りないものを利用者に示すため）。Db::Scope の中で呼ぶ
  #
  #   Sites::Status.missing(study:, site_id:, study_site:, from: "pending", to: "enrolling",
  #                         checks: { "irb_approved" => true, "head_approved" => true, "contract_signed" => false })
  #   # => [:contract_signed, :principal_investigator]（空なら変えられる）
  #   Sites::Status.required_checks(study)   # => 登録中・登録終了の間に外せない印
  module Status
    extend Db::Connection

    PI_SQL = "SELECT study_site_has_pi($1, $2)"
    # 未解決のクエリ（07_queries.sql の study_sites_check_open_queries と同じ条件）
    OPEN_QUERIES_SQL = <<~SQL.squish
      SELECT count(*) FROM queries q JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
       WHERE q.study_id = $1 AND s.study_site_id = $2 AND q.status IN ('open', 'answered')
    SQL
    SUBJECTS_SQL = "SELECT count(*) FROM subjects WHERE study_id = $1 AND (study_site_id = $2 OR registered_study_site_id = $2)"
    KEYS = %i[transition irb_approved head_approved contract_signed principal_investigator open_queries subjects].freeze

    module_function

    # study_site は既存の施設（新しく追加する施設は nil。責任医師の付与はまだない）。checks は変更後の確認の印。
    # 実施医療機関の長の許可と、GCP でない研究の責任医師は 2026-12-16 のユーザーの決定で足した（契約は GCP だけ）
    def missing(study:, site_id:, study_site:, from:, to:, checks:)
      return [ :transition ] unless StudySite.transition?(from, to)

      list = []
      if %w[enrolling enrollment_closed].include?(to)
        required_checks(study).each { |k| list << k.to_sym unless checks[k] == true }
        list << :principal_investigator if to == "enrolling" && !(study_site && pi?(study.id, site_id))
      end
      # 中止は症例が 0 例のとき（準備中の施設には症例を登録・移動できないため、DB では確かめない）。終了は未解決のクエリが 0 件のとき
      list << :subjects if to == "cancelled" && study_site && count(SUBJECTS_SQL, study.id, study_site.id).positive?
      list << :open_queries if to == "closed" && study_site && count(OPEN_QUERIES_SQL, study.id, study_site.id).positive?
      list
    end

    # 登録中・登録終了の間に外せない確認の印（契約は GCP だけ。DB のトリガと同じ）
    def required_checks(study) = study.regulatory_category == "gcp" ? StudySite::CHECKS : StudySite::CHECKS - %w[contract_signed]

    # 施設の今の確認の印（missing の checks に渡す形）
    def checks_of(study_site) = StudySite::CHECKS.to_h { [ _1, study_site.public_send(_1) ] }

    def pi?(study_id, site_id) = conn.select_value(PI_SQL, "Sites::Status", [ study_id, site_id ]) == true

    # 画面・plan の文言。遷移できないときは「A から B には変えられません」、条件が足りないときは足りないものの一覧
    def message(keys, from:, to:)
      if keys.include?(:transition)
        return I18n.t("sites.status.no_transition", from: label(from), to: label(to))
      end

      names = keys.map { I18n.t("sites.status.missing.#{_1}") }
      text = I18n.t("sites.status.not_ready", to: label(to), missing: names.join(I18n.t("sites.list_separator")))
      keys.include?(:principal_investigator) ? "#{text} #{I18n.t('sites.status.pi_hint')}" : text
    end

    def label(status) = I18n.t("sites.statuses.#{status}", default: status.to_s)

    def count(sql, *binds) = conn.select_value(sql, "Sites::Status", binds).to_i
  end
end
