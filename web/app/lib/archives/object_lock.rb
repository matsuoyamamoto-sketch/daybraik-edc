# frozen_string_literal: true

module Archives
  # 確定の後の保持期限（Object Lock）の延長と記録（DS-13 7.5・6.4 の 5。段階 16 の 16-4。2026-12-18 のユーザーの選択「承認の後にワーカーが
  # 自動で」）。確定の承認（StudyLifecycle::Requests.approve）のコミットの後に積まれ、定期処理（edc:jobs:archives）でも拾う。
  # DB の archive_object_lock_due() が返すアーカイブ（確定の後でまだ記録がないもの・延長で満了日が保持期限を越えたもの）について、
  # アーカイブ（追補を含む）の全オブジェクトと、その試験の監査証跡の外部保管（DS-01 7.7）のオブジェクトの保持期限を満了日まで延ばし、
  # archive_record_object_lock(番号, 保持期限, オブジェクト数, 外部保管のオブジェクト数) で記録する（監査証跡 archive.object_lock）。
  #
  # 本番・UAT は S3 の Object Lock（コンプライアンスモード）の保持期限を延ばす。手元のフォルダでは置いたファイルは
  # 読むだけ（0440。Store.place）のまま延ばすものがなく、数えたオブジェクトの数と満了日を記録だけする
  #
  #   ObjectLock.run(study_id, archive_id)   # => :recorded / :skipped（記録の対象でない）
  #   ObjectLock.run_pending!                 # => [:recorded, ...]（定期処理）
  module ObjectLock
    DUE_SQL = "SELECT archive_id, study_id, number, object_prefix, retain_until, object_lock_until FROM archive_object_lock_due()"
    ONE_SQL = "#{DUE_SQL} WHERE archive_id = $1".freeze
    OID_SQL = "SELECT oid FROM studies WHERE id = $1"
    RECORD_SQL = "SELECT archive_record_object_lock($1, $2::date, $3, $4)"

    # 承認の後のジョブと定期処理が重なったら、先に始めた方だけが行う（後の方は :skipped）
    LOCK_SQL = "SELECT pg_try_advisory_xact_lock(hashtext('archive_object_lock'), $1::integer)"

    module_function

    def run(study_id, archive_id)
      ctx = RequestContext.system
      Db::Scope.write(ctx, studies: [ study_id ]) do |st|
        conn = st.connection
        next :skipped unless conn.select_value(LOCK_SQL, "Archives", [ archive_id ])

        due = conn.select_all(ONE_SQL, "Archives", [ archive_id ]).first or next :skipped

        until_date = due["retain_until"].to_s
        objects = Store.extend_lock(due["object_prefix"], until_date)
        audit_objects = Audit::ExternalStore.extend_lock(conn.select_value(OID_SQL, "Archives", [ study_id ]), study_id, until_date)
        conn.select_value(RECORD_SQL, "Archives", [ archive_id, until_date, objects, audit_objects ])
        :recorded
      end
    end

    def run_pending!
      ctx = RequestContext.system(global_read: true)
      ids = Db::Scope.read(ctx, studies: Exports::Build.all_study_ids) do |st|
        st.connection.select_rows(DUE_SQL, "Archives").map { [ _1[1].to_i, _1[0].to_i ] }
      end
      ids.map { |study_id, id| run(study_id, id) }
    end
  end
end
