# frozen_string_literal: true

# 施設（DS-04）のテストの準備
module SiteHelpers
  REASON = "施設の一括登録（テスト）"

  # 試験の施設の担当（site.manage）。施設を限らない付与
  def site_manager!(study, permissions: %w[study.read site.manage])
    user = create_user!
    @site_roles ||= {}
    role = @site_roles[[ study.id, permissions ]] ||= create_role!(study, code: "SITE_MGR_#{next_seq(:site_role)}", permissions:)
    grant!(user, role)
    user
  end

  # 試験の管理者への知らせを受け取る人（alert.receive。2026-12-16 に change.approve から名前を変えた。申請は決められない）
  def alert_receiver!(study) = site_manager!(study, permissions: %w[study.read alert.receive])

  # 施設を限った付与（form.sign を持つ責任医師、又は study.read だけの施設の人）
  def site_user!(study, site_id, permissions: %w[study.read form.sign])
    user = create_user!
    @site_scoped_roles ||= {}
    role = @site_scoped_roles[[ study.id, permissions ]] ||=
      create_role!(study, code: "SITE_USER_#{next_seq(:site_role)}", permissions:, site_scoped: true)
    grant!(user, role, site_id:)
    user
  end

  def pi!(study, site_id) = site_user!(study, site_id)

  def bulk_plan(ctx, study, rows)
    Db::Scope.read(ctx, studies: [ study.id ]) { Sites::BulkPlan.build(ctx, study: study.id, rows:) }
  end

  # plan を計算して適用する（Result を返す）
  def apply_bulk(ctx, study, rows, reason: REASON, source: { "kind" => "csv", "file_name" => "sites.csv" }, digest: nil)
    digest ||= bulk_plan(ctx, study, rows).digest
    Sites::ApplyBulk.call(ctx, study: study.id, rows:, change_reason: reason, plan_digest: digest, source:)
  end

  def apply_bulk!(ctx, study, rows, **)
    result = apply_bulk(ctx, study, rows, **)
    raise "適用できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  def study_site(study, code)
    Db::Scope.read(RequestContext.system(global_read: true), studies: [ study.id ]) do
      StudySite.find_by(study_id: study.id, site_code: code)
    end
  end

  # DB の環境（edc_environment）とアプリの環境を一時的に変える（本番の MCP の効果 request を試す）。
  # edc_app は環境の表を変えられないため、migrator の接続で書き換えてコミットし、終わったら戻す
  def with_edc_env(env)
    cfg = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: "migrator").configuration_hash
    conn = PG.connect(host: cfg[:host], port: cfg[:port], dbname: cfg[:database], user: cfg[:username], password: cfg[:password].presence)
    conn.exec("SET ROLE edc_owner")
    old = conn.exec("SELECT env FROM edc_environment").getvalue(0, 0)
    conn.exec_params("UPDATE edc_environment SET env = $1", [ env ])
    old_memo = Mcp::Settings.instance_variable_get(:@env)
    Mcp::Settings.instance_variable_set(:@env, env)
    reset_mcp_caches
    yield
  ensure
    conn&.exec_params("UPDATE edc_environment SET env = $1", [ old ]) if old
    conn&.close
    Mcp::Settings.instance_variable_set(:@env, old_memo)
    reset_mcp_caches
  end

  # 環境で変わるもの（ツールの定義と効果、SDK のサーバ、保護リソースのメタデータ）の覚えを捨てる
  def reset_mcp_caches
    Mcp::Policy.instance_variable_set(:@tools, nil)
    Mcp::Dispatcher.instance_variable_set(:@validators, nil)
    %i[@transport @tool_classes @metadata].each { Mcp::Endpoint.instance_variable_set(_1, nil) }
  end
end

RSpec.configure do |config|
  config.include SiteHelpers
end
