# frozen_string_literal: true

# 環境を DB に入れる（DS-05 2 章: DB は 1 行の表 edc_environment で環境を知る。行がなければ本番とみなす＝安全側）。
# 下書き・UAT 版（DS-03・DS-11）、テスト症例（DS-05）などは、この値で DB が可否を決める。
#
# - 環境変数 EDC_ENVIRONMENT（dev / uat / production）で決める。
# - 開発・テスト（RAILS_ENV が development・test）で指定がなければ dev。
# - それ以外（RAILS_ENV=production）は指定が必須（UAT と本番を取り違えないため、既定値を置かない）。
class SetEdcEnvironment < ActiveRecord::Migration[8.1]
  ENVIRONMENTS = %w[dev uat production].freeze

  def up
    env = ENV["EDC_ENVIRONMENT"].presence || (Rails.env.local? ? "dev" : nil)
    raise "環境変数 EDC_ENVIRONMENT（uat / production）を指定してください" if env.nil?
    raise "EDC_ENVIRONMENT は #{ENVIRONMENTS.join(' / ')} のどれかです: #{env}" unless ENVIRONMENTS.include?(env)

    execute(<<~SQL.squish)
      INSERT INTO edc_environment (singleton, env) VALUES (true, #{connection.quote(env)})
      ON CONFLICT (singleton) DO UPDATE SET env = EXCLUDED.env, set_at = now()
    SQL
  end

  def down
    execute("DELETE FROM edc_environment")
  end
end
