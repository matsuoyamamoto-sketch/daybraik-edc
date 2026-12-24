# The test environment is used exclusively to run your application's
# test suite. You never need to work with it otherwise. Remember that
# your test database is "scratch space" for the test suite and is wiped
# and recreated between test runs. Don't rely on the data there!

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # While tests run files are not watched, reloading is not necessary.
  config.enable_reloading = false

  # Eager loading loads your entire application. When running a single test locally,
  # this is usually not necessary, and can slow down your test suite. However, it's
  # recommended that you enable it in continuous integration systems to ensure eager
  # loading is working properly before deploying your code.
  config.eager_load = ENV["CI"].present?

  # Configure public file server for tests with cache-control for performance.
  config.public_file_server.headers = { "cache-control" => "public, max-age=3600" }

  # Show full error reports.
  config.consider_all_requests_local = true
  config.cache_store = :null_store

  # Render exception templates for rescuable exceptions and raise for other exceptions.
  config.action_dispatch.show_exceptions = :rescuable

  # Disable request forgery protection in test environment.
  # 通しのテスト（実ブラウザ、DB edc_e2e）は本番と同じく CSRF を確かめる（画面からログインした後の古いトークンなどを見つけるため）
  config.action_controller.allow_forgery_protection = ENV["EDC_DB_NAME"] == "edc_e2e"

  # Tell Action Mailer not to deliver emails to the real world.
  # The :test delivery method accumulates sent emails in the
  # ActionMailer::Base.deliveries array.
  config.action_mailer.delivery_method = :test

  # メールはコミットの後に deliver_later で積む（Notify）。テストでは積んだジョブを確かめる
  config.active_job.queue_adapter = :test

  # 原本ファイル（DS-03 9 章）はテスト用のフォルダに置き、マルウェアの検査は省く
  config.x.file_store_root = Rails.root.join("tmp/storage_test")
  config.x.malware_scan = :stub

  # 公開のパッケージの受け渡し（DS-11 5.2・6 章）。テスト用のフォルダと鍵（通しのテストは EDC_RELEASE_INBOX・EDC_RELEASE_KEYS で分ける）
  config.x.release_inbox_root = Rails.root.join("tmp/release_inbox_test")
  config.x.release_key_root = Rails.root.join("tmp/release_keys_test")
  config.x.release_results_root = Rails.root.join("tmp/release_results_test")

  # 出力のファイル（DS-12 4.2）。テスト用のフォルダ（通しのテストは EDC_EXPORT_ROOT で分ける）
  config.x.export_root = Rails.root.join("tmp/exports_test")

  # アーカイブ（DS-13 7.2）。テスト用のフォルダ（通しのテストは EDC_ARCHIVE_ROOT で分ける）
  config.x.archive_root = Rails.root.join("tmp/archive_test")

  # Set host to be used by links generated in mailer templates.
  config.action_mailer.default_url_options = { host: "example.com" }

  # Print deprecation notices to the stderr.
  config.active_support.deprecation = :stderr

  # Raises error for missing translations.
  # config.i18n.raise_on_missing_translations = true

  # Annotate rendered view with file names.
  # config.action_view.annotate_rendered_view_with_filenames = true

  # Raise error when a before_action's only/except options reference missing actions.
  config.action_controller.raise_on_missing_callback_actions = true

  # EDC: テスト専用の Active Record Encryption の鍵（TOTP の秘密鍵の暗号化。DS-02 5 章）。
  # テストの DB にしか使わない固定値。開発は credentials、本番は KMS（Secrets Manager）から渡す
  config.active_record.encryption.primary_key = "test-only-primary-key-0000000000"
  config.active_record.encryption.deterministic_key = "test-only-deterministic-key-0000"
  config.active_record.encryption.key_derivation_salt = "test-only-key-derivation-salt-00"

  # EDC: 訳がなければエラーにする（日本語と英語の両方をそろえる。URS-I18N-001）
  config.i18n.raise_on_missing_translations = true
end
