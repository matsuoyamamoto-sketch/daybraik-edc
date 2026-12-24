# frozen_string_literal: true

module Access
  # 試験スコープ（DS-01 5.4）: 本人の取り消されていない付与がある試験。管理者権限の付与は試験を含めない。
  # テスト用の役（DS-01 5.7）は数えない（切り替えられるのは uat.test のふだんの付与がある試験だけ）。
  # Db::Scope が app.user_id だけを設定した直後に呼ぶ（RLS は本人の付与の行を見せる）
  module Scope
    SQL = <<~SQL.squish
      SELECT DISTINCT study_id FROM role_assignments
       WHERE user_id = $1 AND revoked_at IS NULL AND NOT test AND study_id IS NOT NULL ORDER BY 1
    SQL
    # アーカイブのある試験（DS-13。段階 16 の 16-5）。全体の archive.manage・archive.approve を持つ人にだけ、RLS（archive_global_read）が
    # 試験スコープの外のアーカイブの行を見せる。ほかの人には（試験スコープを入れる前なので）何も返らない
    ARCHIVE_SQL = "SELECT DISTINCT study_id FROM study_archives ORDER BY 1"

    module_function

    def study_ids(actor)
      ApplicationRecord.lease_connection.select_values(SQL, "Access::Scope", [ actor.id ]).map(&:to_i)
    end

    # 全体のアーカイブの画面の試験スコープ（Db::Scope の archives: true）。DB から削除した後は試験のロールと付与が残らないため、
    # 付与ではなくアーカイブの記録から求める
    def archive_study_ids
      ApplicationRecord.lease_connection.select_values(ARCHIVE_SQL, "Access::Scope").map(&:to_i)
    end
  end
end
