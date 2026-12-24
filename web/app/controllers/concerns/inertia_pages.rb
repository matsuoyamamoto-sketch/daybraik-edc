# frozen_string_literal: true

# React・Mantine の画面（Inertia）にすべて渡す値（shared）。画面は render inertia: "フォルダ/名前", props: {…}。
# 2026-12-07 のユーザーの決定で画面を React に移し、2026-12-08 の決定で ERB の画面をすべて移した（DS-05 19 章）。
# ApplicationController が読み込むため、ログイン前の画面と OAuth の同意の画面（Doorkeeper）にも同じ値を渡す。
#   アプリ名・環境・ログイン中の利用者・サイドバー・無操作の時間切れ・文言・ログアウトの URL
module InertiaPages
  extend ActiveSupport::Concern

  # 画面の文言として渡すサーバの言語ファイルの名前空間（frontend.*.yml の frontend: のほか）。画面は t("identity.login_title")
  # のように引く。frontend: の最上位の名前と重ねない（page_messages が確かめる）
  MESSAGE_SCOPES = %w[app identity account home members admin access studies study_build protocol_documents library
                      sites institutions change_requests release oauth connections checks queries randomization signatures sdv locks audit exports kri
                      lifecycle archives].freeze

  included do
    # MCP を使える人かは、試験スコープの外（すべての試験）で先に引いておく（画面は試験スコープの中で描くことがあるため）
    before_action :ai_tools_user?, if: -> { Current.actor && request.format.html? }

    inertia_share do
      {
        app: { name: t("app.name"), locale: I18n.locale.to_s, environment: Mcp::Settings.env, software: SoftwareInfo.props },
        # ai_tools: 「Claude Code を開く」と「接続中のアプリ」を出すか（AI の下書きを作れる人。DS-08 決定 12）
        # menu: ヘッダーの利用者のメニュー（アカウント・MCP の接続。MCP の接続は MCP を使える人だけ。段階 24-2 でサイドバーから移した）
        current_user: Current.actor && { name: Current.actor.display_name, login: Current.actor.login, ai_tools: ai_tools_user?,
                                         menu: { account: account_path, connections: (connections_path if ai_tools_user?) } },
        # この環境の MCP（Claude Code に登録する名前・URL・登録のコマンド）。MCP を使える人だけ（2026-12-13）
        mcp_server: (ai_tools_user? ? mcp_server_props : nil),
        nav: nav_sections,
        # サイドバーの一番上の試験の欄（試験 ID・試験名・状態。試験の画面だけ。段階 24-2）
        nav_study: Current.actor && nav_study_props,
        nav_active: @nav_active,
        session_timeout: { idle_seconds: Identity::Settings.idle_timeout.to_i, warning_seconds: Identity::Settings.idle_warning.to_i,
                           extend_path: session_extend_path, login_path: login_path },
        password_expires_at: password_expiry_notice&.iso8601,
        # テスト用の役（DS-01 5.7）: 切り替えている役の帯と、この試験の切り替えの選択肢
        test_role: Current.actor && test_role_props,
        # 終了した試験の帯（DS-13 4.3。2026-12-18 のユーザーの選択「帯と分かる文」。ボタンは隠さず、押すと「試験は終了しています」）
        study_closed: Current.actor && study_closed_props,
        messages: InertiaRails.once(key: "page_messages.#{I18n.locale}") { page_messages },
        logout_path: logout_path
      }
    end
  end

  private

  # テスト用の役（DS-01 5.7）。切り替えている役（帯・やめるボタン）と、試験の画面でその試験の uat.test のふだんの付与があるときの
  # 切り替えの選択肢（UAT 用の施設と施設単位のロール）。どちらもなければ nil（本番環境は Access::TestRole.load が空を返す）
  def test_role_props
    state = Current.test_role or return nil
    active = state.active
    sid = params[:study_id] && Integer(params[:study_id], exception: false)
    switch = sid && state.study_ids.include?(sid) ? test_role_switch(sid) : nil
    return nil if active.nil? && switch.nil?

    { active: active && { site: active.site_code, site_name: active.site_name, role: active.role_code, role_name: active.role_name,
                          study_id: active.study_id, site_id: active.site_id, role_id: active.role_id },
      end_url: test_role_path, switch: }
  end

  def test_role_switch(sid)
    options = Db::Scope.active? ? Access::TestRole.options(sid) : Db::Scope.read(request_ctx, studies: [ sid ]) { Access::TestRole.options(sid) }
    return nil if options[:sites].empty? || options[:roles].empty?

    options.merge(url: study_test_role_path(sid))
  end

  CLOSED_SQL = "SELECT status, closed_at, archived_at FROM studies WHERE id = $1"

  # 試験の画面（URL に試験 ID がある）で、試験が終了・アーカイブ済み・廃棄済みなら帯の値（状態・日時・「終了とアーカイブ」の画面へのリンク）
  def study_closed_props
    return nil if params[:study_id].blank? || Db::Scope.current&.unblinded

    status, closed_at, archived_at = in_study_scope { ApplicationRecord.lease_connection.select_rows(CLOSED_SQL, "InertiaPages", [ study_id ]).first }
    return nil unless %w[closed archived disposed].include?(status)

    at = status == "closed" ? closed_at : archived_at
    link = all_sites?("study.lifecycle") || all_sites?("study.lifecycle_approve")
    { status:, at: at && Signatures::Display.time(at, nil), url: link ? study_lifecycle_path(study_id) : nil }
  end

  def page_messages
    MESSAGE_SCOPES.each_with_object(I18n.t("frontend").dup) do |scope, out|
      raise ArgumentError, "frontend: と同じ名前の名前空間 #{scope} は渡せません" if out.key?(scope.to_sym)

      out[scope.to_sym] = I18n.t(scope)
    end
  end

  # サイドバー。試験の画面（URL に試験 ID がある）では、その試験の画面を権限に応じて出す。
  # 試験の画面は 5 つの見出し（試験とデータ・確認と承認・割付・準備と運用・出力と監査）で区切る（段階 24-2。2026-12-21 のユーザーの選択
  # 「5 つの見出しで区切る」）。並び順は前のまま（見出しを挟むだけ）。見出しの下に 1 つもなければ見出しも出さない
  def nav_sections
    return [] unless Current.actor

    sections = []
    if params[:study_id].present?
      data = [ nav_link(:study, study_path(study_id)) ] # 試験を一番上に（ユーザーの指示 2026-12-09）
      data << nav_link(:subjects, subjects_path(study_id)) if can?("data.view")
      data << nav_link(:queries, queries_path(study_id)) if can?("query.read")
      review = []
      review << nav_link(:signatures, signatures_path(study_id)) if study_review_settings.sig_enabled && can?("form.sign")
      review << nav_link(:sdv, sdv_records_path(study_id)) if study_review_settings.sdv_enabled && can?("sdv.record")
      review << nav_link(:locks, locks_path(study_id)) if can?("form.lock") || can?("form.unlock_approve")
      # キーオープン（DS-09 8.1）: 割付のある試験で申請か承認の権限を持つ人（2026-12-15 のユーザーの選択でフリーズとロックの下に独立させた）
      review << nav_link(:key_open, key_open_path(study_id)) if randomized_study? && (can?("rand.key_open_request") || can?("rand.key_open_approve"))
      # 終了とアーカイブ（DS-13。2026-12-18 のユーザーの選択でキーオープンの下に独立させた）: 試験全体の申請か承認の権限を持つ人
      review << nav_link(:lifecycle, study_lifecycle_path(study_id)) if all_sites?("study.lifecycle") || all_sites?("study.lifecycle_approve")
      rand = []
      rand << nav_link(:rand_mismatches, randomization_mismatches_path(study_id)) if randomized_study? && all_sites?("data.view")
      rand << nav_link(:rand_unblinded, randomization_allocations_path(study_id)) if randomized_study? && can?("rand.unblinded_view")
      # 施設に限った付与の人は、今の版の概要と CRF 見本だけの画面へ（DS-03 11 章）
      setup = [ nav_link(:versions, study_wide? ? study_versions_path(study_id) : study_crf_overview_path(study_id)) ]
      setup << nav_link(:release, release_path(study_id)) if can?("release.request") || can?("release.approve") # DS-11
      setup << nav_link(:sites, study_sites_path(study_id))
      # 申請（DS-04 7 章）: 決められる人（施設の一括 site.manage・ユーザーの一括 user.manage（施設を限らない付与）・公開 release.approve）
      setup << nav_link(:requests, change_requests_path(study_id)) if can?("site.manage") || all_sites?("user.manage") || can?("release.approve")
      setup << nav_link(:protocols, protocol_documents_path(study_id))
      setup << nav_link(:members, study_members_path(study_id)) if can?("user.manage")
      reports = []
      reports << nav_link(:kri, kri_path(study_id)) if can?("kri.read") && all_sites?("kri.read") # DS-12 10 章（試験全体の付与。15-7）
      reports << nav_link(:exports, exports_path(study_id)) if Exports::Request.allowed_kinds(request_ctx, study_id).any? # DS-12 7 章（記録は種類ごとの権限。15-6）
      reports << nav_link(:audit, audit_trails_path(study_id)) if can?("audit.read") # DS-12 8 章
      { data:, review:, randomization: rand, setup:, reports: }.each do |key, links|
        sections << { key: "study_#{key}", label: t("frontend.nav.groups.#{key}"), links: } if links.any?
      end
    end
    # アカウントと MCP の接続はヘッダーの利用者のメニュー（current_user の menu。段階 24-2）
    common = [ nav_link(:home, root_path) ]
    common << nav_link(:admin_users, admin_users_path) if admin_user?
    common << nav_link(:global_audit, admin_audit_trails_path) if global_audit_user? # 全体の audit.read_global（DS-12 8.1）
    common << nav_link(:institutions, admin_institutions_path) if institution_manager? # 全体の institution.manage（DS-04 21 章）
    common << nav_link(:archives, admin_archives_path) if archive_user? # 全体の archive.manage・archive.approve（DS-13。段階 16 の 16-5）
    sections << { key: "general", label: t("frontend.nav.general"), links: common }
  end

  NAV_STUDY_SQL = "SELECT oid, name_ja, name_en, status FROM studies WHERE id = $1"

  # サイドバーの一番上の試験の欄（段階 24-2）: 試験 ID・試験名（英語の画面では英語の名前があればそれ）・状態。試験の画面だけ
  def nav_study_props
    return nil if params[:study_id].blank? || Db::Scope.current&.unblinded

    oid, name_ja, name_en, status = in_study_scope { ApplicationRecord.lease_connection.select_rows(NAV_STUDY_SQL, "InertiaPages", [ study_id ]).first }
    return nil unless oid

    name = I18n.locale == :en && name_en.present? ? name_en : name_ja
    { oid:, name:, status:, status_label: t("studies.statuses.#{status}", default: status), url: study_path(study_id) }
  end

  def nav_link(key, href) = { key: key.to_s, label: t("frontend.nav.#{key}"), href: }

  # この環境の MCP: Claude Code に登録する名前・URL・登録のコマンド・起動用プログラムの準備のコマンド（環境ごとに認可を分ける。2026-12-13・23）
  def mcp_server_props
    { name: Mcp::Settings.claude_code_server_name, url: Mcp::Settings.resource, add_command: Mcp::Settings.claude_code_add_command,
      setup_command: Mcp::Settings.claude_code_setup_command }
  end

  # 「Claude Code を開く」と「接続中のアプリ」を出すか（MCP のツールと同じ規則。DS-08 決定 12）: 試験の画面ではその試験で、
  # ほかの画面ではどれかの試験で AI の下書きを作れる人。要求の中で 1 回だけ引く
  def ai_tools_user?
    return false unless Current.actor
    return @ai_tools_user unless @ai_tools_user.nil?

    perms = Mcp::Policy.permissions_by_study(request_ctx)
    @ai_tools_user = params[:study_id].present? ? Mcp::Policy.ai_study?(perms[study_id]) : Mcp::Policy.ai_user?(perms)
  end

  # 割付のある試験か（spec の randomization。DS-09）。要求の中で 1 回だけ読む
  def randomized_study?
    return @randomized_study unless @randomized_study.nil?

    @randomized_study = in_study_scope do
      version = DataCapture::Definition.current_version(study_id)
      Randomization::Design.any?(version && DataCapture::Definition.for_version(version))
    end
  end

  # 署名・SDV の設定（DS-10 3 章）。要求の中で 1 回だけ読む
  def study_review_settings
    @study_review_settings ||= in_study_scope { Signatures::Settings.for(study_id) }
  end

  def all_sites?(permission) = in_study_scope { Sites::Visibility.all_sites?(request_ctx, study_id, permission) }

  # 主の接続の試験スコープ（描画が Db::Scope.read の中ならそのまま。非盲検の接続の中では描かない）
  def in_study_scope(&)
    raise Db::Scope::Error, "非盲検の接続の中で画面を描かない" if Db::Scope.current&.unblinded

    Db::Scope.active? ? yield : Db::Scope.read(request_ctx, studies: [ study_id ], &)
  end
end
