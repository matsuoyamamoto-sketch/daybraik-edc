# frozen_string_literal: true

require "set"

module Mcp
  # ツールの認可の表（MCP 設計書 3 章、DS-08 3 章）。policy.json と tools.<env>.json（mcp/schema/generated の写し）を正とし、
  # ツールごとの権限を Ruby のコードに書かない
  #
  # ツールを使えるのは「環境で公開 ∩ トークンのスコープ ∩ 利用者のいずれかの試験ロールの権限（permission のないツールは誰でも）」。
  # この版で作ったツールだけを一覧に出す（Mcp::Tools::REGISTRY。まだないツールは一覧にも出さない）
  module Policy
    Tool = Data.define(:name, :kind, :scope, :permission, :effect, :filter_required, :study_scoped, :definition) do
      def plan? = kind == "plan"
      def apply? = kind == "apply"
      def published? = effect != "none"
    end

    # MCP を使える試験（2026-12-12 のユーザーの決定。DS-08 決定 12）: AI の下書きを作れる権限（spec の AI の下書きは spec.define、
    # クエリの AI の下書きは query.draft）のどちらかを持つ試験だけ。試験 A で CRC、試験 B で DM の人は、B だけで使え、A は MCP からは
    # 見えない（試験の一覧にも出さない）。どの試験でも持たない人には、トークンがあってもツールを見せず、呼べない。
    # OAuth の同意の画面は変えない。画面の「Claude Code を開く」と「接続中のアプリ」も同じ規則で出す（試験の画面ではその試験で判定）
    AI_DRAFT_PERMISSIONS = %w[spec.define query.draft].freeze

    PERMISSIONS_SQL = <<~SQL.squish
      SELECT DISTINCT study_id, permission FROM access_effective_permissions WHERE user_id = $1 AND study_id IS NOT NULL
    SQL

    module_function

    def policy = @policy ||= JSON.parse(Settings.policy_file.read(encoding: "UTF-8")).freeze
    def limits = policy.fetch("limits")

    # この環境の定義（tools/list で返す形）と権限の表。名前 => Tool
    def tools
      @tools ||= begin
        defs = JSON.parse(Settings.tools_file.read(encoding: "UTF-8")).fetch("tools").to_h { [ _1.fetch("name"), _1 ] }
        policy.fetch("tools").to_h do |name, p|
          [ name, Tool.new(name:, kind: p.fetch("kind"), scope: p.fetch("scope"), permission: p["permission"],
                           effect: p.fetch("envs").fetch(Settings.policy_env), filter_required: p["filter_required"] == true,
                           study_scoped: p["study_scoped"] == true, definition: defs[name]) ]
        end.freeze
      end
    end

    def tool(name) = tools[name.to_s]
    def scopes = policy.fetch("tools").values.map { _1.fetch("scope") }.uniq.sort
    def published = tools.values.select(&:published?)

    # 試験ごとの権限（有効なロールまで含む。DB のビュー access_effective_permissions）。試験 ID => Set
    def permissions_by_study(ctx)
      rows = within_read(ctx) do
        ApplicationRecord.lease_connection.select_rows(PERMISSIONS_SQL, "Mcp::Policy", [ ctx.actor.id ])
      end
      rows.each_with_object(Hash.new { |h, k| h[k] = Set.new }) { |(study, perm), h| h[study.to_i] << perm }
    end

    # OAuth の同意で付けてよいスコープ: この環境で公開しているツールのうち、利用者のロールで使えるもののスコープ
    def reachable_scopes(ctx)
      held = permissions_by_study(ctx).values.reduce(Set.new, :|)
      published.select { _1.permission.nil? || held.include?(_1.permission) }.map(&:scope).uniq.sort
    end

    # その試験の権限（Set）に AI の下書きの権限があるか
    def ai_study?(held) = AI_DRAFT_PERMISSIONS.any? { held.include?(_1) }

    # どれかの試験で AI の下書きを作れる人か（permissions_by_study の結果から）
    def ai_user?(permissions_by_study) = permissions_by_study.values.any? { ai_study?(_1) }

    # MCP で使える試験だけに絞った権限（permissions_by_study と同じく、ない試験は空の Set）
    def ai_studies(permissions_by_study)
      permissions_by_study.select { |_, held| ai_study?(held) }
                          .each_with_object(Hash.new { |h, k| h[k] = Set.new }) { |(study, held), out| out[study] = held }
    end

    # tools/list と tools/call の対象（MCP を使える人だけ。作ったもの ∩ 公開 ∩ スコープ ∩ ロールの権限）
    def visible(token_scopes, permissions_by_study)
      return [] unless ai_user?(permissions_by_study)

      held = permissions_by_study.values.reduce(Set.new, :|)
      published.select do |t|
        Tools::REGISTRY.key?(t.name) && token_scopes.include?(t.scope) && (t.permission.nil? || held.include?(t.permission))
      end
    end

    def within_read(ctx, &)
      Db::Scope.active? ? yield : Db::Scope.read(ctx, studies: :all, &)
    end
  end
end
