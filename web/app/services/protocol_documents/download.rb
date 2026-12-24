# frozen_string_literal: true

module ProtocolDocuments
  # プロトコル原本の取り出し（DS-03 9 章）の DB の呼び出し。lookup は URL のトークンの SHA-256 から持ち主と試験を引く（システムの
  # 文脈の Db::Scope.read の中で呼ぶ）。redeem はその利用者の文脈の Db::Scope.write の中で、使った印・アクセスログ protocol_download・
  # study.read と原本の状態を確かめて原本の行を返す（規則に合わなければ ActiveRecord::StatementInvalid）
  #
  #   ProtocolDocuments::Download.lookup(digest)  # => [user_id, study_id] か nil
  #   ProtocolDocuments::Download.redeem(digest)  # => ('storage_key', 'file_name', 'content_type', 'sha256')
  module Download
    extend Db::Connection

    LOOKUP_SQL = "SELECT user_id, study_id FROM protocol_download_lookup(decode($1, 'hex'))"
    REDEEM_SQL = "SELECT storage_key, file_name, content_type, sha256 FROM protocol_download_redeem(decode($1, 'hex'))"

    module_function

    def lookup(digest) = conn.select_rows(LOOKUP_SQL, "ProtocolFiles", [ digest ]).first
    def redeem(digest) = conn.select_one(REDEEM_SQL, "ProtocolFiles", [ digest ])
  end
end
