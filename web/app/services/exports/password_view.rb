# frozen_string_literal: true

module Exports
  # 出力の zip のパスワードの表示（DS-12 7.7）。DB の export_password が本人・期限・権限をダウンロードと同じ規則で確かめ、アクセスログ
  # export_password を残して暗号化した値を返す。Db::Scope.write の中で呼ぶ（規則に合わなければ ActiveRecord::StatementInvalid）。
  # 割付群の出力（15-8）は非盲検の接続（Db::Scope.unblinded の中）で unblinded.export_password_assignments を呼ぶ
  #
  #   Exports::PasswordView.call(job_id)                      # => パスワード
  #   Exports::PasswordView.unblinded(scope.connection, job_id)
  module PasswordView
    extend Db::Connection

    SQL = "SELECT export_password($1)"
    UNBLINDED_SQL = "SELECT unblinded.export_password_assignments($1)"

    module_function

    def call(job_id) = Password.decrypt(conn.select_value(SQL, "Exports", [ job_id ]))
    def unblinded(connection, job_id) = Password.decrypt(connection.select_value(UNBLINDED_SQL, "Exports", [ job_id ]))
  end
end
