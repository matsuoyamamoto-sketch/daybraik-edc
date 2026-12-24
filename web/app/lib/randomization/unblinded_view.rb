# frozen_string_literal: true

module Randomization
  # 非盲検の画面の値（DS-09 12 章: 割付の一覧・割付表・リプレイ検証）。Db::Scope.unblinded の中で、その接続（edc_unblinded）で読む。
  # 群を出す画面を開いたことはアクセスログ（unblinded_view）に残す（DS-09 6 章、DS-12）。割付の一覧・割付表・検証の一覧は design の
  # 割付だけ（群ごとの割付・段ごとの割付。DS-09 決定 22・23）。層は本当の層（unblinded.allocation_arms。盲検の試験で前の段の群を
  # 因子にした割付は、allocations の層・水準を伏せている。決定 23）
  #
  #   Randomization::UnblindedView.new(scope.connection, study_id:, design:).allocations
  class UnblindedView
    ALLOCATIONS_SQL = <<~SQL.squish
      SELECT a.seq, a.allocation_no, s.subject_no, ss.site_code, a.allocated_on, x.stratum, a.method, x.arm, a.design_digest
        FROM allocations a JOIN unblinded.allocation_arms x ON x.study_id = a.study_id AND x.allocation_id = a.id
        JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE a.study_id = $1 AND a.rand_id = $2 ORDER BY a.seq
    SQL
    LISTS_SQL = <<~SQL.squish
      SELECT l.id, l.row_count, l.file_sha256, l.reason, l.uploaded_at, ub.name_ja, ub.name_en, ub.login, l.retired_at, l.retire_reason,
             rb.name_ja AS r_name_ja, rb.name_en AS r_name_en, rb.login AS r_login,
             (SELECT count(*) FROM unblinded.allocation_arms x JOIN unblinded.allocation_list_entries e
                                ON e.study_id = x.study_id AND e.id = x.list_entry_id
               WHERE x.study_id = l.study_id AND e.list_id = l.id) AS used
        FROM unblinded.allocation_lists l JOIN users ub ON ub.id = l.uploaded_by LEFT JOIN users rb ON rb.id = l.retired_by
       WHERE l.study_id = $1 AND l.rand_id = $2 ORDER BY l.id
    SQL
    REMAINING_SQL = <<~SQL.squish
      SELECT e.stratum, count(*) AS total, count(*) FILTER (WHERE x.allocation_id IS NULL) AS remaining
        FROM unblinded.allocation_list_entries e
        JOIN unblinded.allocation_lists l ON l.study_id = e.study_id AND l.id = e.list_id
        LEFT JOIN unblinded.allocation_arms x ON x.study_id = e.study_id AND x.list_entry_id = e.id
       WHERE e.study_id = $1 AND l.rand_id = $2 AND l.retired_at IS NULL GROUP BY e.stratum ORDER BY e.stratum
    SQL
    VERIFICATION_COLUMNS = <<~SQL.squish
      SELECT v.id, v.rand_id, v.kind, v.run_at, u.name_ja, u.name_en, u.login, v.through_seq, v.allocations, v.result, v.first_mismatch_seq,
             v.report_ref
        FROM rand_verifications v JOIN users u ON u.id = v.run_by WHERE v.study_id = $1
    SQL
    VERIFICATIONS_SQL = "#{VERIFICATION_COLUMNS} AND v.rand_id = $2 ORDER BY v.id DESC LIMIT 100".freeze
    VERIFICATION_SQL = "#{VERIFICATION_COLUMNS} AND v.id = $2".freeze

    def initialize(conn, study_id:, design:)
      @conn = conn
      @study_id = study_id
      @design = design
    end

    def allocations
      rows = @conn.select_all(ALLOCATIONS_SQL, "Randomization", [ @study_id, @design.id ]).map do |r|
        { seq: r["seq"], allocation_no: r["allocation_no"], subject_no: r["subject_no"], site: r["site_code"],
          allocated_on: r["allocated_on"].to_s, stratum: r["stratum"], arm: r["arm"], design: r["design_digest"][0, 8] }
      end
      arms = @design.arms.map { |a| { code: a["code"], name: @design.arm_name(a["code"]), ratio: a["ratio"] } }
      by_stratum = rows.group_by { _1[:stratum] }.sort.map do |stratum, list|
        { stratum:, total: list.size, counts: arms.to_h { |a| [ a[:code], list.count { _1[:arm] == a[:code] } ] } }
      end
      { rows:, arms:, totals: arms.to_h { |a| [ a[:code], rows.count { _1[:arm] == a[:code] } ] }, by_stratum:,
        designs: rows.map { _1[:design] }.uniq.size }
    end

    def lists
      lists = @conn.select_all(LISTS_SQL, "Randomization", [ @study_id, @design.id ]).map do |r|
        { id: r["id"], rows: r["row_count"], sha256: r["file_sha256"], reason: r["reason"], uploaded_at: r["uploaded_at"].iso8601,
          uploaded_by: Localized.person(r["name_ja"], r["name_en"], r["login"]), retired_at: r["retired_at"]&.iso8601, retire_reason: r["retire_reason"],
          retired_by: r["r_login"] && Localized.person(r["r_name_ja"], r["r_name_en"], r["r_login"]), used: r["used"].to_i }
      end
      remaining = @conn.select_all(REMAINING_SQL, "Randomization", [ @study_id, @design.id ]).map do |r|
        { stratum: r["stratum"], total: r["total"].to_i, remaining: r["remaining"].to_i }
      end
      { lists:, remaining: }
    end

    def verifications
      @conn.select_all(VERIFICATIONS_SQL, "Randomization", [ @study_id, @design.id ]).map { verification_row(_1).merge(report: _1["report_ref"].present?) }
    end

    # 1 件と報告（報告は群を含みうる。非盲検の置き場所。DS-09 10.2）
    def verification(id)
      r = @conn.select_one(VERIFICATION_SQL, "Randomization", [ @study_id, id ]) or return nil
      verification_row(r).merge(report: r["report_ref"].present? ? FileStore.read(r["report_ref"]).force_encoding(Encoding::UTF_8).scrub : nil)
    end

    private

    def verification_row(r)
      { id: r["id"], rand_id: r["rand_id"], kind: r["kind"], run_at: r["run_at"].iso8601, run_by: Localized.person(r["name_ja"], r["name_en"], r["login"]),
        through_seq: r["through_seq"], allocations: r["allocations"], result: r["result"], first_mismatch_seq: r["first_mismatch_seq"] }
    end
  end
end
