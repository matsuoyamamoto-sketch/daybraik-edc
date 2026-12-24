# frozen_string_literal: true

module Release
  # UAT の結果の受け取り箱（DS-11 9 章。2026-12-13 のユーザーの選択で決定 10 を変更）。本番が承認・却下（又は取り込めなかった）の
  # 結果の知らせ（Release::ResultNotice）を置き、UAT のシステムが読んで記録する。本番から UAT への片方向の受け渡し。
  # AWS では UAT アカウントの S3（本番のロールに書き込みだけを許す。DS-01 10.7）。手元（開発・テスト）は
  # Release::Settings.results_root のフォルダ（形は Release::Box）:
  #   incoming/<試験 OID>/<パッケージ ID>.edcres   … 本番が置く
  #   processed/… / failed/…（理由は .error.txt）  … UAT が記録に使ったもの / 使えなかったもの
  module ResultBox
    EXT = ".edcres"
    BOX = Box.new(ext: EXT, bucket_env: "EDC_RELEASE_RESULTS_BUCKET") { Settings.results_root }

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
