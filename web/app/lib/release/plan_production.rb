# frozen_string_literal: true

module Release
  # 公開の申請の計画（DS-11 5 章、12 章。画面の「リリース」と MCP の release_plan(target: production)）。何も書かない計算で、
  # Db::Scope の中で呼ぶ。申請（Release::BuildPackage）は同じ計算をし直し、MCP では要約（digest）が同じときだけ申請する
  #
  #   plan = Release::PlanProduction.build(study_id:)
  #   plan.uat / plan.published / plan.expected_label / plan.preconditions / plan.applicable? / plan.manifest_changes / plan.digest
  #
  # 申請するのは最新の UAT 版。変更の一覧は UAT 側の最新の公開版（なければ空）からの差分（DS-03 6 章）で、分類（migration）を付ける
  # （manifest の changes。要素のキーは DS-03 5 章。19 章の 4）
  class PlanProduction
    PRECONDITIONS_SQL = "SELECT name, ok, detail FROM release_preconditions($1, $2)"
    LABEL_SQL = "SELECT edc_release_next_label($1, $2, $3)"
    NAMES = %w[latest_uat ai_reviewed uat_trial protocol_document no_pending_package study_open].freeze

    attr_reader :study, :uat, :published, :changes, :preconditions, :expected_label, :digest

    def self.build(study_id:) = new(study_id).build

    def initialize(study_id)
      @study_id = study_id
      @changes = []
      @preconditions = []
    end

    def build
      conn = ApplicationRecord.lease_connection
      @study = Study.find(@study_id)
      @uat = StudyVersion.where(study_id: @study_id, kind: "uat").order(seq: :desc).first
      @published = StudyVersion.latest_published(@study_id)
      @preconditions = if @uat
                         conn.select_rows(PRECONDITIONS_SQL, "Release", [ @study_id, @uat.id ]).map do |name, ok, detail|
                           { "name" => name, "ok" => ok, "detail" => detail.is_a?(String) ? JSON.parse(detail) : detail }
                         end
      else
                         NAMES.map { { "name" => _1, "ok" => false, "detail" => {} } }
      end
      if @uat
        @expected_label = conn.select_value(LABEL_SQL, "Release", [ @published&.version_label, protocol_version(@published),
                                                                    protocol_version(@uat) ])
        @changes = EdcSpec::Diff.changes(elements(@published), elements(@uat))
      end
      @digest = "sha256:#{EdcSpec::Jcs.sha256_hex(summary_for_digest)}"
      self
    end

    def applicable? = !uat.nil? && preconditions.all? { _1["ok"] }
    def failed = preconditions.reject { _1["ok"] }.map { _1["name"] }
    # 満たしているが注意を出す条件: 試行が何も評価していない（テスト症例がないときなど）。申請は止めない（2026-12-23 のユーザーの決定）
    def caution?(precondition)
      precondition["name"] == "uat_trial" && precondition["ok"] && precondition.dig("detail", "evaluated").to_i.zero?
    end
    def cautions = preconditions.select { caution?(_1) }
    # 移行の分類（recheck・不可）は公開版があるときだけ意味がある（最初の公開は既存のフォームがない）
    def recheck? = !published.nil? && changes.any? { _1.migration == "recheck" }
    def breaking? = !published.nil? && changes.any?(&:breaking?)

    # 前提条件の説明（DB の detail の値を入れた文。画面と MCP の preconditions の detail）。試行がまだない UAT 版は none
    def detail_text(precondition)
      name = precondition["name"]
      detail = precondition["detail"] || {}
      state = if caution?(precondition) then "empty"
      elsif precondition["ok"] then "ok"
      elsif name == "uat_trial" && detail.empty? then "none"
      elsif name == "protocol_document" && detail["registered"] && detail["sha256"] then "sha256" # 版はあるが SHA-256 が違う
      else "ng"
      end
      args = detail.transform_keys(&:to_sym).transform_values { _1.nil? ? "-" : _1 }
      args[:sha256] = "#{args[:sha256].to_s[0, 12]}…" if name == "protocol_document" && detail["sha256"]
      args[:status] = I18n.t("studies.statuses.#{args[:status]}", default: args[:status].to_s) if name == "study_open"
      I18n.t("release.preconditions.#{name}.#{state}", **args)
    rescue I18n::MissingInterpolationArgument
      ""
    end

    # manifest の changes（5.2。key・op・migration・summary だけ）
    def manifest_changes
      changes.map { { "key" => _1.key, "op" => _1.op, "migration" => _1.migration, "summary" => _1.summary.to_s[0, 1000].presence || _1.key } }
    end

    # MCP の Change の形（tools.yaml）
    def change_rows
      changes.map do |c|
        { "op" => c.op, "path" => c.path, "summary" => c.summary, "migration" => c.migration, "breaking" => !published.nil? && c.breaking? }
      end
    end

    private

    def protocol_version(version) = version&.spec_json&.dig("study", "protocol", "version")
    def elements(version) = version ? EdcSpec::Elements.split(version.spec_json) : []

    # 確かめた内容の要約（文言は言語で変わるため含めない）
    def summary_for_digest
      { "study" => @study.oid, "uat" => @uat && [ @uat.id, @uat.json_sha256_hex ], "published" => @published&.id,
        "label" => @expected_label, "changes" => manifest_changes, "ok" => preconditions.map { [ _1["name"], _1["ok"] ] } }
    end
  end
end
