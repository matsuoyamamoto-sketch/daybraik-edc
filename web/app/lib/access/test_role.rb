# frozen_string_literal: true

module Access
  # テスト用の役（DS-01 5.7。2026-12-16 のユーザーの決定）
  #
  # UAT・開発で、uat.test を持つ人（標準では DM・LEAD_DM）が、UAT 用の施設（T01〜T03）の施設単位のロール（PI・SUBI・CRC など）に
  # 画面でその場で切り替えて、施設の担当者の操作を試す。
  # - 切り替えている間は、その役の権限だけで判定する（自分のほかの付与・管理者権限は効かない。DB のビュー access_effective_permissions）。
  # - 記録は本人の名前で残り、監査証跡に印（施設番号/ロールのコード。列 test_role）が付く。
  # - 役の行は role_assignments（test）に残し、同じ施設・ロールなら使い回す。付与の一覧・職務分離・試験スコープには入らない。
  #   テスト用の責任医師（form.sign）は施設の登録開始の責任医師に数える（study_site_has_pi）。
  # - 本番環境では使えない（DB のトリガが役の行を拒む）。MCP は切り替えない（画面のセッションだけ）。
  #
  #   Access::TestRole.load(ctx, session)   # 要求のはじめ（Authentication）。=> State
  #   Access::TestRole.options(study_id)    # 切り替えの選択肢（Db::Scope の中で呼ぶ）
  module TestRole
    extend Db::Connection

    SITE_CODES = Studies::Create::UAT_SITES

    # active: 切り替えている役（なければ nil）、study_ids: uat.test のふだんの付与がある試験（切り替えの選択肢を出す試験）
    State = Data.define(:active, :study_ids)
    Active = Data.define(:id, :study_id, :study_oid, :site_id, :site_code, :site_name, :role_id, :role_code, :role_name)

    ACTIVE_SQL = <<~SQL.squish
      SELECT ra.id, ra.study_id, st.oid, ra.site_id, ss.site_code, ss.name_ja, ss.name_en, r.id, r.code, r.name_ja, r.name_en
        FROM role_assignments ra JOIN roles r ON r.id = ra.role_id JOIN studies st ON st.id = ra.study_id
        JOIN study_sites ss ON ss.study_id = ra.study_id AND ss.site_id = ra.site_id
       WHERE ra.id = $1 AND ra.user_id = $2 AND ra.test AND ra.revoked_at IS NULL AND r.active AND r.site_scoped
         AND ss.status <> 'cancelled' AND ss.site_code = ANY ($3::text[])
    SQL
    STUDIES_SQL = <<~SQL.squish
      SELECT DISTINCT study_id FROM access_effective_permissions
       WHERE user_id = $1 AND permission = 'uat.test' AND study_id IS NOT NULL ORDER BY 1
    SQL
    SITES_SQL = <<~SQL.squish
      SELECT site_id, site_code, name_ja, name_en FROM study_sites
       WHERE study_id = $1 AND site_code = ANY ($2::text[]) AND status <> 'cancelled' ORDER BY site_code
    SQL
    ROLES_SQL = "SELECT id, code, name_ja, name_en FROM roles WHERE study_id = $1 AND site_scoped AND active ORDER BY id"
    NONE = State.new(active: nil, study_ids: []).freeze

    module_function

    def enabled? = Mcp::Settings.env != "production"

    def codes_param = "{#{SITE_CODES.join(',')}}"

    # 要求のはじめ（Authentication）。ctx はテスト用の役を入れない本人の文脈。
    # 切り替えた役が使えなくなっていたら（uat.test のふだんの付与の取り消し・役の行の取り消し・ロールの使用終了・施設の中止）
    # セッションから外す（ふだんの権限に戻る）
    def load(ctx, session)
      return NONE unless enabled?

      active_id = session.test_assignment_id
      active, study_ids = Db::Scope.read(ctx, studies: :all) do
        ids = conn.select_values(STUDIES_SQL, "Access::TestRole", [ ctx.actor.id ]).map(&:to_i)
        row = active_id && conn.select_rows(ACTIVE_SQL, "Access::TestRole", [ active_id, ctx.actor.id, codes_param ]).first
        [ row && ids.include?(row[1].to_i) ? to_active(row) : nil, ids ]
      end
      clear!(ctx, session) if active_id && active.nil?
      State.new(active:, study_ids:)
    end

    # 切り替えの選択肢: その試験の UAT 用の施設（中止を除く）と、施設単位の有効なロール。Db::Scope の中で呼ぶ
    def options(study_id)
      sites = conn.select_rows(SITES_SQL, "Access::TestRole", [ study_id, codes_param ])
      roles = conn.select_rows(ROLES_SQL, "Access::TestRole", [ study_id ])
      { sites: sites.map { |id, code, ja, en| { id: id.to_i, code:, name: Localized.pick(ja, en) } },
        roles: roles.map { |id, code, ja, en| { id: id.to_i, code:, name: Localized.pick(ja, en) } } }
    end

    def to_active(row)
      id, study_id, oid, site_id, site_code, site_ja, site_en, role_id, role_code, role_ja, role_en = row
      Active.new(id: id.to_i, study_id: study_id.to_i, study_oid: oid, site_id: site_id.to_i, site_code:,
                 site_name: Localized.pick(site_ja, site_en), role_id: role_id.to_i, role_code:, role_name: Localized.pick(role_ja, role_en))
    end

    def clear!(ctx, session)
      Db::Scope.write(ctx, studies: []) { UserSession.where(id: session.id).update_all(test_assignment_id: nil) }
      session.test_assignment_id = nil
    end
  end
end
