Rails.application.routes.draw do
  # ログイン（DS-02 6 章）: ID とパスワード → TOTP（又は復旧コード）→ セッション。多要素認証のリセットの後は登録（5.3）
  get "login" => "sessions#new", as: :login
  post "login" => "sessions#create"
  get "login/otp" => "sessions#otp", as: :login_otp
  post "login/otp" => "sessions#verify_otp"
  get "login/enroll" => "sessions#enroll", as: :login_enroll
  post "login/enroll" => "sessions#verify_enroll"
  delete "logout" => "sessions#destroy", as: :logout
  # 無操作の時間切れの予告の「延長」（DS-02 7 章。画面から JSON で呼ぶ）
  post "session/keepalive" => "sessions#keepalive", as: :session_extend, defaults: { format: :json }

  # パスワードの変更（DS-02 4.2・4.3）と再設定（4.4。リンクは ?token=…）
  get "password/edit" => "passwords#edit", as: :edit_password
  patch "password" => "passwords#update", as: :password
  get "password/forgot" => "password_resets#new", as: :forgot_password
  post "password/forgot" => "password_resets#create"
  get "password/reset" => "password_resets#edit", as: :password_reset
  post "password/reset/verify" => "password_resets#verify", as: :verify_password_reset
  patch "password/reset" => "password_resets#update"

  # 招待のリンクからの有効化（DS-02 9 章。リンクは ?token=…）
  get "invitation" => "invitations#show", as: :invitation
  post "invitation/password" => "invitations#password", as: :invitation_password
  post "invitation/activate" => "invitations#activate", as: :invitation_activate

  # 自分のアカウント（復旧コードの作り直し。DS-02 5.2）
  get "account" => "accounts#show", as: :account
  get "account/recovery_codes/new" => "accounts#new_recovery_codes", as: :new_recovery_codes
  post "account/recovery_codes" => "accounts#create_recovery_codes", as: :recovery_codes
  # 本人による氏名の変更（DS-02 3.1。2026-12-19。メールは利用者の管理者だけ）
  post "account/name" => "accounts#update_name", as: :account_name
  # 本人による表示の設定（言語・タイムゾーン）の変更（DS-02 3.1。段階 20 の 20-6。2026-12-19）
  post "account/display" => "accounts#update_display", as: :account_display

  # 試験の利用者と招待（DS-02 9 章）
  get "studies/:study_id/members" => "study_members#index", as: :study_members
  post "studies/:study_id/members" => "study_members#create"
  post "studies/:study_id/members/:id/resend" => "study_members#resend", as: :resend_study_member
  # 付与の取り消し（:id は付与の ID。DS-01 5.6）
  post "studies/:study_id/members/:id/revoke" => "study_members#revoke", as: :revoke_study_member
  # 本人確認待ちの招待（:id は本人確認待ちの ID。AI の一括の後に人が本人確認を記録して招待するか取り消す。DS-02 9.2）
  post "studies/:study_id/members/pending/:id/invite" => "study_members#invite_pending", as: :invite_pending_study_member
  post "studies/:study_id/members/pending/:id/cancel" => "study_members#cancel_pending", as: :cancel_pending_study_member

  # 試験の作成（全体の study.create。DS-01 5.2）と試験の画面
  get "studies/new" => "studies#new", as: :new_study
  post "studies" => "studies#create", as: :studies
  get "studies/:study_id" => "studies#show", as: :study
  # MCP の 1 日の読み取りの警告の目安（alert.receive。DS-08 7 章）
  post "studies/:study_id/read_warning" => "studies#read_warning", as: :study_read_warning
  # テスト用の役の切り替え・やめる（UAT・開発。DS-01 5.7）
  post "studies/:study_id/test_role" => "test_roles#create", as: :study_test_role
  delete "test_role" => "test_roles#destroy", as: :test_role

  # 試験定義の版・取り込み・レビュー（DS-03 11 章）。版の名前は r3（下書き）・u1（UAT）・v1.0（公開）
  version_label = { label: /r[0-9]+|u[0-9]+|v[0-9]+\.[0-9]+/ }
  get "studies/:study_id/versions" => "study_versions#index", as: :study_versions
  get "studies/:study_id/crf_overview" => "study_versions#overview", as: :study_crf_overview # 施設に限った付与の人の CRF・試験設定
  get "studies/:study_id/versions/:label" => "study_versions#show", as: :study_version, constraints: version_label
  get "studies/:study_id/versions/:label/spec" => "study_versions#export", as: :export_study_version, constraints: version_label
  # 版の「出力」（DS-03 決定 11）: CRF 仕様書（Excel）と、CRF 見本・aCRF（CDASH）の HTML（新しいタブ）・PDF
  get "studies/:study_id/versions/:label/crf_spec" => "study_versions#crf_spec", as: :crf_spec_study_version, constraints: version_label
  get "studies/:study_id/versions/:label/crf" => "study_versions#crf_sample", as: :crf_sample_study_version, constraints: version_label
  # AI 生成要素のレビュー（DS-03 8.3）: 要素ごと・まとめての承認と、差し戻し（要素を前の内容に戻した改訂を作る）。一覧は版の詳細のタブ
  post "studies/:study_id/versions/:label/review" => "spec_reviews#create", as: :spec_review, constraints: version_label
  post "studies/:study_id/versions/:label/review/reject" => "spec_reviews#reject", as: :reject_spec_review, constraints: version_label
  # 画面編集（DS-03 決定 3・10）: 確かめ（JSON）と適用
  post "studies/:study_id/versions/:label/edit/plan" => "spec_edits#plan", as: :plan_spec_edit, constraints: version_label
  post "studies/:study_id/versions/:label/edit" => "spec_edits#create", as: :spec_edit, constraints: version_label
  # フォームのプレビュー（DS-03 11 章。JSON。すべての版）
  get "studies/:study_id/versions/:label/preview/:form_oid" => "form_previews#show", as: :form_preview,
      constraints: version_label.merge(form_oid: /[A-Za-z0-9_.-]{1,40}/)
  post "studies/:study_id/versions/:label/preview/:form_oid" => "form_previews#evaluate", as: :evaluate_form_preview,
       constraints: version_label.merge(form_oid: /[A-Za-z0-9_.-]{1,40}/)
  get "studies/:study_id/import" => "spec_imports#new", as: :new_spec_import
  post "studies/:study_id/import/plan" => "spec_imports#plan", as: :plan_spec_import
  # plan の画面（POST の応答）の再読み込みは入力の画面へ
  get "studies/:study_id/import/plan" => redirect("/studies/%{study_id}/import"), constraints: { study_id: /[0-9]+/ }
  post "studies/:study_id/import" => "spec_imports#create", as: :spec_import

  # プロトコル原本（DS-03 9 章）
  get "studies/:study_id/protocols" => "protocol_documents#index", as: :protocol_documents
  post "studies/:study_id/protocols" => "protocol_documents#create"
  get "studies/:study_id/protocols/:id/file" => "protocol_documents#download", as: :download_protocol_document
  post "studies/:study_id/protocols/:id/withdraw" => "protocol_documents#withdraw", as: :withdraw_protocol_document

  # 施設（DS-04 8 章）。施設は試験ごとに持つ（2026-12-16 に試験横断の施設マスタの画面をなくした）
  # 試験の施設（一覧は study.read。施設を限った付与ではその施設の行だけ。追加・変更は site.manage）。一覧は .csv・.xlsx でも書き出す
  get "studies/:study_id/sites" => "study_sites#index", as: :study_sites
  get "studies/:study_id/sites/new" => "study_sites#new", as: :new_study_site
  # 施設名の補完の候補（JSON。医療機関の辞書から。site.manage。DS-04 21.3）
  get "studies/:study_id/sites/institutions" => "study_sites#institutions", as: :study_site_institutions
  post "studies/:study_id/sites" => "study_sites#create"
  get "studies/:study_id/sites/:id" => "study_sites#show", as: :study_site, constraints: { id: /[0-9]+/ }
  patch "studies/:study_id/sites/:id" => "study_sites#update", constraints: { id: /[0-9]+/ }
  post "studies/:study_id/sites/:id/status" => "study_sites#status", as: :study_site_status, constraints: { id: /[0-9]+/ }
  # 施設の削除（準備中・付与が一度もない施設だけ。理由が要る。DS-04 決定 11）
  delete "studies/:study_id/sites/:id" => "study_sites#destroy", constraints: { id: /[0-9]+/ }
  # 施設の一括取り込み（CSV・Excel。DS-04 6 章）: テンプレート → アップロードと差分（plan）→ 変更理由を入れて適用
  get "studies/:study_id/site_import" => "site_imports#new", as: :new_site_import
  get "studies/:study_id/site_import/template" => "site_imports#template", as: :site_import_template
  post "studies/:study_id/site_import/plan" => "site_imports#plan", as: :plan_site_import
  get "studies/:study_id/site_import/plan" => redirect("/studies/%{study_id}/site_import"), constraints: { study_id: /[0-9]+/ }
  post "studies/:study_id/site_import" => "site_imports#create", as: :site_import
  # 施設一覧の入力の形（確認の印と状態。一括取り込みと同じ確かめの画面。2026-12-16）
  post "studies/:study_id/sites/list_edit/plan" => "site_list_edits#plan", as: :plan_site_list_edit
  get "studies/:study_id/sites/list_edit/plan" => redirect("/studies/%{study_id}/sites"), constraints: { study_id: /[0-9]+/ }
  post "studies/:study_id/sites/list_edit" => "site_list_edits#create", as: :site_list_edit
  # 申請（DS-04 7 章。本番の MCP の一括操作）: 決定は施設の一括が site.manage、ユーザーの一括が user.manage（どちらも本人も可）、取り下げは申請者
  get "studies/:study_id/requests" => "change_requests#index", as: :change_requests
  get "studies/:study_id/requests/:id" => "change_requests#show", as: :change_request, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/requests/:id/:decision" => "change_requests#decide", as: :decide_change_request,
       constraints: { id: /[0-9]+/, decision: /approve|reject|withdraw/ }

  # 症例とデータ入力（DS-05 13 章。画面は React・Mantine・Inertia）。一覧・詳細・フォームの閲覧は data.view、
  # 登録・状態・Visit・入力はその施設の data.entry、施設の移動の申請は site.manage（承認は申請の画面）
  get "studies/:study_id/subjects" => "subjects#index", as: :subjects
  post "studies/:study_id/subjects" => "subjects#create"
  get "studies/:study_id/subjects/:id" => "subjects#show", as: :subject, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/subjects/:id/status" => "subjects#status", as: :subject_status, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/subjects/:id/events" => "subjects#open_event", as: :subject_events, constraints: { id: /[0-9]+/ }
  delete "studies/:study_id/subjects/:id/events/:event_id" => "subjects#close_event", as: :subject_event,
                                                          constraints: { id: /[0-9]+/, event_id: /[0-9]+/ }
  post "studies/:study_id/subjects/:id/transfer" => "subjects#transfer", as: :subject_transfer, constraints: { id: /[0-9]+/ }
  # 割付（DS-09 12 章）: 割付の実行（割付の Visit のカード）・緊急キーオープン（JSON。群はダイアログにだけ出す）・層別因子の不一致
  post "studies/:study_id/subjects/:id/randomize" => "subjects#randomize", as: :randomize_subject, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/subjects/:id/emergency_unblind" => "subjects#emergency_unblind", as: :emergency_unblind_subject,
       constraints: { id: /[0-9]+/ }
  get "studies/:study_id/randomization/mismatches" => "randomization_mismatches#index", as: :randomization_mismatches
  # 割付（非盲検。rand.unblinded_view）: 割付の一覧・割付表（確認は JSON）・リプレイ検証・シミュレーション・出力（割付群。export.blinded も。15-8）
  scope "studies/:study_id/randomization", controller: :randomization_unblinded do
    get "allocations" => :allocations, as: :randomization_allocations
    get "lists" => :lists, as: :randomization_lists
    post "lists/preview" => :preview_list, as: :preview_randomization_list
    post "lists" => :create_list, as: nil
    post "lists/:id/retire" => :retire_list, as: :retire_randomization_list, constraints: { id: /[0-9]+/ }
    get "verifications" => :verifications, as: :randomization_verifications
    post "verifications" => :verify, as: nil
    get "verifications/:id" => :verification, as: :randomization_verification, constraints: { id: /[0-9]+/ }
    get "simulations" => :simulations, as: :randomization_simulations
    post "simulations" => :simulate, as: nil
    get "simulations/:id" => :simulation, as: :randomization_simulation, constraints: { id: /[0-9]+/ }, format: false
    get "exports" => :exports, as: :randomization_exports
    post "exports" => :request_export, as: nil
    post "exports/:id/password" => :export_password, as: :randomization_export_password, constraints: { id: /[0-9]+/ }, format: false
    get "exports/:id/files/:name" => :export_file, as: :randomization_export_file,
                                    constraints: { id: /[0-9]+/, name: /[A-Za-z0-9][A-Za-z0-9_.-]{0,199}/ }, format: false
  end
  form_entry = { subject_id: /[0-9]+/, event_id: /[0-9]+/, form_oid: /[A-Z][A-Z0-9_]{1,7}/ }
  scope "studies/:study_id/subjects/:subject_id/events/:event_id/forms/:form_oid", constraints: form_entry do
    get "/" => "form_entries#show", as: :form_entry
    post "/" => "form_entries#update"
    post "evaluate" => "form_entries#evaluate", as: :evaluate_form_entry
    post "reopen" => "form_entries#reopen", as: :reopen_form_entry
    get "history" => "form_entries#history", as: :form_entry_history
  end
  # エディットチェックの実行状況と手動の全例バッチ（DS-06 9 章。閲覧は study.read、実行は check.run）
  # クエリ（DS-07 11 章）: 一覧（CSV）、やりとりのパネル（JSON）、手動クエリの発行、文面の確かめ（JSON）、やりとりの追記
  get "studies/:study_id/queries" => "queries#index", as: :queries
  post "studies/:study_id/queries" => "queries#create"
  get "studies/:study_id/queries/threads" => "queries#threads", as: :query_threads
  get "studies/:study_id/queries/stats" => "queries#stats", as: :query_stats
  get "studies/:study_id/query_drafts" => "query_drafts#index", as: :query_drafts
  get "studies/:study_id/query_drafts/:id" => "query_drafts#show", as: :query_draft, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/query_drafts/:id/approve" => "query_drafts#approve", as: :approve_query_draft, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/query_drafts/:id/reject" => "query_drafts#reject", as: :reject_query_draft, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/queries/check_text" => "queries#check_text", as: :query_check_text
  post "studies/:study_id/queries/:id/respond" => "queries#respond", as: :respond_query, constraints: { id: /[0-9]+/ }
  get "studies/:study_id/check_runs" => "check_runs#index", as: :study_check_runs
  post "studies/:study_id/check_runs" => "check_runs#create"
  post "studies/:study_id/check_runs/trial" => "check_runs#trial", as: :study_check_trial
  # 電子署名・SDV・フリーズとロック（DS-10）。署名は再認証と一緒に JSON で受ける（1 件又はまとめて）
  get "studies/:study_id/signatures" => "signatures#index", as: :signatures
  post "studies/:study_id/signatures" => "signatures#create"
  get "studies/:study_id/sdv" => "sdv#index", as: :sdv_records
  post "studies/:study_id/sdv" => "sdv#create"
  post "studies/:study_id/sdv/revoke" => "sdv#revoke", as: :revoke_sdv_records
  get "studies/:study_id/locks" => "locks#index", as: :locks
  post "studies/:study_id/locks" => "locks#create"
  post "studies/:study_id/locks/release" => "locks#release", as: :release_locks
  post "studies/:study_id/locks/request_release" => "locks#request_release", as: :request_release_locks
  post "studies/:study_id/locks/decide" => "locks#decide", as: :decide_locks
  # キーオープン（DS-09 決定 21・8.1。サイドバーの独立した画面）
  get "studies/:study_id/key_open" => "key_opens#index", as: :key_open
  post "studies/:study_id/key_open" => "key_opens#create", as: :request_key_open
  post "studies/:study_id/key_open/:id/approve" => "key_opens#approve", as: :approve_key_open, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/key_open/:id/reject" => "key_opens#reject", as: :reject_key_open, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/key_open/:id/withdraw" => "key_opens#withdraw", as: :withdraw_key_open, constraints: { id: /[0-9]+/ }
  # 終了とアーカイブ（DS-13 6 章。段階 16）: 試験の終了・再開の申請・承認（電子署名）・却下・取り下げ
  get "studies/:study_id/lifecycle" => "study_lifecycles#index", as: :study_lifecycle
  post "studies/:study_id/lifecycle" => "study_lifecycles#create", as: :request_study_lifecycle
  post "studies/:study_id/lifecycle/archive_retry" => "study_lifecycles#retry_archive", as: :retry_archive_study_lifecycle
  post "studies/:study_id/lifecycle/:id/approve" => "study_lifecycles#approve", as: :approve_study_lifecycle, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/lifecycle/:id/reject" => "study_lifecycles#reject", as: :reject_study_lifecycle, constraints: { id: /[0-9]+/ }
  post "studies/:study_id/lifecycle/:id/withdraw" => "study_lifecycles#withdraw", as: :withdraw_study_lifecycle, constraints: { id: /[0-9]+/ }
  # UAT 展開（DS-11 4 章。下書きの版の画面から。release.request）
  post "studies/:study_id/versions/:label/deploy_uat" => "study_versions#deploy_uat", as: :deploy_uat_study_version,
       constraints: { label: /r[0-9]+/ }
  # 公開（DS-11 5〜11 章）: リリースの画面（版・前提条件・申請と送付・結果の記録・版の履歴。release.request か release.approve）。
  # 本番の承認は申請の画面から（電子署名の再認証と一緒に JSON で受ける）
  package_no = { package_no: /pkg_[0-9A-Z]{26}/ }
  get "studies/:study_id/release" => "releases#show", as: :release
  post "studies/:study_id/release/packages" => "releases#create", as: :release_packages
  post "studies/:study_id/release/packages/:package_no/send" => "releases#resend", as: :resend_release_package, constraints: package_no
  post "studies/:study_id/release/packages/:package_no/result" => "releases#record_result", as: :record_release_package,
       constraints: package_no
  post "studies/:study_id/requests/:id/publish_approve" => "change_requests#publish_approve", as: :publish_approve_change_request,
       constraints: { id: /[0-9]+/ }
  post "studies/:study_id/requests/:id/publish_result" => "change_requests#publish_result", as: :publish_result_change_request,
       constraints: { id: /[0-9]+/ }

  # CRF ライブラリ（DS-03 10 章。登録・承認は全体の library.manage）
  get "library" => "library_forms#index", as: :library_forms
  get "library/new" => "library_forms#new", as: :new_library_form
  post "library" => "library_forms#create"
  get "library/:id" => "library_forms#show", as: :library_form
  post "library/:id/decide" => "library_forms#decide", as: :decide_library_form
  post "library/:id/retire" => "library_forms#retire", as: :retire_library_form

  # 出力の画面（DS-12 7 章）: 依頼・自分の依頼の一覧・ダウンロード（依頼した本人だけ）
  # KRI（DS-12 10 章。15-7）: 施設ごとの集計値の画面（CSV は出力の画面の種類「KRI」）
  get "studies/:study_id/kri" => "kri#index", as: :kri
  get "studies/:study_id/exports" => "exports#index", as: :exports
  post "studies/:study_id/exports" => "exports#create"
  post "studies/:study_id/exports/:id/password" => "exports#password", as: :export_password, constraints: { id: /[0-9]+/ }, format: false
  get "studies/:study_id/exports/:id/files/:name" => "exports#download", as: :export_file,
      constraints: { id: /[0-9]+/, name: /[A-Za-z0-9][A-Za-z0-9_.-]{0,199}/ }, format: false

  # 監査証跡の画面（DS-12 8 章。audit.read）: 監査証跡・アクセスログ・署名の検証の記録・MCP の plan
  scope "studies/:study_id/audit", controller: :audit_trails do
    get "/" => :index, as: :audit_trails
    get "access" => :access, as: :audit_access_logs
    get "verifications" => :verifications, as: :audit_verifications
    post "verifications" => :verify, as: nil
    get "plans" => :plans, as: :audit_plans
    get "plans/:id" => :plan, as: :audit_plan, constraints: { id: /[0-9]+/ }
  end

  # 利用者の管理（全体の user.admin。DS-02 3.1）
  namespace :admin do
    # 全体の監査証跡・アクセスログ（全体の audit.read_global。DS-12 8.1）
    get "audit" => "audit_trails#index", as: :audit_trails
    get "audit/access" => "audit_trails#access", as: :audit_access_logs
    # 全体の監査証跡・アクセスログの出力（15-6）: 自分の依頼の一覧・依頼（今の絞り込み）・ダウンロード（依頼した本人だけ）
    get "audit/exports" => "audit_trails#exports", as: :audit_exports
    post "audit/exports" => "audit_trails#export", as: nil
    post "audit/exports/:id/password" => "audit_trails#password", as: :audit_export_password, constraints: { id: /[0-9]+/ }, format: false
    get "audit/exports/:id/files/:name" => "audit_trails#download", as: :audit_export_file,
        constraints: { id: /[0-9]+/, name: /[A-Za-z0-9][A-Za-z0-9_.-]{0,199}/ }, format: false
    # 医療機関の辞書（全体の institution.manage。DS-04 21 章）: 画面・CSV の取り込み（入れ替え待ち）・入れ替え・取り消し
    get "institutions" => "institutions#index", as: :institutions
    post "institutions" => "institutions#create", as: nil
    post "institutions/:id/apply" => "institutions#apply", as: :apply_institution, constraints: { id: /[0-9]+/ }
    post "institutions/:id/discard" => "institutions#discard", as: :discard_institution, constraints: { id: /[0-9]+/ }
    # 全体のアーカイブ（全体の archive.manage・archive.approve。DS-13 6.4・10・11 章。段階 16 の 16-5）: 一覧・詳細・ファイルごとの
    # ダウンロード・廃棄と保存期間の延長の申請・承認（電子署名。JSON）・却下・取り下げ
    get "archives" => "archives#index", as: :archives
    constraints(number: /arc_[0-9A-Z]{26}/) do
      get "archives/:number" => "archives#show", as: :archive
      get "archives/:number/files/*name" => "archives#download", as: :archive_file,
          constraints: { name: %r{[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*)*} }, format: false
      post "archives/:number/requests" => "archives#create_request", as: :archive_requests
      post "archives/:number/requests/:id/approve" => "archives#approve", as: :approve_archive_request, constraints: { id: /[0-9]+/ }
      post "archives/:number/requests/:id/reject" => "archives#reject", as: :reject_archive_request, constraints: { id: /[0-9]+/ }
      post "archives/:number/requests/:id/withdraw" => "archives#withdraw", as: :withdraw_archive_request, constraints: { id: /[0-9]+/ }
    end
    get "users" => "users#index", as: :users
    post "users" => "users#invite", as: nil
    get "users/:id" => "users#show", as: :user
    # 管理者権限の付け外しと、管理者権限で招待した人への招待の再送（DS-01 5.6。2026-12-14）
    post "users/:id/global_roles" => "users#grant", as: :user_global_roles
    post "users/:id/global_roles/:assignment_id/revoke" => "users#revoke", as: :user_global_role_revoke
    post "users/:id/resend" => "users#resend", as: :user_resend
    # 利用者情報の変更（氏名・メール。DS-02 3.1。2026-12-19）
    post "users/:id/profile" => "users#update_profile", as: :user_profile
    post "users/:id/:operation" => "users#operate", as: :user_operation,
         constraints: { operation: /unlock|disable|enable|reset_mfa|end_sessions|send_password_reset|revoke_oauth/ }
  end

  # OAuth（DS-02 11 章。Doorkeeper）: /oauth/authorize（ログインと同意）・/oauth/token・/oauth/revoke。
  # クライアントの登録の画面（applications）・利用者の認可の一覧（authorized_applications）・token_info は使わない
  use_doorkeeper do
    skip_controllers :applications, :authorized_applications, :token_info
    controllers authorizations: "oauth/authorizations", tokens: "oauth/tokens"
  end
  get ".well-known/oauth-authorization-server" => "well_known#authorization_server"
  get ".well-known/oauth-protected-resource" => "well_known#protected_resource"
  get ".well-known/oauth-protected-resource/mcp" => "well_known#protected_resource"

  # 接続中のアプリ（本人の OAuth の認可の一覧と失効。DS-02 11.7）
  get "connections" => "connections#index", as: :connections
  post "connections/:id/revoke" => "connections#revoke", as: :revoke_connection

  # MCP サーバ（DS-08。Streamable HTTP）。コードの読み直し（開発）に合わせ、呼ぶたびに定数を引く
  mount ->(env) { Mcp::Endpoint.call(env) }, at: "/mcp"

  # プロトコル原本の取り出し（DS-03 9 章）。MCP の protocol_get が返す 5 分・1 回かぎりの URL（ログインなし。トークンは 32 バイトの乱数）
  get "protocol_files/:token" => "protocol_files#show", as: :protocol_file, constraints: { token: /[A-Za-z0-9_-]{43}/ }

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # 開発だけ: 架空の利用者のログインの情報とメール（../devenv/dev_pages.rb。本番に配るものには入らない）
  if Rails.env.development?
    require Rails.root.join("../devenv/dev_pages")
    mount DevPages, at: "/dev"
  end

  # 試験の一覧（利用者が付与を持つ試験だけ。DS-01 4.3）
  root "home#index"
end
