# frozen_string_literal: true

# 例の spec（../spec/examples/sample_study.yaml）の試験を UAT に展開し、登録中の施設・付与・症例を作る（ローカル専用）。
# 開発の画面を試すデータ（edc:dev:seed の DEMO-003）と、実ブラウザの通しのテストの準備（edc:e2e:prepare）が使う。
# 試験の作成と付与はシステム利用者の文脈で直接書き（テストの準備と同じ）、spec の取り込み・UAT 展開・施設・症例・保存はサービスを通す
module EdcDemoStudy
  module_function

  SAMPLE_SPEC = Rails.root.join("../spec/examples/sample_study.yaml")

  def sys(ids, &) = Db::Scope.write(RequestContext.system(global_read: true), studies: ids, &)

  def web(user) = RequestContext.web(actor: user, request_id: Edc::Ids.request_id, client_ip: "127.0.0.1", user_agent: "edc-demo")

  # 開発の架空の利用者（あればパスワードと TOTP を作り直す）。[User, パスワード, TOTP の鍵]（edc:dev:seed・edc:dev:prodsim）
  def demo_user!(login, name)
    now = Time.current
    password = "Demo-#{SecureRandom.alphanumeric(12)}"
    secret = ROTP::Base32.random
    user = User.find_by_login(login)
    sys([]) do
      if user
        user.update!(password:, password_changed_at: now, failed_attempts: 0, locked_at: nil, lock_reason: nil,
                     status: "active", disabled_at: nil, disabled_reason: nil, mfa_reenroll_required: false)
        MfaCredential.where(user_id: user.id, disabled_at: nil).find_each { _1.update!(disabled_at: now, disable_reason: "reenrolled") }
      else
        user = User.create!(login:, email: "#{login}@example.org", name_ja: name, status: "active", password:,
                            password_changed_at: now, activated_at: now, identity_verified_at: now,
                            identity_verified_by: User::SYSTEM_ID, identity_verification_method: "other",
                            identity_verification_note: "開発用の架空の利用者")
      end
      MfaCredential.create!(user_id: user.id, secret:, confirmed_at: now)
    end
    remember_password(login, password)
    [ user, password, secret ]
  end

  # 開発だけのページ（/dev/login）に出す控え
  def remember_password(login, password)
    return unless Rails.env.development?

    require Rails.root.join("../devenv/dev_pages")
    DevPages.remember(login, password)
  end

  def print_logins(users)
    users.each do |user, password, secret|
      totp = ROTP::TOTP.new(secret, issuer: Identity::Settings.totp_issuer)
      puts <<~TEXT

        ログイン ID: #{user.login}
          パスワード:  #{password}
          認証アプリに登録する URI: #{totp.provisioning_uri(user.login)}
          今の確認コード: #{totp.now}（30 秒ごとに変わる。認証アプリがなければ bin/rails edc:dev:otp LOGIN=#{user.login}）
      TEXT
    end
  end

  def ok!(result)
    raise "準備できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  # 試験を作り、dm に spec の取り込みと UAT 展開の付与を付け、例の spec（study.oid を書き換える）を取り込んで UAT に展開する。
  # 展開で spec のロールが試験に写される（DS-11 7.3）
  # 例の spec には AI 生成の印（origin: ai）の項目があるため、展開の前に lead（データマネジメント責任者）がレビューする（DS-03 決定 14）
  # regulatory_category は試験の規制区分（spec の study.regulatory_category と同じにする。取り込みは違えば断る）
  def create_study!(oid:, name:, dm:, lead:, yaml: nil, regulatory_category: "gcp")
    conn = ApplicationRecord.lease_connection
    id = conn.select_value("SELECT nextval(pg_get_serial_sequence('studies', 'id'))").to_i
    sys([ id ]) do
      Study.create!(id:, oid:, name_ja: name, regulatory_category:, blinding: "double", retention_years: 15)
      conn.select_value("SELECT edc_create_study_partitions($1)", "demo", [ id ])
    end
    grant!(id, dm, "DM", permissions: %w[study.read spec.define release.request])
    grant!(id, lead, "LEAD_DM", permissions: %w[study.read spec.review]) # 展開で spec の LEAD_DM の権限になる
    yaml = (yaml || SAMPLE_SPEC.read).sub(/^  oid: EXAMPLE-001$/, "  oid: #{oid}")
    args = { spec_yaml: yaml, base_revision: nil, change_reason: "画面の確認の準備（例の spec）", source_documents: [] }
    plan = Db::Scope.read(web(dm), studies: [ id ]) { StudyBuild::PlanSpec.build(web(dm), study: id, **args) }
    draft = ok!(StudyBuild::ApplySpec.call(web(dm), study: id, plan_digest: plan.digest, **args))
    ok!(StudyBuild::RecordReview.call(web(lead), study: id, revision: draft.seq, keys: :all, comment: "画面の確認の準備"))
    ok!(Release::DeployUat.call(web(dm), study: id, draft: draft.id, note: "画面の確認の準備の UAT 展開"))
    sys([ id ]) { Study.find(id) }
  end

  # 下書きに改訂を 1 つ足す（画面の取り込みと同じ経路）。yaml は書き換えた spec。作った改訂を返す
  def revise_spec!(study_id, dm, yaml, reason)
    base = sys([ study_id ]) { StudyVersion.latest_draft(study_id).seq }
    args = { spec_yaml: yaml, base_revision: base, change_reason: reason, source_documents: [] }
    plan = Db::Scope.read(web(dm), studies: [ study_id ]) { StudyBuild::PlanSpec.build(web(dm), study: study_id, **args) }
    ok!(StudyBuild::ApplySpec.call(web(dm), study: study_id, plan_digest: plan.digest, **args))
  end

  # AI 支援の改訂を 1 つ足す（Claude Code が MCP の spec_plan → spec_apply で作るのと同じ経路。AI 支援・未レビューになる）。作った改訂を返す
  def ai_revise_spec!(study_id, user, yaml, reason)
    mcp = RequestContext.mcp(actor: user, request_id: Edc::Ids.request_id, client_ip: "127.0.0.1", user_agent: "edc-demo")
    base = sys([ study_id ]) { StudyVersion.latest_draft(study_id)&.seq }
    input = { "spec_yaml" => yaml, "base_revision" => base, "change_reason" => reason, "source_documents" => [] }
    row = Db::Scope.write(mcp, studies: [ study_id ]) do
      built = StudyBuild::PlanSpec.build(mcp, study: study_id, **input.transform_keys(&:to_sym))
      raise "AI の改訂の plan にエラーがあります: #{built.errors.map(&:to_h)}" unless built.applicable?

      Mcp::PlanStore.create!(study_id:, tool: "spec_plan", input:, base: Mcp::Tools::SpecPlan.base(built), changes: built.change_rows,
                             validation: Mcp::Tools::SpecPlan.validation(built), applicable: true, client: "edc-demo")
    end
    ok!(StudyBuild::ApplySpec.call(mcp, study: study_id, plan_digest: row.base["plan_digest"], **input.transform_keys(&:to_sym)) do
      Mcp::PlanStore.apply!(study_id, row.number, row.digest)
    end)
  end

  # AI の利用者の一括（Claude Code が MCP の user_plan → user_apply で行うのと同じ経路。UAT・開発）。新しい人は本人確認待ちに入る
  # （DS-02 9.2。2026-12-19）。適用した plan を返す
  def ai_user_bulk!(study_id, user, rows, reason)
    mcp = RequestContext.mcp(actor: user, request_id: Edc::Ids.request_id, client_ip: "127.0.0.1", user_agent: "edc-demo")
    row = Db::Scope.write(mcp, studies: [ study_id ]) do
      built = Users::BulkPlan.build(mcp, study: study_id, rows:)
      raise "AI の利用者の一括の plan にエラーがあります: #{built.errors.map(&:to_h)}" unless built.applicable?

      Mcp::PlanStore.create!(study_id:, tool: "user_plan", input: { "rows" => rows, "change_reason" => reason }, base: { "plan_digest" => built.digest },
                             changes: built.changes, validation: Mcp::Tools::SitePlan.validation(built), applicable: true, client: "edc-demo")
    end
    ok!(Users::ApplyBulk.call(mcp, study: study_id, rows:, change_reason: reason, plan_digest: row.base["plan_digest"], plan_id: row.number) do
      Mcp::PlanStore.apply!(study_id, row.number, row.digest)
    end)
    row
  end

  # 例の spec に AI が足したチェック（体重のソフトレンジ）を入れた spec（AI の変更とレビューの見本。差し戻しを試せる）
  def with_ai_weight_check(yaml)
    check = <<~YAML.gsub(/^/, "  ")
      - oid: EC.VS.004
        name: {ja: 体重のソフトレンジ, en: Weight soft range}
        category: range
        target: VS.WEIGHT
        assert: "VS.WEIGHT >= 30 and VS.WEIGHT <= 150"
        message: {ja: 体重が想定範囲（30-150 kg）外です。ご確認ください。, en: Weight is outside 30-150 kg. Please verify.}
        tests:
          - {data: {VS.WEIGHT: 60.0}, expect: pass}
          - {data: {VS.WEIGHT: 180.0}, expect: fail}

    YAML
    yaml.sub("  - oid: EC.AE.001\n", "#{check}  - oid: EC.AE.001\n")
  end

  # ロールの付与（ロールがなければ permissions で作る。spec の展開の前の DM・データマネジメント責任者だけ）
  def grant!(study_id, user, code, site_id = nil, permissions: nil)
    sys([ study_id ]) do
      role = Role.find_by(study_id:, code:) || Role.create!(study_id:, code:, name_ja: code, permissions:, site_scoped: false, blinded: true)
      RoleAssignment.find_or_create_by!(user_id: user.id, study_id:, site_id:, role_id: role.id, revoked_at: nil) do |ra|
        ra.granted_by = User::SYSTEM_ID
      end
    end
  end

  # 施設を足し、責任医師（pi）を付けて登録中にする（審査委員会の承認・実施医療機関の長の許可・PI、GCP の試験は契約も要る）。StudySite を返す
  def enrolling_site!(study_id, dm, code, name, pi)
    bulk = lambda do |rows|
      ctx = web(dm)
      digest = Db::Scope.read(ctx, studies: [ study_id ]) { Sites::BulkPlan.build(ctx, study: study_id, rows:).digest }
      ok!(Sites::ApplyBulk.call(ctx, study: study_id, rows:, change_reason: "画面の確認の準備の施設", plan_digest: digest,
                                     source: { "kind" => "csv", "file_name" => "demo.csv" }))
    end
    bulk.call([ { "site" => code, "name" => { "ja" => name } } ])
    site = sys([ study_id ]) { StudySite.find_by!(study_id:, site_code: code) }
    grant!(study_id, pi, "PI", site.site_id)
    bulk.call([ { "site" => code, "status" => "enrolling", "irb_approved" => true, "head_approved" => true,
                  "contract_signed" => true } ])
    site
  end

  # UAT 用の施設 T01〜T03（試験の作成と同じ名前。Studies::Create::UAT_SITES）を足し、テスト用の役（DS-01 5.7）をすぐ試せるようにする
  # （2026-12-20 のユーザーの依頼。seed は試験を直接書くため、試験の作成が作る T01〜T03 がなかった）。T01 は dm のテスト用の役の PI
  # （施設の登録開始の責任医師に数える）を置いて登録中にし、UAT の版があれば dm のテスト用の役の CRC で症例を subjects 例登録する。
  # T02・T03 は準備中のまま。T01 があれば何もしない（何度流してもよい）
  def uat_test_sites!(study_id, dm, subjects: 2)
    return if sys([ study_id ]) { StudySite.exists?(study_id:, site_code: "T01") }

    bulk = lambda do |rows|
      ctx = web(dm)
      digest = Db::Scope.read(ctx, studies: [ study_id ]) { Sites::BulkPlan.build(ctx, study: study_id, rows:).digest }
      ok!(Sites::ApplyBulk.call(ctx, study: study_id, rows:, change_reason: "テスト用の役の確認の準備の UAT 用の施設", plan_digest: digest,
                                     source: { "kind" => "csv", "file_name" => "demo.csv" }))
    end
    bulk.call(Studies::Create::UAT_SITES.map { { "site" => _1, "name" => { "ja" => "テスト施設 #{_1}", "en" => "Test Site #{_1}" } } })
    t01 = sys([ study_id ]) { StudySite.find_by!(study_id:, site_code: "T01") }
    test_role = lambda do |code|
      sys([ study_id ]) do
        RoleAssignment.create!(user_id: dm.id, study_id:, site_id: t01.site_id, role_id: Role.find_by!(study_id:, code:).id, test: true,
                               granted_by: dm.id)
      end
    end
    test_role.call("PI")
    bulk.call([ { "site" => "T01", "status" => "enrolling", "irb_approved" => true, "head_approved" => true, "contract_signed" => true } ])
    return unless sys([ study_id ]) { StudyVersion.exists?(study_id:, kind: "uat") }

    ctx = RequestContext.web(actor: dm, request_id: Edc::Ids.request_id, client_ip: "127.0.0.1", user_agent: "edc-demo",
                             test_assignment_id: test_role.call("CRC").id)
    subjects.times { ok!(Subjects::Register.call(ctx, study: study_id, study_site: t01.id)) }
  end

  def register!(study_id, user, study_site) = ok!(Subjects::Register.call(web(user), study: study_id, study_site: study_site.id))

  def open_event!(study_id, user, subject, event_oid)
    ok!(Subjects::OpenEvent.call(web(user), study: study_id, subject: subject.id, event_oid:))
  end

  # 登録で開いた随時記録（種類が log の Visit。Subjects::Register が開く）
  def log_event(subject, event_oid = "LOG")
    Db::Scope.read(RequestContext.system(global_read: true), studies: [ subject.study_id ]) do
      EventInstance.find_by!(study_id: subject.study_id, subject_id: subject.id, event_oid:, repeat_no: 1)
    end
  end

  def save_form!(study_id, user, event_instance, form_oid, rows, complete: false)
    ok!(DataCapture::SaveForm.call(web(user), study: study_id, event_instance: event_instance.id, form_oid:, lock_version: nil,
                                              complete:, rows:))
  end

  # 割り付けられる症例（DS-09。例の spec の最小化法: 同意・背景・適格性・ECOG を入力完了、組み入れ済み、割付の Visit RAND を開始）。
  # 割付そのもの（群の決定）は画面で責任医師がする。症例を返す。cohort: 群ごとの割付（DEMO-005）の群の項目 DMCOHORT の値
  # （dm_complete: false で患者背景を一時保存のままにする。群が決まらない症例）
  def ready_subject!(study_id, user, study_site, ecog: "0", sex: "M", birth: "1960-04-01", cohort: nil, dm_complete: true)
    day = Time.current.in_time_zone(study_site.timezone).to_date.iso8601
    row = ->(group, values) { { group => [ { "row_no" => 1, "values" => values.transform_values { { "value" => _1 } } } ] } }
    subject = register!(study_id, user, study_site)
    scr = open_event!(study_id, user, subject, "SCR")
    save_form!(study_id, user, scr, "IC", row.call("IC_MAIN", "DSSTDAT" => day), complete: true)
    dm = { "BRTHDAT" => birth, "SEX" => sex }.merge(cohort ? { "DMCOHORT" => cohort } : {})
    save_form!(study_id, user, scr, "DM", row.call("DM_MAIN", dm), complete: dm_complete)
    save_form!(study_id, user, scr, "IE", row.call("IE_MAIN", "IEYN" => "Y"), complete: true)
    save_form!(study_id, user, scr, "ECOG", row.call("ECOG_MAIN", "RSDAT" => day, "ECOG101" => ecog), complete: true)
    current = sys([ study_id ]) { Subject.find_by!(study_id:, id: subject.id) }
    ok!(Subjects::ChangeStatus.call(web(user), study: study_id, subject: current, lock_version: current.lock_version, to: "enrolled",
                                               date: day, reason: "適格性を確認（画面の確認の準備）"))
    open_event!(study_id, user, subject, "RAND")
    subject
  end

  # 架空のプロトコルの原本（開いて読める PDF。サーバの Chromium で作る）
  def protocol_pdf(study)
    h = ->(v) { ERB::Util.html_escape(v.is_a?(Hash) ? v["ja"] || v["en"] : v) }
    Documents::Pdf.render(<<~HTML)
      <!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><title>#{h.(study['oid'])}</title>
      <style>@page { size: A4; margin: 25mm; } h1 { font-size: 18pt; }</style></head><body>
      <h1>架空のプロトコル（開発用）</h1><p>#{h.(study['oid'])} #{h.(study['name'])}</p><p>版 #{h.(study.dig('protocol', 'version'))}</p>
      <p>画面を試すための見本です。実際の研究のプロトコルではありません。</p></body></html>
    HTML
  end

  # 公開の申請の前提条件（DS-11 5.1）を満たす: 最新の UAT 版のもとの下書きの AI 支援要素のレビュー（lead）、プロトコルの原本
  # （架空の PDF。開発・テストは検査を省いて検査済み）、最新の UAT 版の試行（テスト症例がなければ評価 0 件・不一致 0 件）
  def release_ready!(study_id, dm, lead)
    uat, needs_review, has_doc = sys([ study_id ]) do
      uat = StudyVersion.where(study_id:, kind: "uat").order(seq: :desc).first or raise "UAT 版がありません"
      pv = uat.spec_json.dig("study", "protocol", "version")
      [ uat, SpecElementReviewStatus.where(study_id:, version_id: uat.based_on_id, needs_review: true).exists?,
        ProtocolDocument.where(study_id:, doc_kind: "protocol", protocol_version: pv, scan_status: "clean", withdrawn_at: nil).exists? ]
    end
    if needs_review
      draft = sys([ study_id ]) { StudyVersion.find_by!(study_id:, id: uat.based_on_id) }
      ok!(StudyBuild::RecordReview.call(web(lead), study: study_id, revision: draft.seq, keys: :all, comment: "画面の確認の準備"))
    end
    unless has_doc
      pv = uat.spec_json.dig("study", "protocol", "version")
      ok!(ProtocolDocuments::Upload.call(web(dm), study: study_id, doc_kind: "protocol", protocol_version: pv,
                                                  file_name: "protocol_#{pv}.pdf", bytes: protocol_pdf(uat.spec_json["study"])))
    end
    Db::Scope.write(web(dm), studies: [ study_id ]) do
      index = Checks::Engine.current_index(study_id) or raise "チェックの定義がありません"
      subjects = Subject.where(study_id:, is_test: true).to_a
      Checks::Trial.run!(study_id:, subjects:, checks: index.checks.select(&:active), index:, scope: {})
    end
    uat
  end

  # ---------------------------------------------------------------- バッジの確認用の試験（DEMO-004）
  # 2026-12-15 のユーザーの依頼「バッチ確認用に 10 症例くらいある程度データの入った試験作ってほしい」。例の spec の割付の Visit（RAND）を
  # フォームなし（forms: []。DS-03 7.1）にして、症例一覧の Visit のバッジ（完了・入力中・未入力・クエリあり・割付待ち）、予定の印
  # （期限切れ・入力待ち・実施できる・もうすぐ・予定日未定）と症例の状態を一通り見られるようにする。
  # 今日の日付の症例は画面と同じ経路で作り、過去の登録日・割付日が要る症例は UAT のテストデータ（DataCapture::TestData。テスト症例
  # TEST-…）で作ってから、値は画面と同じ経路（SaveForm）で入れる（DB は登録日・割付日を今日にしか入れないため）
  BADGE_SPEC_RAND = "    visitnum: 2\n    forms: [VS]\n"

  def badge_spec_yaml
    yaml = SAMPLE_SPEC.read
    raise "例の spec の割付の Visit の forms が見つかりません" unless yaml.scan(BADGE_SPEC_RAND).size == 1

    yaml.sub(BADGE_SPEC_RAND, "    visitnum: 2\n    forms: []   # 割付の Visit にフォームなし（DEMO-004。DS-03 7.1）\n")
  end

  def event_of(study_id, subject, event_oid, repeat_no = 1)
    sys([ study_id ]) { EventInstance.find_by!(study_id:, subject_id: subject.id, event_oid:, repeat_no:) }
  end

  def one_row(group, values) = { group => [ { "row_no" => 1, "values" => values.transform_values { { "value" => _1 } } } ] }

  def badge_study!(oid:, dm:, lead:, crc:, pi:, mon:)
    study = create_study!(oid:, name: "架空試験 #{oid}（バッジの確認用。割付の Visit にフォームなし）", dm:, lead:, yaml: badge_spec_yaml)
    id = study.id
    grant!(id, lead, "LEAD_DM")
    site = enrolling_site!(id, dm, "11", "架空病院 11", pi)
    grant!(id, crc, "CRC", site.site_id)
    grant!(id, mon, "MONITOR") # 全施設（MONITOR は施設を限って付与できない。DS-01 5.1。2026-12-21）
    today = Time.current.in_time_zone(site.timezone).to_date
    d = ->(date) { date.iso8601 }
    save = ->(ei, form, values, complete: true) { save_form!(id, crc, ei, form, one_row("#{form}_MAIN", values), complete:) }
    vs = ->(ei, day, weight, sysbp: "124", complete: true) do
      save.call(ei, "VS", { "VSDAT" => d.call(day), "SYSBP" => sysbp, "DIABP" => "78", "PULSE" => "72", "WEIGHT" => weight }, complete:)
    end
    scr = lambda do |ei, day, sex:, birth:, ecog:, weight:, sysbp: "124"|
      save.call(ei, "IC", { "DSSTDAT" => d.call(day) })
      save.call(ei, "DM", { "BRTHDAT" => birth, "SEX" => sex })
      save.call(ei, "IE", { "IEYN" => "Y" })
      vs.call(ei, day, weight, sysbp:)
      save.call(ei, "ECOG", { "RSDAT" => d.call(day), "ECOG101" => ecog })
    end
    ae = lambda do |subject, terms, start|
      rows = terms.each_with_index.map do |term, i|
        { "key" => "n#{i + 1}", "values" => { "AETERM" => { "value" => term }, "AESTDAT" => { "value" => d.call(start + i) },
                                             "AEONGO" => { "value" => "Y" }, "AETOXGR" => { "value" => "1" } } }
      end
      save_form!(id, crc, log_event(subject), "AE", { "AE_MAIN" => rows })
    end

    # 今日の日付の症例（画面と同じ経路）
    # 1. スクリーニング中: 同意は入力完了、背景は入力中（SCR は入力中、予定はすべて予定日未定）
    s1 = register!(id, crc, site)
    ei = open_event!(id, crc, s1, "SCR")
    save.call(ei, "IC", { "DSSTDAT" => d.call(today) })
    save.call(ei, "DM", { "BRTHDAT" => "1972-08-15" }, complete: false)
    # 2. スクリーニング脱落: 選択基準を満たさない
    s2 = register!(id, crc, site)
    ei = open_event!(id, crc, s2, "SCR")
    save.call(ei, "IC", { "DSSTDAT" => d.call(today) })
    save.call(ei, "DM", { "BRTHDAT" => "1958-03-02", "SEX" => "F" })
    save_form!(id, crc, ei, "IE", { "IE_MAIN" => [ { "row_no" => 1, "values" => { "IEYN" => { "value" => "N" } } } ],
                                    "IE_UNMET" => [ { "key" => "n1", "values" => { "IETESTCD" => { "value" => "IN02" } } } ] }, complete: true)
    current = sys([ id ]) { Subject.find_by!(study_id: id, id: s2.id) }
    ok!(Subjects::ChangeStatus.call(web(crc), study: id, subject: current, lock_version: current.lock_version, to: "screen_failed",
                                              date: d.call(today), reason: "選択基準 IN02 を満たさない（画面の確認の準備）"))
    # 3. 組み入れ・割付待ち: SCR は入力完了、RAND（フォームなし）を開いて割付の前
    s3 = ready_subject!(id, crc, site, ecog: "1", sex: "F", birth: "1955-11-20")
    vs.call(event_of(id, s3, "SCR"), today, "55.0")
    # 4. 割付済み（今日）・クエリあり: SCR の収縮期血圧 210（範囲のチェックのシステムクエリ）、有害事象 1 行（入力中）
    s4 = ready_subject!(id, crc, site, ecog: "0", sex: "M", birth: "1949-06-30")
    vs.call(event_of(id, s4, "SCR"), today, "70.2", sysbp: "210")
    ok!(Randomization::Allocate.call(web(pi), study: id, subject: s4))
    ae.call(s4, %w[悪心], today)

    # 過去の日付の症例（テスト症例）: [症例番号, 割付日の何日前, 開く Visit]。登録日は割付日の 10 日前
    plans = [
      [ "TEST-001", 20, [ %w[SCR], %w[RAND] ] ],                                     # W4 もうすぐ（Day 21）
      [ "TEST-002", 25, [ %w[SCR], %w[RAND], %w[W4] ] ],                             # W4 実施できる（Day 26。開いて未入力）
      [ "TEST-003", 40, [ %w[SCR], %w[RAND], %w[W4] ] ],                             # W4 入力待ち（Day 41。入力中）
      [ "TEST-004", 60, [ %w[SCR], %w[RAND] ] ],                                     # W4 期限切れ（Day 61）
      [ "TEST-005", 150, [ %w[SCR], %w[RAND], %w[W4], %w[EOT] ] ],                   # 治療終了（観察中）、FU 入力待ち
      [ "TEST-006", 240, [ %w[SCR], %w[RAND], %w[W4], %w[EOT], [ "FU", 1 ] ] ],      # 治療終了（観察中）、FU 第 2 回 期限切れ
      [ "TEST-007", 300, [ %w[SCR], %w[RAND], %w[W4], %w[EOT], [ "FU", 1 ], %w[EOS] ] ], # 完了
      [ "TEST-008", 150, [ %w[SCR], %w[RAND], %w[W4], %w[EOT], %w[EOS] ] ]           # 中止（追跡不能）
    ]
    input = { "mode" => "append", "subjects" => plans.map do |no, ago, visits|
      { "subject" => no, "site" => "11", "system_values" => { "SYS.ENRLDT" => d.call(today - ago - 10), "SYS.RANDDT" => d.call(today - ago) },
        "visits" => visits.map { |e, n| { "event" => e, "repeat" => n || 1, "forms" => [] } } }
    end }
    digest = Db::Scope.read(web(dm), studies: [ id ]) { DataCapture::TestData.plan(study_id: id, input:).digest }
    ok!(DataCapture::TestData::Apply.call(web(dm), study: id, input:, plan_digest: digest, plan_id: nil))
    subjects = sys([ id ]) { Subject.where(study_id: id, is_test: true).index_by(&:subject_no) }
    plans.each_with_index do |(no, ago, visits), i|
      subject = subjects.fetch(no)
      rand_on = today - ago
      enrolled = rand_on - 10
      weight = format("%.1f", 52 + (i * 3.5))
      scr.call(event_of(id, subject, "SCR"), enrolled, sex: i.even? ? "M" : "F", birth: "19#{50 + i}-04-01", ecog: (i % 2).to_s, weight:)
      opened = visits.map(&:first)
      case no
      when "TEST-003"
        vs.call(event_of(id, subject, "W4"), rand_on + 28, weight, complete: false)
        scr_ei = event_of(id, subject, "SCR")
        fi = sys([ id ]) { FormInstance.find_by!(study_id: id, event_instance_id: scr_ei.id, form_oid: "VS") }
        ok!(Queries::Raise.call(web(mon), study: id, form_instance: fi.id, group: "VS_MAIN", row: 1, item: "WEIGHT",
                                          text: "体重を原資料でご確認ください。", confirm_warnings: true))
      end
      next unless opened.include?("EOT")

      w4 = event_of(id, subject, "W4")
      vs.call(w4, rand_on + 28, weight)
      save.call(w4, "ECOG", { "RSDAT" => d.call(rand_on + 28), "ECOG101" => "0" })
      # 治療終了日（W4 の後）。FU は治療終了日を Day 1 に 12 週ごと: TEST-005 は Day 106（第 1 回の許容範囲 Day 71〜99 の後、入力期限 Day 113 の前）、
      # TEST-006 は Day 201（第 2 回の入力期限 Day 197 の後）
      eot_on = { "TEST-005" => today - 105, "TEST-006" => today - 200, "TEST-007" => today - 250, "TEST-008" => today - 110 }.fetch(no)
      eot = event_of(id, subject, "EOT")
      vs.call(eot, eot_on, weight)
      save.call(eot, "ECOG", { "RSDAT" => d.call(eot_on), "ECOG101" => "1" })
      save.call(eot, "DSEOT", { "DSSTDAT" => d.call(eot_on), "DSDECOD" => no == "TEST-008" ? "PROGRESSIVE DISEASE" : "COMPLETED" })
      ae.call(subject, %w[倦怠感 発疹], rand_on + 3) if no == "TEST-005"
      if opened.include?("FU")
        save.call(event_of(id, subject, "FU"), "SURV", { "SSDAT" => d.call(eot_on + 84), "SURVSTAT" => "ALIVE" })
      end
      next unless opened.include?("EOS")

      eos_on = today - 10
      save.call(event_of(id, subject, "EOS"), "DSEOS",
                { "DSSTDAT" => d.call(eos_on), "DSDECOD" => no == "TEST-008" ? "LOST TO FOLLOW-UP" : "COMPLETED" })
    end
    study
  end

  # ---------------------------------------------------------------- 群ごとの割付の確認用の試験（DEMO-005）
  # 2026-12-17 のユーザーの依頼「1 試験に複数回の割付（群ごとの別の割付で、一方が割付なしもあり得る）」（DS-09 決定 22）。例の spec を
  # 群ごとの割付にする: 群の項目 DM.DMCOHORT（パート A・B・C）。パート B は例の最小化法の割付 RB（群 BA・BP）、パート C は置換ブロック法の
  # 割付 RC（群 CA 2・CP 1）、パート A は割付なしで決まった群 XA（テストの cohort_spec! と同じ形）
  def cohort_spec_yaml
    spec = EdcSpec::Loader.load(SAMPLE_SPEC.read).first or raise "例の spec が読めません"
    spec["codelists"] << { "oid" => "CL.COHORT", "name" => { "ja" => "パート", "en" => "Part" }, "data_type" => "text",
                           "items" => %w[A B C].map { { "code" => _1, "decode" => { "ja" => "パート #{_1}", "en" => "Part #{_1}" } } } }
    dm = spec["forms"].find { _1["oid"] == "DM" }
    dm["item_groups"][0]["items"] << { "oid" => "DMCOHORT", "label" => { "ja" => "パート", "en" => "Part" }, "data_type" => "single_choice",
                                       "codelist" => "CL.COHORT", "control" => "radio", "required" => true, "cdash" => "DMCOHORT",
                                       "sdtm" => [ { "domain" => "DM", "variable" => "ARMNRS" } ] }
    rb = { "id" => "RB", "cohorts" => [ "B" ] }.merge(spec.delete("randomization"))
    rb["arms"] = [ { "code" => "BA", "name" => { "ja" => "XY-123 群", "en" => "XY-123" }, "ratio" => 1 },
                   { "code" => "BP", "name" => { "ja" => "プラセボ群", "en" => "Placebo" }, "ratio" => 1 } ]
    rc = { "id" => "RC", "stage" => 1, "cohorts" => [ "C" ], "method" => "permuted_block", "trigger_event" => "RAND", "eligibility_form" => "IE",
           "arms" => [ { "code" => "CA", "name" => { "ja" => "XY-123 高用量群", "en" => "XY-123 high dose" }, "ratio" => 2 },
                       { "code" => "CP", "name" => { "ja" => "プラセボ群（パート C）", "en" => "Placebo (Part C)" }, "ratio" => 1 } ],
           "block_sizes" => [ 3, 6 ] }
    spec["randomizations"] = { "cohort_item" => "DM.DMCOHORT",
                               "fixed_arms" => [ { "cohort" => "A", "code" => "XA", "name" => { "ja" => "XY-123 群（パート A）", "en" => "XY-123 (Part A)" } } ],
                               "list" => [ rb, rc ] }
    YAML.dump(spec)
  end

  # 施設 11 に症例 7 例: パート A（割付なし）・パート B の割付待ちと割付済み・パート C の割付待ちと割付済み 2 例（1 例は割付の後に
  # パートを B に直した不一致）・群が決まらない（患者背景が一時保存）
  def cohort_study!(oid:, dm:, lead:, crc:, pi:, rand_mgr:)
    study = create_study!(oid:, name: "架空試験 #{oid}（群ごとの割付の確認用。パート A は割付なし）", dm:, lead:, yaml: cohort_spec_yaml)
    id = study.id
    grant!(id, lead, "LEAD_DM")
    grant!(id, rand_mgr, "RAND_MGR")
    site = enrolling_site!(id, dm, "11", "架空病院 11", pi)
    grant!(id, crc, "CRC", site.site_id)
    ready_subject!(id, crc, site, cohort: "A", sex: "F", birth: "1962-05-10")                 # 割付なし（決まった群 XA）
    ready_subject!(id, crc, site, cohort: "B", ecog: "1", sex: "M", birth: "1950-02-14")      # パート B の割付待ち
    ok!(Randomization::Allocate.call(web(pi), study: id, subject: ready_subject!(id, crc, site, cohort: "B", birth: "1948-09-01")))
    ready_subject!(id, crc, site, cohort: "C", sex: "F", birth: "1958-12-24")                 # パート C の割付待ち
    ok!(Randomization::Allocate.call(web(pi), study: id, subject: ready_subject!(id, crc, site, cohort: "C", birth: "1966-07-07")))
    moved = ready_subject!(id, crc, site, cohort: "C", ecog: "1", sex: "F", birth: "1955-03-03")
    ok!(Randomization::Allocate.call(web(pi), study: id, subject: moved))
    scr = event_of(id, moved, "SCR")
    fi = sys([ id ]) { FormInstance.find_by!(study_id: id, event_instance_id: scr.id, form_oid: "DM") }
    ok!(DataCapture::SaveForm.call(web(crc), study: id, event_instance: fi.event_instance_id, form_oid: "DM", lock_version: fi.lock_version,
                                             complete: true,
                                             rows: { "DM_MAIN" => [ { "row_no" => 1, "values" => {
                                               "BRTHDAT" => { "value" => "1955-03-03" }, "SEX" => { "value" => "F" },
                                               "DMCOHORT" => { "value" => "B", "reason" => "原資料の転記の誤り（画面の確認の準備）" } } } ] }))
    ready_subject!(id, crc, site, cohort: "B", dm_complete: false, birth: "1970-10-10")      # 群が決まらない（割付の欄は群の確認だけ）
    study
  end

  # ---------------------------------------------------------------- 同じ症例の再割付の確認用の試験（DEMO-006）
  # 2026-12-17 のユーザーの依頼「再割付に進んで」（DS-09 決定 23）。例の spec を再割付のある試験にする（テストの rerand_spec! と同じ形。
  # 群の項目なし）: 1 段目は例の最小化法の割付 R1（A・B）。奏効の評価のフォーム RESP（総合効果 RSORRES）を Visit RAND2 に置き、
  # 2 段目は R2（1 段目が A かつ CR・PR: 維持療法 M・経過観察 O）と R2S（SD・PD: 1 段目の群で層別した救援療法 S・T）。
  # Visit W8 は 2 段目の割付日（SYS.RANDDT2）が起点
  def rerand_spec_yaml
    spec = EdcSpec::Loader.load(SAMPLE_SPEC.read).first or raise "例の spec が読めません"
    spec["codelists"] << { "oid" => "CL.RESP", "name" => { "ja" => "総合効果", "en" => "Overall response" }, "data_type" => "text",
                           "items" => %w[CR PR SD PD].map { { "code" => _1, "decode" => { "ja" => _1, "en" => _1 } } } }
    spec["forms"] << { "oid" => "RESP", "name" => { "ja" => "奏効の評価", "en" => "Response assessment" }, "domains" => [ "RS" ],
                       "source" => { "version" => "1.0", "section" => "8.2.3" },
                       "item_groups" => [ { "oid" => "RESP_MAIN", "items" => [
                         { "oid" => "RSDAT", "label" => { "ja" => "評価日", "en" => "Assessment Date" }, "data_type" => "date", "required" => true,
                           "sdtm" => [ { "domain" => "RS", "variable" => "RSDTC" } ] },
                         { "oid" => "RSORRES", "label" => { "ja" => "総合効果", "en" => "Overall response" }, "data_type" => "single_choice",
                           "codelist" => "CL.RESP", "control" => "radio", "required" => true, "sdtm" => [ { "domain" => "RS", "variable" => "RSORRES" } ] }
                       ] } ] }
    i = spec["events"].index { _1["oid"] == "W4" }
    spec["events"].insert(i + 1, { "oid" => "RAND2", "name" => { "ja" => "再割付", "en" => "Re-randomization" }, "type" => "scheduled",
                                   "visitnum" => 3.1, "forms" => [ "RESP" ] })
    spec["events"].insert(i + 2, { "oid" => "W8", "name" => { "ja" => "再割付の 4 週後", "en" => "Week 4 after re-randomization" },
                                   "type" => "scheduled", "visitnum" => 3.2,
                                   "window" => { "anchor" => "SYS.RANDDT2", "target_day" => 29, "minus" => 3, "plus" => 3 }, "forms" => [ "VS" ] })
    r1 = { "id" => "R1" }.merge(spec.delete("randomization"))
    r2 = { "id" => "R2", "stage" => 2, "target" => { "arms" => [ "A" ], "condition" => "RESP.RSORRES in ['CR', 'PR']" },
           "method" => "permuted_block", "trigger_event" => "RAND2",
           "arms" => [ { "code" => "M", "name" => { "ja" => "維持療法群", "en" => "Maintenance" }, "ratio" => 1 },
                       { "code" => "O", "name" => { "ja" => "経過観察群", "en" => "Observation" }, "ratio" => 1 } ],
           "block_sizes" => [ 2, 4 ] }
    r2s = { "id" => "R2S", "stage" => 2, "target" => { "condition" => "RESP.RSORRES in ['SD', 'PD']" },
            "method" => "stratified_block", "trigger_event" => "RAND2",
            "arms" => [ { "code" => "S", "name" => { "ja" => "救援療法 X 群", "en" => "Rescue X" }, "ratio" => 1 },
                        { "code" => "T", "name" => { "ja" => "救援療法 Y 群", "en" => "Rescue Y" }, "ratio" => 1 } ],
            "block_sizes" => [ 2 ], "factors" => [ { "item" => "SYS.ARMCD" } ] }
    spec["randomizations"] = { "list" => [ r1, r2, r2s ] }
    YAML.dump(spec)
  end

  # 再割付の Visit RAND2 を開き、奏効の評価を入れる
  def resp!(study_id, user, study_site, subject, value, complete: true)
    day = Time.current.in_time_zone(study_site.timezone).to_date.iso8601
    ei = open_event!(study_id, user, subject, "RAND2")
    save_form!(study_id, user, ei, "RESP", one_row("RESP_MAIN", "RSDAT" => day, "RSORRES" => value), complete:)
  end

  # 施設 11 に症例 6 例: 1 段目の割付待ち・2 段目の対象待ち（RAND2 を開く前）・奏効の評価が入力中（入力待ち）・SD で R2S の割付待ち・
  # 2 段目まで割付済み（SD → R2S）・CR（1 段目が A なら R2 の割付待ち、B なら対象でない）
  def rerand_study!(oid:, dm:, lead:, crc:, pi:, rand_mgr:)
    study = create_study!(oid:, name: "架空試験 #{oid}（同じ症例の再割付の確認用。2 段目は奏効で R2・R2S）", dm:, lead:, yaml: rerand_spec_yaml)
    id = study.id
    grant!(id, lead, "LEAD_DM")
    grant!(id, rand_mgr, "RAND_MGR")
    site = enrolling_site!(id, dm, "11", "架空病院 11", pi)
    grant!(id, crc, "CRC", site.site_id)
    allocate = ->(subject) { ok!(Randomization::Allocate.call(web(pi), study: id, subject:)).then { subject } }
    ready_subject!(id, crc, site, sex: "F", birth: "1962-05-10")                                    # 1 段目の割付待ち
    allocate.call(ready_subject!(id, crc, site, ecog: "1", birth: "1950-02-14"))                    # 2 段目の対象待ち（RAND2 を開く前）
    resp!(id, crc, site, allocate.call(ready_subject!(id, crc, site, sex: "F", birth: "1958-12-24")), "SD", complete: false) # 入力待ち
    resp!(id, crc, site, allocate.call(ready_subject!(id, crc, site, birth: "1966-07-07")), "SD")  # R2S の割付待ち
    done = allocate.call(ready_subject!(id, crc, site, ecog: "1", sex: "F", birth: "1955-03-03"))
    resp!(id, crc, site, done, "PD")
    allocate.call(done)                                                                              # 2 段目まで割付済み
    resp!(id, crc, site, allocate.call(ready_subject!(id, crc, site, birth: "1948-09-01")), "CR")  # R2 の割付待ちか対象でない
    study
  end
end
