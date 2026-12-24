# This file is copied to spec/ when you run 'rails generate rspec:install'
require 'spec_helper'
ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
# Prevent database truncation if the environment is production
abort("The Rails environment is running in production mode!") if Rails.env.production?
require 'rspec/rails'
require 'inertia_rails/rspec'

# EDC: テストの DB は詳細設計の DDL から作る（Rails のスキーマのダンプは使わない。config/database.yml）。
# DDL が DB を作った後に変わっていたら止める（RAILS_ENV=test bin/rails edc:db:rebuild で作り直す）
if (reason = Edc::Ddl.stale_reason(ApplicationRecord.lease_connection))
  abort "テストの DB が古いです: #{reason}"
end

# 非盲検の処理（Db::Scope.unblinded）は、テストのトランザクションの中のデータが見えるよう主の接続の SET LOCAL ROLE で試す
# （config/database.yml の unblinded。付与はローカルの edc:db:bootstrap が入れる）
Rails.configuration.x.unblinded_via_set_role = true
unless ApplicationRecord.lease_connection.select_value("SELECT pg_has_role('edc_app', 'edc_unblinded', 'SET')")
  abort "edc_app が SET ROLE edc_unblinded できません。bin/rails edc:db:bootstrap を流してください（RSpec の非盲検の処理に要る）"
end

Rails.root.glob('spec/support/**/*.rb').sort_by(&:to_s).each { |f| require f }

RSpec.configure do |config|
  # 各テストを 1 つのトランザクションで囲み、最後に取り消す（edc_app には DELETE がないため、消して戻す方式は使えない）。
  # 接続は本番と同じ edc_app（RLS・権限が効く）。フィクスチャは使わない（DELETE・トリガの無効化が要るため）
  config.use_transactional_fixtures = true

  config.include ActiveSupport::Testing::TimeHelpers
  config.include ActiveJob::TestHelper
  config.include EdcFactory

  # 流量の上限（DS-02 2 章）はテストでも効かせる。数は DB（RateLimitStore）にあり、例のトランザクションごと戻る
  config.before { ActionMailer::Base.deliveries.clear }
  config.after { Current.reset }
  # 要求の中で変えた言語（ログインした人の言語・CRF 見本の言語。I18n.locale はスレッドに残る）が、後の例に残らないようにする
  # （2026-12-20、OQ-SB-04 の英語の PDF の後に、日本語を前提にする例が落ちる順番があった）
  config.after { I18n.locale = I18n.default_locale }

  # Filter lines from Rails gems in backtraces.
  config.filter_rails_from_backtrace!
end
