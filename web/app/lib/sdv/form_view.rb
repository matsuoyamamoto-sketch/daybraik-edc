# frozen_string_literal: true

module Sdv
  # フォームの画面の SDV の印（DS-10 5 章。ユーザーの決定 2026-12-09: フォームの画面で項目ごとに印とチェック、下のバーで記録）。
  # 出すのはその施設の sdv.record を持つ人だけ。印は SDV の対象（sdv_item_status.required）の項目と、記録のある項目に付ける。
  # 状態: done（今の版に有効な記録）・pending（記録なし）・modified（前の版にだけ有効な記録 = SDV の後に修正）。Db::Scope の中で呼ぶ
  #
  #   Sdv::FormView.new(ctx:, study_id:, subject:, form_instance:, defn:, cfg:, lock_level:).props   # => nil か Hash
  class FormView
    include RouteHelpers

    ITEMS_SQL = <<~SQL.squish
      SELECT st.item_data_id, st.group_oid, st.row_no, st.item_oid, st.version, st.required, st.sdv_record_id, st.verified_by, st.verified_at,
             prev.id AS prev_id, prev.item_version AS prev_version, prev.verified_by AS prev_by, prev.verified_at AS prev_at
        FROM sdv_item_status st
        LEFT JOIN LATERAL (SELECT v.id, v.item_version, v.verified_by, v.verified_at FROM sdv_records v
                            WHERE v.study_id = st.study_id AND v.item_data_id = st.item_data_id AND v.revoked_at IS NULL
                              AND v.item_version < st.version ORDER BY v.item_version DESC LIMIT 1) prev ON st.sdv_record_id IS NULL
       WHERE st.study_id = $1 AND st.form_instance_id = $2
       ORDER BY st.group_oid, st.row_no, st.item_oid
    SQL

    def initialize(ctx:, study_id:, subject:, form_instance:, defn:, cfg:, lock_level:)
      @ctx = ctx
      @study_id = study_id
      @subject = subject
      @fi = form_instance
      @defn = defn
      @cfg = cfg
      @lock_level = lock_level
    end

    def props
      return nil unless @cfg.sdv_enabled && @fi
      return nil unless Access::Policy.allowed?(@ctx, "sdv.record", study: @study_id, site: site.site_id)

      rows = ApplicationRecord.lease_connection.select_all(ITEMS_SQL, "Sdv", [ @study_id, @fi.id ]).to_a
      rows.select! { _1["required"] || _1["sdv_record_id"] || _1["prev_id"] }
      names = Signatures::Display.user_names(rows.flat_map { [ _1["verified_by"], _1["prev_by"] ] })
      previous = Modified.values(@study_id, rows.select { _1["prev_id"] }.to_h { [ _1["item_data_id"].to_i, _1["prev_version"].to_i ] })
      marks = rows.to_h { |r| [ "#{r['group_oid']}.#{r['row_no']}.#{r['item_oid']}", mark(r, names, previous) ] }
      required = rows.select { _1["required"] }
      { marks:, required: required.size, done: required.count { _1["sdv_record_id"] },
        modified: marks.values.count { _1[:status] == "modified" },
        can_record: @lock_level != "lock" && Queries::Permissions::ENTRY_SITE_STATUSES.include?(site.status),
        urls: { record: url_helpers.sdv_records_path(@study_id), revoke: url_helpers.revoke_sdv_records_path(@study_id) },
        form_instance_id: @fi.id }
    end

    private

    def site = @subject.study_site

    def mark(r, names, previous)
      base = { item_data_id: r["item_data_id"].to_i, version: r["version"].to_i, required: r["required"] == true }
      if r["sdv_record_id"]
        base.merge(status: "done", record_id: r["sdv_record_id"].to_i, by: names[r["verified_by"].to_i],
                   at: Signatures::Display.time(r["verified_at"], site.timezone))
      elsif r["prev_id"]
        prev = previous[r["item_data_id"].to_i]
        base.merge(status: "modified", record_id: r["prev_id"].to_i, by: names[r["prev_by"].to_i],
                   at: Signatures::Display.time(r["prev_at"], site.timezone), prev_version: r["prev_version"].to_i,
                   previous: prev && Modified.format(@defn, @fi.form_oid, r["item_oid"], prev[:value], prev[:state]))
      else
        base.merge(status: "pending")
      end
    end
  end
end
