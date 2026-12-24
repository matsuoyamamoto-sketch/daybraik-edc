# frozen_string_literal: true

module Users
  # 利用者の一括の招待・付与・取り消しの計画の結果（DS-02 9 章、DS-08 6.3。Users::BulkPlan が作る）。MCP の user_plan の応答、
  # 適用（ApplyBulk。UAT）・申請（RequestBulk。本番）・申請の承認（ChangeRequests::Approve）の材料
  #
  # changes は適用の順（取り消し → 付与 → 本人確認待ち）の構造化した変更:
  #   { "kind" => "revoke", "row" => 2, "email" => …, "user_id" => 5, "assignment_id" => 9, "role" => "CRC", "role_id" => 3,
  #     "site" => "001" か nil, "site_id" => 12 か nil }
  #   { "kind" => "grant",  "row" => 0, "email" => …, "user_id" => 5, "role" => …, "role_id" => …, "site" => …, "site_id" => … }
  #   { "kind" => "invite", "row" => 1, "email" => …, "name" => …, "role" => …, "role_id" => …, "site" => …, "site_id" => … }
  #     # 新しい人。アカウント・付与は人が画面で本人確認を記録したときに作る（2026-12-19 のユーザーの決定）
  class Plan
    Message = StudyBuild::Plan::Message
    ORDER = %w[revoke grant invite].freeze
    SUMMARY_KEYS = %w[invite grant revoke unchanged].freeze

    attr_reader :study, :rows, :changes, :errors, :warnings, :digest
    attr_accessor :unchanged

    def initialize(study:, rows:)
      @study = study
      @rows = rows
      @changes = []
      @errors = []
      @warnings = []
      @unchanged = 0
    end

    def error(path, message) = @errors << Message.new(severity: "error", path:, message:)
    def warning(path, message) = @warnings << Message.new(severity: "warning", path:, message:)
    def add_change(change) = @changes << change

    def applicable? = errors.empty? && changes.any?

    def summary
      counts = %w[invite grant revoke].to_h { |k| [ k, changes.count { _1["kind"] == k } ] }
      counts.merge("unchanged" => unchanged)
    end

    # 適用の順に並べ、確かめた内容の要約を作る（入力の行と構造化した変更だけから。文言は言語で変わるため含めない）
    def finish
      @changes = @changes.each_with_index.sort_by { |c, i| [ ORDER.index(c["kind"]), i ] }.map(&:first)
      @digest = "sha256:#{EdcSpec::Jcs.sha256_hex({ 'study' => study.oid, 'rows' => rows, 'changes' => changes })}"
      self
    end

    # 申請の内容（change_requests.payload）。承認のときに rows から計算し直し、payload_sha256 が同じときだけ反映する
    def payload = { "rows" => rows, "changes" => changes }
    def payload_sha256 = EdcSpec::Jcs.sha256(payload)

    # 適用の前の確かめ: エラー・変更なしは INVALID_INPUT、確かめた plan と違えば STALE_OBJECT
    def verify!(digest)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("users.plan.has_errors"), { errors: errors.map(&:to_h) }) if errors.any?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("users.plan.no_changes")) if changes.empty?
      raise ServiceError.new(:STALE_OBJECT, I18n.t("users.plan.digest_mismatch")) if digest.to_s != self.digest
    end

    # MCP の Change の形（tools.yaml。op・path・summary）
    def change_rows = changes.map { { "op" => op(_1), "path" => path(_1), "summary" => describe(_1) } }

    def op(change) = change["kind"] == "revoke" ? "remove" : "add"
    def path(change) = "users/#{change['email']}/#{change['role']}#{"@#{change['site']}" if change['site']}"

    # 変更の 1 行の説明（画面と MCP の応答）
    def describe(change)
      where = change["site"] ? I18n.t("users.changes.site", site: change["site"]) : I18n.t("users.changes.all_sites")
      I18n.t("users.changes.#{change['kind']}", email: change["email"], name: change["name"], role: change["role"], where:)
    end
  end
end
