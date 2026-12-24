# frozen_string_literal: true

module Access
  # 権限の一覧と職務分離の規則（DS-01 5.1・5.5）。正本は config/access/permissions.yml・sod.yml
  module Rules
    SCOPES = %w[study study_site global].freeze

    module_function

    def permissions
      @permissions ||= load_yaml("permissions.yml").fetch("permissions").transform_values { |v| v.fetch("scope") }.freeze
    end

    # 画面で権限を並べる区分（{ 区分 => [権限, ...] }。区分は groups の順、権限は一覧の順。試験の画面のロールの表）
    def permission_groups
      @permission_groups ||= begin
        yaml = load_yaml("permissions.yml")
        by_group = yaml.fetch("permissions").group_by { |_, v| v.fetch("group") }
        unknown = by_group.keys - yaml.fetch("groups")
        raise ArgumentError, "知らない区分です: #{unknown.join(', ')}" if unknown.any?

        yaml.fetch("groups").to_h { |g| [ g, by_group.fetch(g, []).map(&:first).freeze ] }.freeze
      end
    end

    def sod_rules
      @sod_rules ||= load_yaml("sod.yml").fetch("sod").map(&:freeze).freeze
    end

    # 施設単位のロールと試験全体の付与を同じ人に併せて持たせない規則（DS-01 5.5。2026-12-16 のユーザーの決定）
    def site_role_exclusive
      @site_role_exclusive ||= load_yaml("sod.yml").fetch("site_role_exclusive").freeze
    end

    # 施設を限らない付与でも施設単位のロールと併せて持てる、見るだけの権限か（研究事務局）
    def observe_only?(perms) = (perms - site_role_exclusive.fetch("observe_only")).empty?

    def scope_of(permission)
      permissions.fetch(permission) { raise ArgumentError, "知らない権限です: #{permission}" }
    end

    def global?(permission) = scope_of(permission) == "global"

    # 施設を限った付与では効かない（範囲が「試験・施設」でない）権限。これを持つロールは施設を限って付与できない
    # （DS-01 5.1。2026-12-21 のユーザーの決定。Access::Grant・Users::BulkPlan）
    def study_wide_permissions(perms) = perms.reject { scope_of(_1) == "study_site" }

    # 全体の権限は試験なしで、試験の権限は試験を指定して判定する
    def check_target!(permission, study:)
      if global?(permission)
        raise ArgumentError, "#{permission} は全体の権限です（試験を指定しない）" if study
      elsif study.nil?
        raise ArgumentError, "#{permission} は試験を指定して判定します"
      end
    end

    # 権限の集合が破る職務分離の規則（DS-01 5.5）
    def sod_violations(perms)
      set = perms.to_set
      sod_rules.select { |r| r["left"].any? { set.include?(_1) } && r["right"].any? { set.include?(_1) } }
    end

    def load_yaml(name)
      YAML.safe_load_file(Rails.root.join("config/access", name))
    end
  end
end
