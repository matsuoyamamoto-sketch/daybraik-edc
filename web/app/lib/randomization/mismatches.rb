# frozen_string_literal: true

module Randomization
  # 層別因子の不一致の一覧（DS-09 9 章、決定 1。ユーザーの決定 17: 一覧と CSV だけ）。割付時の値と今の値が違う症例を
  # rand_factor_mismatches が返す。割付・割付時の水準は変えない（ITT）。逸脱としての記録は CSV を使う運用（DS-12 の逸脱一覧に後で合流）。
  # 群ごとの割付（DS-09 決定 22）は群の項目の行も、同じ症例の再割付（決定 23）は対象の条件の項目の行も（どちらも水準の列は割付の id。
  # 対象の条件の今の水準は、今の値で条件を満たせばその割付、満たさなければ空）。割付の列（rand_id）は割付が 2 つ以上の試験だけ。
  # 前の段の群の因子（SYS.ARMCD…）は DB が出さない（盲検の値。決定 23）
  #
  #   Randomization::Mismatches.new(study_id:, defn:).rows   # Db::Scope の中で読む
  class Mismatches
    include Rails.application.routes.url_helpers

    SQL = <<~SQL.squish
      SELECT m.subject_id, m.subject_no, m.allocation_no, m.item, m.rand_value, m.rand_level, m.current_value, m.current_level,
             m.current_version, m.level_changed, m.rand_id, a.cohort ->> 'item' = m.item AS cohort_row,
             a.target ->> 'item' = m.item AS target_row, ss.site_code,
             fi.event_instance_id, fi.form_oid
        FROM rand_factor_mismatches($1) m
        JOIN subjects s ON s.study_id = $1 AND s.id = m.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
        JOIN allocations a ON a.study_id = $1 AND a.subject_id = m.subject_id AND a.rand_id = m.rand_id
        LEFT JOIN LATERAL (SELECT f FROM jsonb_array_elements(a.factors) f WHERE f ->> 'item' = m.item LIMIT 1) fx ON true
        LEFT JOIN form_instances fi ON fi.study_id = $1
                                   AND fi.id = coalesce((fx.f ->> 'fi')::bigint,
                                                        CASE WHEN a.cohort ->> 'item' = m.item THEN (a.cohort ->> 'fi')::bigint END,
                                                        CASE WHEN a.target ->> 'item' = m.item THEN (a.target ->> 'fi')::bigint END)
       ORDER BY a.seq, m.item
    SQL
    CSV_KEYS = %i[site subject_no allocation_no item item_label rand_value rand_level current_value current_level level_changed
                  current_version].freeze

    def initialize(study_id:, defn:)
      @study_id = study_id
      @design = Design.for(defn)
      @cohorts = Design.cohorts?(defn)
      @stages = Design.all(defn).any? { _1.stage > 1 }
      @multi = Design.all(defn).size > 1
    end

    # cohorts … 群ごとの割付の試験、stages … 2 段目からの割付のある試験、multi … 割付が 2 つ以上（割付の列を出す）
    attr_reader :cohorts, :stages, :multi

    # CSV の列（割付が 2 つ以上の試験だけ割付番号の後に割付の列）
    def csv_keys = @multi ? CSV_KEYS.dup.insert(3, :rand_id) : CSV_KEYS

    def rows
      ApplicationRecord.lease_connection.select_all(SQL, "Randomization", [ @study_id ]).map do |r|
        { site: r["site_code"], subject_no: r["subject_no"], allocation_no: r["allocation_no"], item: r["item"],
          rand_id: r["rand_id"], cohort: r["cohort_row"] == true || r["target_row"] == true,
          item_label: @design.factor_label(r["item"]),
          rand_value: @design.value_label(r["item"], r["rand_value"]), rand_level: r["rand_level"],
          current_value: @design.value_label(r["item"], r["current_value"]), current_level: r["current_level"],
          level_changed: r["level_changed"] == true, current_version: r["current_version"],
          subject_href: subject_path(@study_id, r["subject_id"]),
          form_href: r["event_instance_id"] && form_entry_path(@study_id, r["subject_id"], r["event_instance_id"], r["form_oid"]) }
      end
    end

    def csv_rows = rows.map { |r| csv_keys.map { r[_1] == true ? "Y" : (r[_1] == false ? "N" : r[_1]) } }
  end
end
