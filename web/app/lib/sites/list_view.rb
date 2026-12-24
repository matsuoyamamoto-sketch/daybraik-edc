# frozen_string_literal: true

module Sites
  # 試験の施設の読み取り: 施設の一覧・詳細（DS-04 8 章）の症例の数・未解決のクエリの数・責任医師（form.sign）のいる施設と、
  # 試験の利用者の画面（DS-02 9 章）の施設の選択肢。Db::Scope の中で呼ぶ
  module ListView
    extend Db::Connection

    SUBJECTS_SQL = "SELECT study_site_id, count(*) FROM subjects WHERE study_id = $1 GROUP BY 1"
    OPEN_QUERIES_SQL = <<~SQL.squish
      SELECT s.study_site_id, count(*) FROM queries q JOIN subjects s ON s.study_id = q.study_id AND s.id = q.subject_id
       WHERE q.study_id = $1 AND q.status IN ('open', 'answered') GROUP BY 1
    SQL
    PI_SQL = <<~SQL.squish
      SELECT DISTINCT site_id FROM access_granted_permissions WHERE study_id = $1 AND site_id IS NOT NULL AND permission = 'form.sign'
    SQL
    MEMBER_SITES_SQL = <<~SQL.squish
      SELECT site_id, site_code, name_ja, status FROM study_sites WHERE study_id = $1 ORDER BY site_code
    SQL

    module_function

    def subject_counts(study_id) = counts(SUBJECTS_SQL, study_id)
    def open_query_counts(study_id) = counts(OPEN_QUERIES_SQL, study_id)
    def pi_site_ids(study_id) = conn.select_values(PI_SQL, "StudySites", [ study_id ]).map(&:to_i).to_set
    def member_sites(study_id) = conn.select_rows(MEMBER_SITES_SQL, "StudyMembers", [ study_id ])
    def counts(sql, study_id) = conn.select_rows(sql, "StudySites", [ study_id ]).to_h { |id, n| [ id.to_i, n.to_i ] }
  end
end
