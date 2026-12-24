# frozen_string_literal: true

module Exports
  # 出力のファイルのダウンロード（DS-12 7 章、決定 8）。DB の export_download が本人・期限・権限を確かめ、アクセスログ export_download を
  # 残して置き場所のキーを返す。Db::Scope.write の中で呼ぶ（規則に合わなければ ActiveRecord::StatementInvalid。呼ぶ側が Db::Errors で変える）
  #
  # 割付群の出力（15-8。DS-12 7.5）は非盲検の接続（Db::Scope.unblinded の中）で unblinded.export_download_assignments を呼ぶ
  # （盲検の export_download は割付群の出力を断る。DB は加えて監査証跡 export.download_unblinded を書く）
  #
  #   Exports::Download.key(job_id, file_name)                      # => 置き場所のキー
  #   Exports::Download.unblinded_key(scope.connection, job_id, file_name)
  module Download
    extend Db::Connection

    SQL = "SELECT export_download($1, $2)"
    UNBLINDED_SQL = "SELECT unblinded.export_download_assignments($1, $2)"

    module_function

    def key(job_id, file_name) = conn.select_value(SQL, "Exports", [ job_id, file_name ])
    def unblinded_key(connection, job_id, file_name) = connection.select_value(UNBLINDED_SQL, "Exports", [ job_id, file_name ])
  end
end
