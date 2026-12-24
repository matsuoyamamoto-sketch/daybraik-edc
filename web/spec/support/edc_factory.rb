# frozen_string_literal: true

# テストの準備のデータを作る（edc_app で、RLS の下で作る。各テストの終わりにトランザクションごと取り消す）。
# 業務のサービス（試験の作成・施設の追加など）がまだないものは、システム利用者の文脈で直接書く。
module EdcFactory
  PASSWORD = "Correct-Horse-9-Battery"

  def setup_scope(study_ids, &)
    Db::Scope.write(RequestContext.system(global_read: true), studies: study_ids, &)
  end

  def web_ctx(user, client_ip: "192.0.2.10", user_agent: "RSpec")
    RequestContext.web(actor: user, request_id: Edc::Ids.request_id, client_ip:, user_agent:)
  end

  def anon_ctx
    RequestContext.system(channel: "web", client_ip: "192.0.2.10", user_agent: "RSpec")
  end

  def sql_value(sql, *binds) = ApplicationRecord.lease_connection.select_value(sql, "spec", binds)

  def next_seq(name) = (@edc_seq ||= Hash.new(0))[name] += 1

  # 試験は setup の状態で作る（状態は終了・アーカイブの手続きの関数だけが変える。13_archive.sql）
  def create_study!(oid: nil, blinding: "double", category: "gcp")
    oid ||= "EX-#{format('%03d', next_seq(:study))}#{SecureRandom.alphanumeric(4).upcase}"
    id = sql_value("SELECT nextval(pg_get_serial_sequence('studies', 'id'))").to_i
    setup_scope([ id ]) do
      Study.create!(id:, oid:, name_ja: "架空試験 #{oid}", regulatory_category: category, blinding:,
                    retention_years: 15)
      sql_value("SELECT edc_create_study_partitions($1)", id)
      Study.find(id)
    end
  end

  def create_user!(login: nil, status: "active", password: PASSWORD, **attrs)
    login ||= "user#{next_seq(:user)}.#{SecureRandom.alphanumeric(6).downcase}"
    now = Time.current
    User.create!(login:, email: "#{login}@example.org", name_ja: "利用者 #{login}", status:, password:,
                 password_changed_at: now, activated_at: (status == "invited" ? nil : now),
                 identity_verified_at: now, identity_verified_by: User::SYSTEM_ID,
                 identity_verification_method: "staff_directory", **attrs)
  end

  # TOTP を登録済みにする。秘密鍵（Base32）を返す
  def enroll_totp!(user)
    secret = ROTP::Base32.random
    MfaCredential.create!(user_id: user.id, secret:, confirmed_at: Time.current)
    secret
  end

  def create_role!(study, code:, permissions:, site_scoped: false, blinded: nil, active: true)
    blinded = !permissions.include?("rand.unblinded_view") if blinded.nil?
    setup_scope([ study.id ]) do
      Role.create!(study_id: study.id, code:, name_ja: code, permissions:, site_scoped:, blinded:, active:)
    end
  end

  def create_global_role!(code:, permissions:)
    setup_scope([]) { Role.create!(study_id: nil, code:, name_ja: code, permissions:, blinded: true) }
  end

  # 標準の管理者権限（config/access/standard_global_roles.yml の今の環境の分）を DB に入れ、{ コード => Role } を返す
  def sync_global_roles!
    setup_scope([]) do
      Access::GlobalRoles.sync!
      Audit.flush!
      Role.where(study_id: nil, code: Access::GlobalRoles.for_env.map { _1["code"] }).index_by(&:code)
    end
  end

  # 本人の取り消されていない管理者権限のコード
  def global_role_codes(user)
    setup_scope([]) { RoleAssignment.active.where(user_id: user.id, study_id: nil).joins(:role).order("roles.code").pluck("roles.code") }
  end

  def grant!(user, role, study: role.study_id, site_id: nil)
    study_id = study.respond_to?(:id) ? study.id : study
    setup_scope(study_id ? [ study_id ] : []) do
      RoleAssignment.create!(user_id: user.id, study_id:, site_id:, role_id: role.id, granted_by: User::SYSTEM_ID)
    end
  end

  def revoke!(assignment)
    setup_scope([ assignment.study_id ].compact) do
      RoleAssignment.find(assignment.id).update!(revoked_at: Time.current, revoked_by: User::SYSTEM_ID,
                                                 revoke_reason: "テスト")
    end
  end

  # 試験の施設（準備中）。施設 ID（site_id。DB が id と同じ値を入れる）を返す
  def create_site!(study, code: nil)
    setup_scope([ study.id ]) do
      code ||= "S#{next_seq(:study_site)}"
      sql_value(<<~SQL.squish, study.id, code, "架空病院 #{next_seq(:site)}").to_i
        INSERT INTO study_sites (study_id, site_code, name_ja, status_changed_by, created_by, updated_by)
        VALUES ($1, $2, $3, 1, 1, 1) RETURNING site_id
      SQL
    end
  end

  # 全体の利用者の管理者（user.admin）
  def create_admin!(**attrs)
    admin = create_user!(**attrs)
    @edc_admin_role ||= create_global_role!(code: "USER_ADMIN_#{next_seq(:admin_role)}", permissions: %w[user.admin])
    grant!(admin, @edc_admin_role, study: nil)
    admin
  end

  # OAuth の認可・トークンの行（失効の確かめ用。Doorkeeper は MCP を作るときに入れる）。[認可の単位の ID, トークンの ID]
  def create_oauth_token!(user)
    uid = "claude-code-#{next_seq(:oauth_app)}#{SecureRandom.alphanumeric(4).downcase}"
    app_id = sql_value("INSERT INTO oauth_applications (name, uid, redirect_uri) VALUES ($1, $2, $3) RETURNING id",
                       "Claude Code", uid, "http://localhost:33418/callback").to_i
    # 期限は DB の時刻から（作成日時は DB の now()。テストが Ruby の時刻を過去に止めていても、期限が作成より前にならない）
    family_id = sql_value(<<~SQL.squish, user.id, app_id).to_i
      INSERT INTO oauth_grant_families (user_id, application_id, scopes, expires_at)
      VALUES ($1, $2, 'edc.read', now() + interval '7 days') RETURNING id
    SQL
    token_id = sql_value(<<~SQL.squish, user.id, app_id, family_id, SecureRandom.hex(32)).to_i
      INSERT INTO oauth_access_tokens (resource_owner_id, application_id, family_id, token, expires_in, resource)
      VALUES ($1, $2, $3, $4, 900, 'https://edc.example/mcp') RETURNING id
    SQL
    [ family_id, token_id ]
  end

  def oauth_revoked?(family_id, token_id)
    family = sql_value("SELECT revoke_reason FROM oauth_grant_families WHERE id = $1", family_id)
    token = sql_value("SELECT revoked_at IS NOT NULL FROM oauth_access_tokens WHERE id = $1", token_id)
    token ? family : nil
  end

  # セッションを直接作る（ログインの手順を通さないテスト用）。Cookie の値を返す
  def start_session!(user, now: Time.current)
    Db::Scope.write(anon_ctx, studies: []) { Identity::Sessions.start!(anon_ctx, User.lock.find(user.id), now:) }
  end

  # コミットの後に積まれたメールを送り、送ったメールを返す（{ to:, subject:, body: } の配列）
  # アーカイブのワーカー（16-2。終了の承認で積む。REPEATABLE READ と READ COMMITTED の 2 つのトランザクションを使う）は動かさない
  # （spec/requests/archive_build_spec.rb で Archives::Build を呼んで確かめる）
  def sent_mails
    perform_enqueued_jobs(except: Archives::BuildJob)
    ActionMailer::Base.deliveries.map { { to: _1.to.first, subject: _1.subject, body: _1.body.to_s } }
  end

  # メールの本文からリンクの値（token=…）を取り出す
  def token_in(mail) = mail[:body][/token=([A-Za-z0-9_-]+)/, 1]

  # 監査証跡・アクセスログを読む（全体の区画も読めるシステムの文脈）
  def audit_events(study_id, request_id: nil)
    Db::Scope.read(RequestContext.system(global_read: true), studies: [ study_id ]) do
      rel = AuditEvent.where(study_id:).order(:seq)
      rel = rel.where(request_id:) if request_id
      rel.to_a
    end
  end

  def access_logs(study_id: Study::GLOBAL_ID, request_id: nil)
    Db::Scope.read(RequestContext.system(global_read: true), studies: [ study_id ]) do
      rel = AccessLog.where(study_id:).order(:id)
      rel = rel.where(request_id:) if request_id
      rel.to_a
    end
  end
end
