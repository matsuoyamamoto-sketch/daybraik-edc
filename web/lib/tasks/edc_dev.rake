# frozen_string_literal: true

require_relative "support/edc_demo_study"

# 開発の DB に、画面を試すためのデータを入れる（開発専用）
#
#   bin/rails edc:dev:seed
#
# 架空の試験 2 つ（標準のロール入り。DEMO-001 には施設 1 つ）と、例の spec を UAT に展開した試験 DEMO-003（症例とデータ入力の画面を試す。
# 登録中の施設 11・12、症例 3 例。うち 1 例は割り付けられる）、バッジの確認用の試験 DEMO-004（割付の Visit にフォームなし。症例 12 例。
# EdcDemoStudy.badge_study!）、群ごとの割付の確認用の試験 DEMO-005（パート A は割付なし。症例 7 例。EdcDemoStudy.cohort_study!）、
# 同じ症例の再割付の確認用の試験 DEMO-006（2 段目は奏効で R2・R2S。症例 6 例。EdcDemoStudy.rerand_study!）、
# 架空の利用者 8 人を作り、ログイン ID・パスワード・TOTP の登録用の URI を表示する。
#   demo.dm    … DEMO-001・DEMO-003 の DM（spec の取り込み・AI 生成要素のレビュー・原本の登録・利用者の招待・UAT 展開・症例の施設の移動など）
#   demo.lead  … DEMO-001・DEMO-003 の LEAD_DM（データマネジメント責任者。AI 生成要素のレビュー、公開・ロックの解除の承認）。
#                管理者権限 LIBRARY_MGR（ライブラリの承認）
#   demo.office … DEMO-001・DEMO-003 の STUDY_OFFICE（研究事務局。進み具合（試験の設定・クエリ）を見るだけ。2026-12-14）
#   demo.admin … 管理者権限 USER_ADMIN（利用者の管理者。管理者権限の付け外し）・STUDY_ADMIN（試験の作成とライブラリの登録）・
#                AUDIT_GLOBAL（全体の監査証跡の閲覧。DS-12 8.1。2026-12-13 のユーザーの選択）・
#                INSTITUTION_MGR（医療機関の辞書の取り込み・入れ替え。DS-04 21 章。2026-12-18。辞書は空のまま）・
#                ARCHIVE_MGR（全体のアーカイブの管理。DS-13。段階 16 の 16-5）。demo.lead には ARCHIVE_APPROVER（承認）も
#   demo.crc   … DEMO-003 の施設 11 の CRC（症例の登録・状態の変更・フォーム入力）
#   demo.pi    … DEMO-003 の施設 11・12 の責任医師（登録中にするために要る。割付・緊急キーオープン。DS-09。
#                その施設のスタッフの招待。DS-01 5.6）
#   demo.rand  … DEMO-003・DEMO-005・DEMO-006 の割付責任者（RAND_MGR。非盲検の画面: 割付の一覧・割付表・リプレイ検証。DS-09 12 章）
#   demo.mon   … DEMO-003 のモニター（MONITOR。全施設。SDV・クエリの発行。DS-10。2026-12-21 から MONITOR は施設を限って付与できない）
#   （DEMO-003 では demo.pi が責任医師の署名、demo.dm がフリーズ・ロック、demo.lead がロックの解除の承認。DS-10）
# demo.dm が DM の試験（DEMO-001・003〜006）には、試験の作成と同じ UAT 用の施設 T01〜T03 を足す（テスト用の役。DS-01 5.7。2026-12-20 の
# ユーザーの依頼）。T01 は demo.dm のテスト用の役の PI を置いて登録中にし、spec のある試験は demo.dm のテスト用の役の CRC で症例を 2 例登録する
# 試験の作成の画面（Studies::Create）は作成者の付与が要るため、ここではシステム利用者の文脈で直接書く（テストの準備と同じ）。
# 何度流してもよい（同じログイン ID があれば、パスワードと TOTP を作り直す）。メールは tmp/mails/<日時>_<宛先>.txt に読める形で書かれる。
namespace :edc do
  namespace :dev do
    desc "開発の DB に画面を試すデータを入れる（開発専用）"
    task seed: :environment do
      abort "開発（RAILS_ENV=development）でだけ使えます" unless Rails.env.development?

      sys = ->(ids, &blk) { Db::Scope.write(RequestContext.system(global_read: true), studies: ids, &blk) }
      conn = ApplicationRecord.lease_connection
      # 試験は RLS で試験スコープの中だけが見える。開発用なので、採番済みの ID をすべてスコープに入れて OID で探す
      last_id = conn.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      existing = last_id.zero? ? {} : sys.call((1..last_id).to_a) { Study.where(oid: %w[DEMO-001 DEMO-002 DEMO-003 DEMO-004 DEMO-005 DEMO-006]).pluck(:oid, :id).to_h }
      studies = %w[DEMO-001 DEMO-002].map do |oid|
        id = existing[oid] || conn.select_value("SELECT nextval(pg_get_serial_sequence('studies', 'id'))").to_i
        sys.call([ id ]) do
          study = Study.find_by(id:) || Study.create!(id:, oid:, name_ja: "架空試験 #{oid}", regulatory_category: "gcp",
                                                      blinding: "double", retention_years: 15).tap do
            conn.select_value("SELECT edc_create_study_partitions($1)", "seed", [ id ])
          end
          # 標準のロール（Studies::Create と同じ一式。あるものはそのまま）
          StudyBuild::Engine.standard_roles.each do |r|
            next if Role.exists?(study_id: id, code: r["code"])

            Role.create!(study_id: id, code: r["code"], name_ja: r.dig("name", "ja"), name_en: r.dig("name", "en"),
                         permissions: r["permissions"], blinded: r.fetch("blinded", true), site_scoped: r.fetch("site_scoped", false))
          end
          study
        end
      end
      demo = studies.first

      # 利用者（パスワードと TOTP は流すたびに作り直す）
      make_user = ->(login, name) { EdcDemoStudy.demo_user!(login, name) }
      dm = make_user.call("demo.dm", "デモ データマネージャー")
      lead = make_user.call("demo.lead", "デモ DM 責任者")
      office = make_user.call("demo.office", "デモ 研究事務局")
      admin = make_user.call("demo.admin", "デモ 利用者管理者")
      crc = make_user.call("demo.crc", "デモ CRC")
      pi = make_user.call("demo.pi", "デモ 責任医師")
      rand_mgr = make_user.call("demo.rand", "デモ 割付責任者")
      mon = make_user.call("demo.mon", "デモ モニター")
      assign = lambda do |user, role, study_id|
        RoleAssignment.find_or_create_by!(user_id: user.id, study_id:, role_id: role.id, revoked_at: nil) do |ra|
          ra.granted_by = User::SYSTEM_ID
        end
      end

      sys.call([ demo.id ]) do
        assign.call(dm.first, Role.find_by!(study_id: demo.id, code: "DM"), demo.id)
        assign.call(lead.first, Role.find_by!(study_id: demo.id, code: "LEAD_DM"), demo.id)
        assign.call(office.first, Role.find_by!(study_id: demo.id, code: "STUDY_OFFICE"), demo.id)
        unless conn.select_value("SELECT 1 FROM study_sites WHERE study_id = $1", "seed", [ demo.id ])
          conn.select_value(<<~SQL.squish, "seed", [ demo.id ])
            INSERT INTO study_sites (study_id, site_code, name_ja, status_changed_by, created_by, updated_by)
            VALUES ($1, 'S01', '架空病院', 1, 1, 1) RETURNING id
          SQL
        end
      end
      # 標準の管理者権限（config/access/standard_global_roles.yml。導入の手順 edc:access:global_roles と同じ）を入れて付ける。
      sys.call([]) do
        Access::GlobalRoles.sync!
        Audit.flush!
        global_role = ->(code) { Role.find_by!(study_id: nil, code:) }
        assign.call(admin.first, global_role.call("USER_ADMIN"), nil)
        assign.call(admin.first, global_role.call("STUDY_ADMIN"), nil)
        assign.call(admin.first, global_role.call("AUDIT_GLOBAL"), nil)
        assign.call(admin.first, global_role.call("INSTITUTION_MGR"), nil)
        assign.call(admin.first, global_role.call("ARCHIVE_MGR"), nil)
        assign.call(lead.first, global_role.call("LIBRARY_MGR"), nil)
        assign.call(lead.first, global_role.call("ARCHIVE_APPROVER"), nil)
      end

      # DEMO-003: 例の spec を UAT に展開した試験（標準のロールは作らない。ロールは spec から写る）。あれば作り直さない
      unless existing["DEMO-003"]
        uat = EdcDemoStudy.create_study!(oid: "DEMO-003", name: "架空試験 DEMO-003（例の spec・UAT）", dm: dm.first, lead: lead.first)
        site11 = EdcDemoStudy.enrolling_site!(uat.id, dm.first, "11", "架空病院 11", pi.first)
        EdcDemoStudy.enrolling_site!(uat.id, dm.first, "12", "架空病院 12", pi.first)
        EdcDemoStudy.grant!(uat.id, crc.first, "CRC", site11.site_id)
        EdcDemoStudy.grant!(uat.id, lead.first, "LEAD_DM")
        first = EdcDemoStudy.register!(uat.id, crc.first, site11)
        EdcDemoStudy.register!(uat.id, crc.first, site11)
        scr = EdcDemoStudy.open_event!(uat.id, crc.first, first, "SCR")
        EdcDemoStudy.save_form!(uat.id, crc.first, scr, "VS",
                                { "VS_MAIN" => [ { "row_no" => 1, "values" => { "VSDAT" => { "value" => Date.current.iso8601 } } } ] }, complete: true)
        existing["DEMO-003"] = uat.id
      end
      # 割付（DS-09）: 割付責任者の付与と、割り付けられる症例（組み入れ済み・割付前の症例がなければ 1 例作る）。前の段階で作った DEMO-003 にも足す
      uat_id = existing["DEMO-003"]
      EdcDemoStudy.grant!(uat_id, rand_mgr.first, "RAND_MGR")
      EdcDemoStudy.grant!(uat_id, office.first, "STUDY_OFFICE") # 研究事務局（進み具合を見るだけ。2026-12-14）
      unless sys.call([ uat_id ]) { Subject.exists?(study_id: uat_id, status: "enrolled") }
        site11 = sys.call([ uat_id ]) { StudySite.find_by!(study_id: uat_id, site_code: "11") }
        EdcDemoStudy.ready_subject!(uat_id, crc.first, site11)
      end
      # 電子署名・SDV・フリーズとロック（DS-10）: モニター（全施設。MONITOR は施設を限ると効かない KRI の権限を持つため、
      # 施設を限って付与できない。DS-01 5.1。2026-12-21）と、全フォームが入力完了の症例（まとめて署名を試せるよう 2 例以上）
      site11 = sys.call([ uat_id ]) { StudySite.find_by!(study_id: uat_id, site_code: "11") }
      EdcDemoStudy.grant!(uat_id, mon.first, "MONITOR")
      enrolled = sys.call([ uat_id ]) { Subject.where(study_id: uat_id, status: "enrolled").count }
      (2 - enrolled).times { EdcDemoStudy.ready_subject!(uat_id, crc.first, site11) }

      # 公開の申請の前提条件（DS-11 5.1）: AI 支援要素のレビュー・プロトコルの原本・最新の UAT 版の試行
      EdcDemoStudy.release_ready!(uat_id, dm.first, lead.first)

      # AI の変更とレビュー（DS-03 8.3）: Claude Code が MCP で体重のソフトレンジのチェックを足した改訂（未レビュー。UAT には展開しない）。
      # 下書きにそのチェックがなければ足す
      latest = sys.call([ uat_id ]) { StudyVersion.latest_draft(uat_id) }
      unless latest.spec_json["edit_checks"].any? { _1["oid"] == "EC.VS.004" }
        EdcDemoStudy.ai_revise_spec!(uat_id, dm.first, EdcDemoStudy.with_ai_weight_check(latest.spec_yaml),
                                     "体重のソフトレンジのチェックを足す（プロトコル 8.2.3 節。AI の変更とレビューの見本）")
      end

      # 本人確認待ちの招待（DS-02 9.2。2026-12-19）: demo.dm が MCP の user_apply で残した施設 12 の新しい CRC（架空）。
      # 本人確認待ちも招待済みもなければ足す（demo.dm・demo.pi が試験の利用者の画面で本人確認して招待するか取り消す）
      unless sys.call([ uat_id ]) { PendingInvitation.exists?(study_id: uat_id) }
        EdcDemoStudy.ai_user_bulk!(uat_id, dm.first,
                                   [ { "action" => "grant", "email" => "demo.newcrc@example.invalid", "name" => "デモ 新しい CRC", "role" => "CRC",
                                       "site" => "12" } ],
                                   "施設 12 の CRC の追加（AI の一括の見本）")
      end

      # DEMO-004: バッジの確認用（割付の Visit にフォームなし、症例 12 例。2026-12-15 のユーザーの依頼）。あれば作り直さない
      unless existing["DEMO-004"]
        EdcDemoStudy.badge_study!(oid: "DEMO-004", dm: dm.first, lead: lead.first, crc: crc.first, pi: pi.first, mon: mon.first)
      end

      # DEMO-005: 群ごとの割付の確認用（パート A は割付なし、B は割付 RB、C は割付 RC。症例 7 例。DS-09 決定 22）。あれば作り直さない
      unless existing["DEMO-005"]
        EdcDemoStudy.cohort_study!(oid: "DEMO-005", dm: dm.first, lead: lead.first, crc: crc.first, pi: pi.first, rand_mgr: rand_mgr.first)
      end

      # DEMO-006: 同じ症例の再割付の確認用（1 段目 R1、2 段目は奏効で R2・R2S。症例 6 例。DS-09 決定 23）。あれば作り直さない
      unless existing["DEMO-006"]
        EdcDemoStudy.rerand_study!(oid: "DEMO-006", dm: dm.first, lead: lead.first, crc: crc.first, pi: pi.first, rand_mgr: rand_mgr.first)
      end

      # UAT 用の施設 T01〜T03（テスト用の役。DS-01 5.7。2026-12-20 のユーザーの依頼）: demo.dm が DM の試験すべてに足す。T01 は登録中で、
      # spec のある試験には症例 2 例（DEMO-001 は spec がないため症例なし）。T01 があれば足さない
      last_id = conn.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      uat_oids = %w[DEMO-001 DEMO-003 DEMO-004 DEMO-005 DEMO-006]
      sys.call((1..last_id).to_a) { Study.where(oid: uat_oids).order(:oid).pluck(:id) }.each do |id|
        EdcDemoStudy.uat_test_sites!(id, dm.first)
      end

      Rake::Task["edc:oauth:register_client"].invoke # Claude Code の接続（DS-02 11.2）

      puts "開発用のデータを入れました（DB #{EdcDbTasks.database_name}）。"
      puts "  試験: #{studies.map(&:oid).join('・')}（demo.dm・demo.lead・demo.office に付与したのは #{demo.oid} だけ。#{demo.oid} に施設 S01）"
      puts "  spec の例: ../spec/examples/sample_study.yaml（study.oid を #{demo.oid} に変えて取り込む）"
      puts "  DEMO-003: 例の spec を UAT に展開済み。施設 11・12（登録中）。demo.crc で症例とフォーム入力、demo.pi で割付（組み入れ済みの症例）、"            "demo.rand で非盲検の画面を試せる"
      puts "  DEMO-004: バッジの確認用（割付の Visit RAND にフォームなし）。施設 11 に症例 12 例（スクリーニング中・脱落・割付待ち・割付済み・" \
           "治療終了・完了・中止。過去の日付の症例はテスト症例 TEST-…）。demo.crc・demo.pi・demo.mon・demo.dm で見られる"
      puts "  DEMO-005: 群ごとの割付の確認用（群の項目 DM.DMCOHORT。パート A は割付なしで決まった群 XA、B は割付 RB、C は割付 RC）。施設 11 に症例 7 例" \
           "（割付なし・割付待ち・割付済み・割付の後にパートを直した不一致・群が決まらない）。demo.pi で割付、demo.dm で不一致、demo.rand で割付の選択"
      puts "  DEMO-006: 同じ症例の再割付の確認用（1 段目 R1、2 段目は Visit RAND2 の奏効 RESP.RSORRES で R2（1 段目 A かつ CR・PR）と " \
           "R2S（SD・PD））。施設 11 に症例 6 例（1 段目の割付待ち・2 段目の対象待ち・入力待ち・R2S の割付待ち・2 段目まで割付済み・CR）。" \
           "demo.pi で 2 段目の割付と緊急キーオープン（すべての段）、demo.rand で段ごとの割付の一覧"
      puts "  テスト用の役（DS-01 5.7）: DEMO-001・003〜006 に UAT 用の施設 T01（登録中。spec のある試験は症例 T01-001・002）・T02・T03（準備中）。" \
           "demo.dm・demo.lead がヘッダーの「テスト用の役」で T01 の PI・CRC などに切り替えて施設の画面を見られる"
      puts "  DS-10: demo.pi で責任医師の署名（症例の詳細・署名の画面）、demo.mon で SDV、demo.dm でフリーズ・ロック、demo.lead でロックの解除の承認"
      puts "  DS-11: DEMO-003 は公開の申請の前提条件を満たしている。demo.dm でリリースの画面から申請して送付し、本番環境（edc:dev:prodsim）で取り込み・承認する"
      puts "  DS-03 8.3: DEMO-003 の最新の改訂に、MCP で足した未レビューのチェック（体重のソフトレンジ）がある。demo.lead で版の詳細の" \
           "「AI の変更とレビュー」から、レビュー済みにするか差し戻す（差し戻すと前の内容に戻した改訂ができる）"
      puts "  DS-02 9.2: DEMO-003 の「利用者と招待」の上に、AI の一括で残った本人確認待ち（demo.newcrc@example.invalid、施設 12 の CRC）がある。" \
           "demo.dm か demo.pi で本人確認の方法を選んで招待するか、理由を入れて取り消す（ホームにも件数）"
      puts "  ロール: demo.lead はデータマネジメント責任者（LEAD_DM。承認）、demo.office は研究事務局（STUDY_OFFICE。試験・クエリ・CRF の閲覧だけ）"
      puts "  メール: 送らずに tmp/mails/<日時>_<宛先>.txt に書く（招待・再設定のリンクはここから開く）"
      EdcDemoStudy.print_logins([ dm, lead, office, admin, crc, pi, rand_mgr, mon ])
    end

    # 公開の申請の前提条件（DS-11 5.1）を満たす（開発専用）。UAT に展開し直した後に流す（新しい UAT 版の試行を記録する）
    #
    #   bin/rails edc:dev:release_ready            # DEMO-003
    #   bin/rails edc:dev:release_ready OID=…
    desc "開発の試験を公開の申請の前提条件を満たす状態にする（レビュー・プロトコルの原本・UAT の試行。開発専用）"
    task release_ready: :environment do
      abort "開発（RAILS_ENV=development）でだけ使えます" unless Rails.env.development?
      abort "本番環境の DB では使えません（UAT の側で流します）" if Mcp::Settings.env == "production"

      oid = ENV.fetch("OID", "DEMO-003")
      study_id = Release::ImportPackage.study_id_for(oid) or abort "試験 #{oid} がありません"
      dm, lead = %w[demo.dm demo.lead].map { User.find_by_login(_1) or abort "#{_1} がいません（先に edc:dev:seed）" }
      uat = EdcDemoStudy.release_ready!(study_id, dm, lead)
      puts "#{oid} の UAT 版 #{uat.label} は公開の申請の前提条件を満たしています（リリースの画面で確かめられます）"
    end

    # 開発の利用者の今の確認コード（TOTP）を出す。認証アプリに登録していないときのログイン用（開発専用。秘密鍵は出さない）
    #
    #   bin/rails edc:dev:otp LOGIN=demo.crc
    desc "開発の利用者の今の確認コード（TOTP）を出す（開発専用。LOGIN=ログイン ID）"
    task otp: :environment do
      abort "開発（RAILS_ENV=development）でだけ使えます" unless Rails.env.development?

      login = ENV["LOGIN"].to_s.strip
      abort "LOGIN=ログイン ID を付けてください（例: bin/rails edc:dev:otp LOGIN=demo.crc）" if login.empty?
      user = User.find_by_login(login) or abort "ログイン ID #{login} の利用者はいません"
      credential = Db::Scope.read(RequestContext.system(global_read: true), studies: []) do
        MfaCredential.usable.where(user_id: user.id).order(:id).last
      end
      abort "#{login} の多要素認証は登録されていません（edc:dev:seed を流すか、ログインして登録する）" unless credential

      totp = ROTP::TOTP.new(credential.secret)
      left = totp.interval - (Time.now.to_i % totp.interval)
      puts "#{login} の今の確認コード: #{totp.now}（あと #{left} 秒。過ぎたらもう一度流す）"
    end

    # 開発の利用者のパスワードを作り直して出す（開発専用。パスワードはハッシュで持つため、今のものは出せない）。ロックも解く。
    # 多要素認証（認証アプリの登録）はそのまま。edc:dev:seed と違い、ほかの利用者・試験のデータは変えない
    #
    #   bin/rails edc:dev:password LOGIN=demo.dm
    desc "開発の利用者のパスワードを作り直して出す（開発専用。LOGIN=ログイン ID。ほかのデータは変えない）"
    task password: :environment do
      abort "開発（RAILS_ENV=development）でだけ使えます" unless Rails.env.development?

      login = ENV["LOGIN"].to_s.strip
      abort "LOGIN=ログイン ID を付けてください（例: bin/rails edc:dev:password LOGIN=demo.dm）" if login.empty?
      user = User.find_by_login(login) or abort "ログイン ID #{login} の利用者はいません"
      password = "Demo-#{SecureRandom.alphanumeric(12)}"
      Db::Scope.write(RequestContext.system(global_read: true), studies: []) do
        user.update!(password:, password_changed_at: Time.current, failed_attempts: 0, locked_at: nil, lock_reason: nil)
      end
      EdcDemoStudy.remember_password(login, password)
      puts "#{login} の新しいパスワード: #{password}（ロックも解きました。確認コードは bin/rails edc:dev:otp LOGIN=#{login}）"
    end
  end
end
