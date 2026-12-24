# frozen_string_literal: true

module Access
  # 標準の管理者権限（DS-01 5.2。正本は config/access/standard_global_roles.yml。2026-12-14 のユーザーの決定）
  #
  #   Access::GlobalRoles.definitions        # => すべての環境の定義（code・name・permissions・envs）
  #   Access::GlobalRoles.for_env            # => 今の環境で付けられる定義
  #   Access::GlobalRoles.grantable?(role)   # => 今の環境の標準の管理者権限で、DB の権限が定義と同じか
  #   Access::GlobalRoles.sync!              # Db::Scope.write の中で。今の環境の定義を DB に入れる（=> 変えたロールのコード）
  #
  # - 環境は EDC_ENVIRONMENT（Mcp::Settings.env）。production のほか（uat・dev）は uat の一覧を使う。
  # - DB に入れるのは導入と版の更新の手順（bin/rails edc:access:global_roles）。付与のときには入れない（画面の操作で
  #   ロールの権限が変わらないように）。定義から外したロールは DB に残るが、新しく付けられない（付与の取り消しはできる）。
  module GlobalRoles
    ENVS = %w[uat production].freeze
    CODE_FORMAT = /\A[A-Z][A-Z0-9_]{1,29}\z/

    module_function

    def definitions
      @definitions ||= begin
        roles = YAML.safe_load_file(Rails.root.join("config/access/standard_global_roles.yml")).fetch("roles")
        roles.each { check!(_1) }
        dup = roles.map { _1["code"] }.tally.select { |_, n| n > 1 }.keys
        raise ArgumentError, "標準の管理者権限のコードが重なっています: #{dup.join(', ')}" if dup.any?

        roles.map(&:freeze).freeze
      end
    end

    def env = Mcp::Settings.env == "production" ? "production" : "uat"

    def for_env(env = self.env) = definitions.select { _1.fetch("envs").include?(env) }

    def definition(code, env = self.env) = for_env(env).find { _1["code"] == code }

    def grantable?(role)
      d = definition(role.code)
      !d.nil? && role.study_id.nil? && role.active && role.permissions.sort == d.fetch("permissions").sort
    end

    def sync!(env = self.env)
      for_env(env).filter_map do |d|
        attrs = { name_ja: d.dig("name", "ja"), name_en: d.dig("name", "en"), permissions: d.fetch("permissions"),
                  blinded: true, active: true }
        role = Role.lock.find_by(study_id: nil, code: d.fetch("code"))
        if role.nil?
          role = Role.create!(study_id: nil, code: d.fetch("code"), **attrs)
          Audit.record(action: "role.create", study: :global, target: role, target_ref: role.code,
                       new_value: { code: role.code, permissions: role.permissions, name_ja: role.name_ja, name_en: role.name_en })
          next role.code
        end

        old = attrs.keys.to_h { [ _1, role.public_send(_1) ] }
        next if old == attrs

        role.update!(attrs)
        changed = attrs.keys.reject { old[_1] == attrs[_1] }
        Audit.record(action: "role.update", study: :global, target: role, target_ref: role.code,
                     old_value: old.slice(*changed), new_value: attrs.slice(*changed))
        role.code
      end
    end

    def check!(d)
      code = d["code"].to_s
      raise ArgumentError, "標準の管理者権限のコードの形が違います: #{code}" unless code.match?(CODE_FORMAT)
      raise ArgumentError, "標準の管理者権限 #{code} の名前（ja）がありません" if d.dig("name", "ja").to_s.strip.empty?

      perms = Array(d["permissions"])
      raise ArgumentError, "標準の管理者権限 #{code} に権限がありません" if perms.empty?

      not_global = perms.reject { Rules.global?(_1) }
      raise ArgumentError, "標準の管理者権限 #{code} に全体でない権限があります: #{not_global.join(', ')}" if not_global.any?

      envs = Array(d["envs"])
      raise ArgumentError, "標準の管理者権限 #{code} の envs が違います: #{envs.join(', ')}" if envs.empty? || (envs - ENVS).any?
    end
  end
end
