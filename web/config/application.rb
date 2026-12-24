require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

# EDC の共通の部品（DDL の読み込み・ID・ミドルウェア）。起動の前に要るため、自動読み込みではなく require する
require_relative "../lib/edc"
# spec の検証エンジン（DS-03 4 章）。bin/spec_lint からも Rails なしで使うため、自動読み込みの外に置く
require_relative "../lib/edc_spec"

module Edc
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks edc edc_spec])

    # 時刻は UTC で保存し、表示は利用者のタイムゾーン（DS-01 9 章）
    config.time_zone = "UTC"
    config.active_record.default_timezone = :utc

    # 画面の言語は日本語を既定とし、英語に切り替えられる（DS-01 9 章、URS-I18N-001）
    config.i18n.default_locale = :ja
    config.i18n.available_locales = %i[ja en]

    # スキーマは DDL から作る。Rails のダンプは権限と所有者を落とすため使わない（config/database.yml）
    config.active_record.dump_schema_after_migration = false

    # ジョブのキュー（DS-01 10.6）。本番・UAT は DB に置く Solid Queue（bin/jobs が流す）。開発は今までどおりプロセスの中で流し、
    # EDC_JOB_QUEUE=solid_queue でキューを試せる
    config.active_job.queue_adapter = :solid_queue if ENV["EDC_JOB_QUEUE"] == "solid_queue"
    config.solid_queue.connects_to = { database: { writing: :queue } }
    config.solid_queue.preserve_finished_jobs = false # 終わったジョブの行（引数）を残さない
    config.solid_queue.shutdown_timeout = 25.seconds  # 止めるとき、これを過ぎたジョブは待ちに戻る（ECS の stopTimeout はこれより長く）
    config.action_mailer.deliver_later_queue_name = :mailers

    # 要求 ID は req_ ＋ ULID（DS-01 2 章）。Rails の X-Request-Id の処理の前に入れる
    config.middleware.insert_before ActionDispatch::RequestId, Edc::RequestIdMiddleware

    # Don't generate system test files.
    config.generators.system_tests = nil
  end
end
