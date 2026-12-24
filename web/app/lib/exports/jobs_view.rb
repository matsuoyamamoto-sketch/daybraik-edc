# frozen_string_literal: true

module Exports
  # 出力の画面（DS-12 7 章）の読み取り: 自分の依頼の一覧・施設の選択肢・キーオープンの承認の有無。Db::Scope の中で呼ぶ。
  # 一覧は盲検の画面と割付（非盲検）の画面で分ける（unblinded:。割付群の出力は非盲検の画面だけに出す。15-8、DS-12 決定 9）。
  # 一覧の行は出力の状態・ファイルの名前だけで群を含まないので、非盲検の画面も主の接続で読む
  module JobsView
    extend Db::Connection

    JOBS_SQL = <<~SQL.squish
      SELECT j.id, j.number, j.kind, array_to_json(j.formats)::text AS formats, j.options::text AS options, j.include_identifiable,
             j.status, j.requested_at, j.snapshot_at, j.expires_at, j.files::text AS files, j.warnings::text AS warnings, j.error,
             j.audited_at, (j.expires_at IS NOT NULL AND j.expires_at <= clock_timestamp()) AS expired,
             floor(extract(epoch FROM clock_timestamp() - j.requested_at))::int AS elapsed,
             (SELECT json_agg(ss.site_code ORDER BY ss.site_code)::text FROM study_sites ss
               WHERE ss.study_id = j.study_id AND ss.id = ANY (j.site_ids)) AS sites
        FROM export_jobs j
       WHERE j.study_id = $1 AND j.requested_by = $2 AND j.unblinded = $4
       ORDER BY j.requested_at DESC, j.id DESC LIMIT $3
    SQL
    SITES_SQL = <<~SQL.squish
      SELECT site_code, name_ja, name_en FROM study_sites WHERE study_id = $1 AND status <> 'cancelled' ORDER BY site_code
    SQL

    module_function

    def jobs(study_id, user_id, limit, unblinded: false) = conn.select_all(JOBS_SQL, "Exports", [ study_id, user_id, limit, unblinded ])
    def sites(study_id) = conn.select_rows(SITES_SQL, "Exports", [ study_id ])
    def key_open?(study_id) = !conn.select_value("SELECT edc_key_open_approved($1)", "Exports", [ study_id ]).nil?
  end
end
