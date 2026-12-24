# frozen_string_literal: true

module Release
  # 公開のパッケージの受け渡し（DS-11 5.2・6 章）の置き場所と鍵。本番は UAT アカウントの KMS 非対称鍵（ECC_NIST_P256）で署名し、
  # 本番アカウントの S3（release-inbox）に置く（DS-01 10.7）。開発・テストは手元のフォルダと鍵ファイルを使う:
  #
  #   受け取り箱 … EDC_RELEASE_INBOX か config.x.release_inbox_root（開発 storage/release_inbox、テスト tmp/release_inbox_test）
  #   鍵         … EDC_RELEASE_KEYS か config.x.release_key_root（開発 storage/release_keys、テスト tmp/release_keys_test）
  #   結果の受け取り箱（UAT。本番が結果の知らせを置く。2026-12-13）… EDC_RELEASE_RESULTS か config.x.release_results_root
  #                （開発 storage/release_results、テスト tmp/release_results_test）
  #
  # 開発の UAT（localhost:3000）と本番環境（127.0.0.1:3001、EDC_ENVIRONMENT=production）は同じフォルダを使う（README）。
  # RAILS_ENV=production では、手元のフォルダ・鍵を使わない（指定がなければ止める）
  module Settings
    module_function

    def inbox_root = path("EDC_RELEASE_INBOX", :release_inbox_root)
    def key_root = path("EDC_RELEASE_KEYS", :release_key_root)
    def results_root = path("EDC_RELEASE_RESULTS", :release_results_root)

    def path(env_name, config_name)
      given = ENV[env_name].presence || Rails.configuration.x.public_send(config_name)
      raise KeyError, "#{env_name} か、S3・KMS の設定（DS-01 10.7）が要ります" if given.blank?

      Pathname(given).expand_path(Rails.root)
    end
  end
end
