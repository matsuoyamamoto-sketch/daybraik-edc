# frozen_string_literal: true

module Release
  # UAT 展開の計画（DS-11 4 章、12 章。MCP の release_plan(target: uat)）。何も書かない計算で、Db::Scope の中で呼ぶ。
  # 適用（Release::DeployUat に plan_digest を渡す）は同じ計算をし直し、要約（digest）が同じときだけ展開する
  #
  #   plan = Release::PlanUat.build(study_id:, revision: nil)   # revision を省けば最新の下書き
  #   plan.from_version / plan.to_version / plan.change_rows / plan.preconditions / plan.applicable? / plan.digest
  #
  # 変更の一覧は、今の UAT 版（なければ空）から展開する下書きへの差分（DS-03 6.1）。公開版がある試験では、公開版との差分の分類
  # （migration。展開のときに移行の記録に残るもの）を添える
  class PlanUat
    Message = StudyBuild::Plan::Message

    attr_reader :draft, :previous, :published, :changes, :migrations, :preconditions, :warnings, :digest

    def self.build(study_id:, revision: nil) = new(study_id, revision).build

    def initialize(study_id, revision)
      @study_id = study_id
      @revision = revision
      @preconditions = []
      @warnings = []
      @changes = []
      @migrations = {}
    end

    def build
      @study = Study.find(@study_id)
      drafts = StudyVersion.drafts.where(study_id: @study_id)
      @draft = @revision ? drafts.find_by(seq: @revision) : drafts.order(seq: :desc).first
      @previous = StudyVersion.where(study_id: @study_id, kind: "uat").order(seq: :desc).first
      @published = StudyVersion.latest_published(@study_id)
      check(:draft, !@draft.nil?, @draft ? @draft.label : t(:no_draft, revision: @revision ? "r#{@revision}" : "-"))
      check(:study_open, !@study.closed?, @study.status)
      if @draft
        # 未レビューの AI 支援要素がある下書きは展開できない（DS-03 決定 14。DB の release_deploy_uat も拒否する）
        unreviewed = SpecElementReviewStatus.where(study_id: @study_id, version_id: @draft.id, needs_review: true).count
        check(:ai_reviewed, unreviewed.zero?, t(:unreviewed, count: unreviewed))
        @changes = EdcSpec::Diff.changes(elements(@previous), elements(@draft))
        if @published
          @migrations = EdcSpec::Diff.changes(elements(@published), elements(@draft)).index_by(&:key)
        end
        if @previous && @previous.json_sha256 == @draft.json_sha256
          @warnings << Message.new(severity: "warning", path: "revision", message: t(:same_as_uat, version: @previous.label))
        end
      end
      @digest = "sha256:#{EdcSpec::Jcs.sha256_hex(summary_for_digest)}"
      self
    end

    def applicable? = preconditions.all? { _1["ok"] }
    def from_version = previous&.label
    def to_version = "u#{(previous&.seq || 0) + 1}"

    # MCP の Change の形（tools.yaml）
    def change_rows
      changes.map do |c|
        row = { "op" => c.op, "path" => c.path, "summary" => c.summary }
        if published
          m = migrations[c.key]
          row["migration"] = m.migration if m
          row["breaking"] = m&.breaking? || false
        else
          row["breaking"] = c.breaking?
        end
        row
      end
    end

    private

    def t(key, **) = I18n.t("release.plan_uat.#{key}", **)

    def check(name, ok, detail)
      @preconditions << { "name" => name.to_s, "ok" => ok, "detail" => detail.to_s }
    end

    def elements(version) = version ? EdcSpec::Elements.split(version.spec_json) : []

    # 確かめた内容の要約（文言は言語で変わるため含めない）
    def summary_for_digest
      { "study" => @study.oid, "draft" => @draft && [ @draft.id, @draft.json_sha256_hex ], "previous" => @previous&.id,
        "published" => @published&.id, "changes" => change_rows, "ok" => preconditions.map { [ _1["name"], _1["ok"] ] } }
    end
  end
end
