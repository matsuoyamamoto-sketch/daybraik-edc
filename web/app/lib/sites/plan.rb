# frozen_string_literal: true

module Sites
  # 施設の一括登録・更新の計画の結果（DS-04 6 章。Sites::BulkPlan が作る）。画面の確認、MCP の site_plan の応答、
  # 適用（ApplyBulk）・申請（RequestBulk）・申請の承認（ChangeRequests::Approve）の材料
  #
  # changes は適用の順（試験への追加 → 属性の変更 → 状態の変更）の構造化した変更:
  #   { "kind" => "add", "row" => 0, "site" => "001"（省いた行は自動の連番）, "institution_code" => … か nil（DB が S＋6 桁）,
  #     "name_ja" => …, "name_en" => … か nil, "irb_approved" => true・false, "head_approved" => …, "contract_signed" => …,
  #     "timezone" => … }
  #   { "kind" => "change", "row" => 1, "site" => "02", "id" => 5, "lock_version" => 2, "before" => {…}, "after" => {…} }
  #   { "kind" => "status", "row" => 1, "site" => "02", "id" => 5 か nil, "lock_version" => 2 か nil, "from" => …, "to" => … }
  class Plan
    Message = StudyBuild::Plan::Message
    ORDER = %w[add change status].freeze
    SUMMARY_KEYS = %w[add change status unchanged].freeze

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

    # 変更理由が要るか（登録再開・終了・中止の行があるとき。StudySite::REASON_TRANSITIONS。2026-12-16 のユーザーの決定）
    def reason_required? = changes.any? { _1["kind"] == "status" && StudySite.reason_required?(_1["from"], _1["to"]) }

    def summary
      SUMMARY_KEYS.to_h { |k| [ k, k == "unchanged" ? unchanged : changes.count { _1["kind"] == k } ] }
    end

    # 適用の順に並べ、確かめた内容の要約（適用・承認のときに計算し直して比べる）を作る。
    # 要約は入力の行と構造化した変更（施設の lock_version を含む）だけから作る（文言は言語で変わるため含めない）
    def finish
      @changes = @changes.each_with_index.sort_by { |c, i| [ ORDER.index(c["kind"]), i ] }.map(&:first)
      @digest = "sha256:#{EdcSpec::Jcs.sha256_hex({ 'study' => study.oid, 'rows' => rows, 'changes' => changes })}"
      self
    end

    # 申請の内容（change_requests.payload）。承認のときに rows から計算し直し、payload_sha256 が同じときだけ反映する（DS-04 7 章）
    def payload = { "rows" => rows, "changes" => changes }
    def payload_sha256 = EdcSpec::Jcs.sha256(payload)

    # 適用の前の確かめ: エラー・変更なしは INVALID_INPUT、確かめた plan と違えば STALE_OBJECT
    def verify!(digest)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.has_errors"), { errors: errors.map(&:to_h) }) if errors.any?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("sites.plan.no_changes")) if changes.empty?
      raise ServiceError.new(:STALE_OBJECT, I18n.t("sites.plan.digest_mismatch")) if digest.to_s != self.digest
    end

    # MCP の Change の形（tools.yaml。op・path・summary）
    def change_rows = changes.map { { "op" => op(_1), "path" => path(_1), "summary" => describe(_1) } }

    def op(change) = change["kind"] == "add" ? "add" : "change"
    def path(change) = change["kind"] == "status" ? "sites/#{change['site']}/status" : "sites/#{change['site']}"

    # 変更の 1 行の説明（画面と MCP の応答）
    def describe(change)
      case change["kind"]
      when "add"
        I18n.t("sites.changes.add", site: change["site"], name: change["name_ja"])
      when "change"
        diffs = change["after"].keys.map do |k|
          I18n.t("sites.changes.diff", field: I18n.t("sites.fields.#{k}"), from: show(change["before"][k]), to: show(change["after"][k]))
        end
        I18n.t("sites.changes.change", site: change["site"], diffs: diffs.join(I18n.t("sites.list_separator")))
      when "status"
        I18n.t("sites.changes.status", site: change["site"], from: Status.label(change["from"]), to: Status.label(change["to"]))
      end
    end

    private

    def show(value) = value.presence || I18n.t("sites.none")
  end
end
