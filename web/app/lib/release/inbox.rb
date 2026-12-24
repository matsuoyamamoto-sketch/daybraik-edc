# frozen_string_literal: true

module Release
  # 本番の release-inbox（DS-11 5.2・6 章）。本番は本番アカウントの S3（UAT のロールに書き込みだけを許す。DS-01 10.7）。
  # 手元（開発・テスト）は Release::Settings.inbox_root のフォルダ（形は Release::Box）:
  #   incoming/<試験 OID>/<パッケージ ID>.edcpkg   … UAT が置く（同じ名前があれば置き直さない）
  #   processed/…  … 本番が取り込みに使ったもの（取り込みの前に移す。2 つのワーカーが同じものを取り込まない）
  #   failed/…     … 取り込めなかったもの（理由は同じ名前の .error.txt）
  #
  #   key = Release::Inbox.put(oid, package_no, bytes)   # => "incoming/OID/pkg_….edcpkg"（あれば置かずに同じキー）
  #   Release::Inbox.read(key) / Release::Inbox.pending / Release::Inbox.claim(key) / Release::Inbox.fail!(key, message)
  module Inbox
    Error = Box::Error
    OID = Box::OID
    PACKAGE = Box::PACKAGE
    EXT = ".edcpkg"
    BOX = Box.new(ext: EXT, bucket_env: "EDC_RELEASE_INBOX_BUCKET") { Settings.inbox_root }

    module_function

    def root = BOX.root
    def key_for(...) = BOX.key_for(...)
    def path(key) = BOX.path(key)
    def exist?(key) = BOX.exist?(key)
    def read(key) = BOX.read(key)
    def put(...) = BOX.put(...)
    def pending(...) = BOX.pending(...)
    def claim(key) = BOX.claim(key)
    def fail!(key, message) = BOX.fail!(key, message)
  end
end
