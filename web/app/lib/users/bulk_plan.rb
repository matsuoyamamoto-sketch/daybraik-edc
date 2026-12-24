# frozen_string_literal: true

module Users
  # 利用者の一括の招待・付与・取り消しの計画（DS-02 9 章、DS-08 6.3。2026-12-19 のユーザーの決定）。何も書かない計算で、
  # MCP の user_plan・適用（UAT）・申請（本番）・申請の承認で同じ
  #
  #   plan = Users::BulkPlan.build(ctx, study:, rows:)  # Db::Scope の中で（適用・承認は書き込みのスコープの中で計算し直す）
  #
  # rows は MCP の user_plan の rows の形（文字列のキー: action（grant・revoke）・email・name・role（ロールのコード）・site（施設番号））。
  # 利用者はメール（大小文字を問わない）で照合する（1 人 1 アカウント、URS-USR-002）:
  # - grant: 登録済みのアカウントなら付与（無効のアカウントは断る。同じ付与があれば変えない。職務分離・施設単位のロールと施設を
  #   限らない付与の併用は Access::Grant と同じ規則で断る）。登録がなければ本人確認待ち（invite。氏名が必須。同じ待ちがあれば変えない）
  # - revoke: 有効な付与の取り消し（ない付与は警告だけ）。本人確認待ちは取り消せない（画面で人が取り消す）。利用者を管理できる
  #   最後の人（施設を限らない user.manage）は取り消せない（Access::Revoke と同じ）
  # 取り消しを先に数えてから付与を確かめる（適用の順と同じ）
  class BulkPlan
    MAX_ROWS = 500
    KEYS = %w[action email name role site].freeze
    ACTIONS = %w[grant revoke].freeze
    NAME_MAX = 100

    def self.build(_ctx, study:, rows:) = new(study, rows).build

    def initialize(study, rows)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @input = rows
      @bad = Set.new # 形式のエラーがあり、照合しない行
    end

    def build
      @study = Study.find(@study_id)
      @rows = []
      @plan = Plan.new(study: @study, rows: @rows)
      return @plan.finish unless rows_ok?

      @input.each_with_index { |raw, i| @rows << normalize(raw, i) }
      check_duplicates
      load_state
      matched = @rows.each_with_index.reject { |_, i| @bad.include?(i) }
      matched.each { |row, i| match_revoke(row, i) if row["action"] == "revoke" }
      check_last_manager
      matched.each { |row, i| match_grant(row, i) if row["action"] == "grant" }
      @plan.finish
    end

    private

    def t(key, **) = I18n.t("users.plan.#{key}", **)

    def error(path, message, row: nil)
      @bad << row if row
      @plan.error(path, message)
      nil
    end

    def rows_ok?
      unless @input.is_a?(Array) && @input.any?
        error("rows", t(:no_rows))
        return false
      end
      return true if @input.size <= MAX_ROWS

      error("rows", t(:too_many_rows, max: MAX_ROWS, count: @input.size))
      false
    end

    # ---- 行の形と値の形式
    def normalize(raw, i)
      path = "rows/#{i}"
      return error(path, t(:row_shape), row: i) || {} unless raw.is_a?(Hash)

      raw = raw.transform_keys(&:to_s)
      unknown = raw.keys - KEYS
      error(path, t(:unknown_keys, keys: unknown.join(", ")), row: i) if unknown.any?
      row = KEYS.to_h { [ _1, raw[_1].nil? ? nil : raw[_1].to_s.strip.presence ] }.compact
      error("#{path}/action", t(:action, value: row["action"]), row: i) unless ACTIONS.include?(row["action"])
      email = row["email"].to_s
      error("#{path}/email", t(:email, value: email), row: i) unless email.match?(User::EMAIL_FORMAT) && email.downcase.match?(User::LOGIN_FORMAT)
      error("#{path}/role", t(:role_required), row: i) unless row["role"]
      error("#{path}/name", t(:name_too_long, max: NAME_MAX), row: i) if row["name"].to_s.length > NAME_MAX
      row
    end

    # 同じ人（メールの大小文字は問わない）・ロール・施設の行は 1 つだけ（付与と取り消しを並べない）
    def check_duplicates
      first = {}
      @rows.each_with_index do |row, i|
        next if @bad.include?(i)

        key = [ row["email"].downcase, row["role"], row["site"] ]
        if first.key?(key)
          error("rows/#{i}", t(:duplicate, email: row["email"], row: first[key]), row: i)
        else
          first[key] = i
        end
      end
    end

    def load_state
      @roles = Role.where(study_id: @study_id).index_by(&:code)
      @sites = StudySite.where(study_id: @study_id).index_by(&:site_code)
      emails = @rows.filter_map { _1["email"]&.downcase }.uniq
      users = emails.empty? ? [] : User.where(kind: "human").where("lower(email) IN (?)", emails).to_a
      @users = users.index_by { _1.email.downcase }
      @held = RoleAssignment.active.where(study_id: @study_id, user_id: users.map(&:id)).includes(:role).to_a.group_by(&:user_id)
      @pending = PendingInvitation.pending.where(study_id: @study_id).to_set { [ _1.email.downcase, _1.role_id, _1.site_id ] }
      @revoked = Set.new
      @planned = Hash.new { |h, k| h[k] = [] } # 利用者 ID => この plan で付与する [ロール, 施設 ID]
    end

    # ロール・施設を引く。なければエラーで nil
    def target(row, i)
      path = "rows/#{i}"
      role = @roles[row["role"]] or return error("#{path}/role", t(:unknown_role, role: row["role"]))
      return [ role, nil ] unless row["site"]

      site = @sites[row["site"]] or return error("#{path}/site", t(:unknown_site, site: row["site"]))
      [ role, site ]
    end

    def base(row, i, role, site)
      { "row" => i, "email" => row["email"], "role" => role.code, "role_id" => role.id, "site" => site&.site_code, "site_id" => site&.site_id }
    end

    # ---- 取り消し
    def match_revoke(row, i)
      found = target(row, i) or return
      role, site = found
      email = row["email"].downcase
      user = @users[email]
      assignment = user && Array(@held[user.id]).find do |a|
        a.role_id == role.id && a.site_id == site&.site_id && !@revoked.include?(a.id)
      end
      if assignment
        @revoked << assignment.id
        @plan.add_change(base(row, i, role, site).merge("kind" => "revoke", "user_id" => user.id, "assignment_id" => assignment.id))
      elsif @pending.include?([ email, role.id, site&.site_id ])
        error("rows/#{i}", t(:revoke_pending, email: row["email"]))
      else
        @plan.warning("rows/#{i}", t(:nothing_to_revoke, email: row["email"], role: role.code))
        @plan.unchanged += 1
      end
    end

    # 終了していない試験では、利用者を管理できる（施設を限らない user.manage の使用中のロールを持つ）有効な人を 0 にしない
    def check_last_manager
      return if @study.closed? || @revoked.empty?

      managers = RoleAssignment.active.joins(:role, :user)
                               .where(study_id: @study_id, site_id: nil, roles: { active: true }, users: { status: "active" })
                               .where("'user.manage' = ANY (roles.permissions)").pluck(:id, :user_id)
      return if managers.none? { |id, _| @revoked.include?(id) }
      return if managers.any? { |id, _| !@revoked.include?(id) }

      row = @plan.changes.find { |c| c["kind"] == "revoke" && managers.any? { |id, _| id == c["assignment_id"] } }
      error("rows/#{row['row']}", t(:last_manager))
    end

    # ---- 付与と本人確認待ち
    def match_grant(row, i)
      found = target(row, i) or return
      role, site = found
      path = "rows/#{i}"
      return error("#{path}/role", t(:role_inactive, role: role.code)) unless role.active
      return error("#{path}/site", t(:site_required, role: role.code)) if role.site_scoped && site.nil?
      return error("#{path}/site", t(:study_wide_role, role: role.code)) if site && !role.site_scoped && site_limit_denied?(role)
      return error("#{path}/site", t(:site_cancelled, site: site.site_code)) if site&.status == "cancelled"

      email = row["email"].downcase
      user = @users[email]
      user ? grant(row, i, role, site, user) : invite(row, i, role, site, email)
    end

    # 施設を限ると効かない権限のあるロールは施設を限って付与できない（Access::Grant と同じ。DS-01 5.1。2026-12-21）
    def site_limit_denied?(role) = Access::Rules.study_wide_permissions(role.permissions).any?

    def grant(row, i, role, site, user)
      path = "rows/#{i}"
      return error("#{path}/email", t(:user_disabled, email: row["email"])) if user.disabled?

      held = Array(@held[user.id]).reject { @revoked.include?(_1.id) }.map { [ _1.role, _1.site_id ] } + @planned[user.id]
      return @plan.unchanged += 1 if held.any? { |r, site_id| r.id == role.id && site_id == site&.site_id }

      violations = Access::Grant.sod_violations(held.map { |r, _| r.permissions }, role)
      return error(path, t(:sod, email: row["email"], reasons: ListText.join(violations.map { _1["reason"] }, :comma))) if violations.any?
      if Access::Grant.site_role_conflict?(held.map { |r, site_id| [ r.site_scoped, site_id, r.permissions ] }, role, site&.site_id)
        return error(path, t(:site_role_exclusive, email: row["email"]))
      end

      @planned[user.id] << [ role, site&.site_id ]
      @plan.add_change(base(row, i, role, site).merge("kind" => "grant", "user_id" => user.id))
    end

    def invite(row, i, role, site, email)
      return error("rows/#{i}/name", t(:name_required, email: row["email"])) unless row["name"]
      return error("rows/#{i}/email", t(:login_conflict, email: row["email"])) if User.login_conflict(email)
      return @plan.unchanged += 1 if @pending.include?([ email, role.id, site&.site_id ])

      @plan.add_change(base(row, i, role, site).merge("kind" => "invite", "name" => row["name"]))
    end
  end
end
