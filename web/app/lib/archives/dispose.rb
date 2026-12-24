# frozen_string_literal: true

module Archives
  # アーカイブの廃棄（DS-13 11.2 の 3・4。段階 16 の 16-5。2026-12-18 のユーザーの選択「承認の後にワーカーが自動で」）。廃棄の承認
  # （Archives::Requests.approve）のコミットの後に積まれ、定期処理（edc:jobs:archives）でも拾う。対象は廃棄中（disposing）のアーカイブで、
  # 保持期限（満了日と記録した Object Lock の保持期限の遅いほう。日本時間）が過ぎたもの（前は :waiting で待つ）。アーカイブ（追補・
  # 非盲検の部分を含む）の全オブジェクトと、その試験の監査証跡の外部保管（DS-01 7.7）のオブジェクトを消し、
  # archive_record_disposal(番号, 消したオブジェクトの数, 外部保管のオブジェクトの数, 注記) で記録する（アーカイブと試験は disposed。
  # 監査証跡 archive.dispose）。
  #
  # 本番・UAT は S3 の全バージョンを消す。手元ではフォルダを消す。同じアーカイブを 2 つの処理が同時に消さないよう、
  # トランザクションの間だけ勧告的ロックを取る。消した後に記録できなかったとき（もう一度流すと消すものが残っていない）は、記録の
  # ファイルの一覧（追補を含む）の数を消した数として記録し、注記に残す
  #
  #   Dispose.run(study_id, archive_id)   # => :disposed / :waiting（保持期限の前） / :skipped（対象でない・ほかの処理が消している）
  #   Dispose.run_pending!                 # => [:disposed, ...]（定期処理）
  module Dispose
    DUE_SQL = <<~SQL.squish
      SELECT a.id AS archive_id, a.study_id, a.object_prefix, greatest(a.retain_until, a.object_lock_until) AS lock_until,
             jsonb_array_length(a.files) + coalesce(jsonb_array_length(a.addendum -> 'files'), 0) AS listed, st.oid
        FROM study_archives a JOIN studies st ON st.id = a.study_id WHERE a.status = 'disposing'
    SQL
    ONE_SQL = "#{DUE_SQL} AND a.id = $1".freeze
    LOCK_SQL = "SELECT pg_try_advisory_xact_lock(hashtext('archive_dispose'), $1::integer)"
    RECORD_SQL = "SELECT archive_record_disposal($1, $2, $3, $4)"
    AGAIN_NOTE = "前の試みで消した後の記録（消したオブジェクトの数はアーカイブの記録のファイルの数）"

    module_function

    def run(study_id, archive_id)
      Db::Scope.write(RequestContext.system, studies: [ study_id ]) do |st|
        conn = st.connection
        next :skipped unless conn.select_value(LOCK_SQL, "Archives", [ archive_id ]) # 先に取ってから見る（ほかの処理が終えた後の状態を見る）

        due = conn.select_all(ONE_SQL, "Archives", [ archive_id ]).first or next :skipped
        next :waiting if today < due["lock_until"].to_date

        objects = Store.dispose(due["object_prefix"])
        audit_objects = Audit::ExternalStore.dispose(due["oid"])
        note = objects.zero? ? AGAIN_NOTE : nil
        conn.select_value(RECORD_SQL, "Archives", [ archive_id, objects.zero? ? due["listed"].to_i : objects, audit_objects, note ])
        :disposed
      end
    end

    def run_pending!
      ctx = RequestContext.system(global_read: true)
      ids = Db::Scope.read(ctx, studies: Exports::Build.all_study_ids) do |st|
        st.connection.select_rows(DUE_SQL, "Archives").map { [ _1[1].to_i, _1[0].to_i ] }
      end
      ids.map { |study_id, id| run(study_id, id) }
    end

    def today = Time.current.in_time_zone("Asia/Tokyo").to_date
  end
end
