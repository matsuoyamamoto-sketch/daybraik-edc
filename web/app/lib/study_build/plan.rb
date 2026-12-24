# frozen_string_literal: true

require "digest"

module StudyBuild
  # 取り込みの計画の結果（PlanSpec が作る）。画面の確認と MCP の spec_plan の応答、適用（ApplySpec）の材料
  class Plan
    Message = Data.define(:severity, :path, :message) do
      def to_h = { "severity" => severity, "path" => path, "message" => message }
    end

    attr_reader :study, :base_revision, :change_reason, :source_documents, :spec_yaml, :channel, :errors, :warnings
    attr_accessor :spec, :spec_json, :elements, :base_elements, :changes, :migrations, :base, :published_base,
                  :latest_revision, :stale, :unreviewed, :ai_count, :digest

    def initialize(study:, base_revision:, change_reason:, source_documents:, spec_yaml:, channel:)
      @study = study
      @base_revision = base_revision
      @change_reason = change_reason
      @source_documents = source_documents
      @spec_yaml = spec_yaml
      @channel = channel
      @errors = []
      @warnings = []
      @elements = []
      @base_elements = []
      @changes = []
      @migrations = {}
      @stale = false
      @unreviewed = 0
      @ai_count = 0
    end

    def error(path, message) = @errors << Message.new(severity: "error", path:, message:)
    def warning(path, message) = @warnings << Message.new(severity: "warning", path:, message:)
    def info(path, message) = @warnings << Message.new(severity: "info", path:, message:)

    def applicable? = errors.empty? && !spec_json.nil?
    def stale? = stale
    def revision = (base_revision || 0) + 1
    def published? = !published_base.nil?

    def yaml_sha256 = Digest::SHA256.digest(spec_yaml)
    def json_sha256 = spec_json && EdcSpec::Jcs.sha256(spec_json)

    # MCP の Change の形（tools.yaml）。公開版がある試験では migration（公開版との比較）を付ける
    def change_rows
      changes.map do |c|
        row = { "key" => c.key, "op" => c.op, "path" => c.path, "summary" => c.summary }
        if published?
          m = migrations[c.key]
          row["migration"] = m.migration if m
          row["breaking"] = m&.breaking? || false
        else
          row["breaking"] = c.breaking?
        end
        row["notes"] = c.notes if c.notes.any?
        row
      end
    end

    # 種類ごとの追加・変更・削除の件数
    def summary
      changes.each_with_object(Hash.new { |h, k| h[k] = { "add" => 0, "change" => 0, "remove" => 0 } }) do |c, h|
        h[c.kind][c.op] += 1
      end
    end

    def counts = spec_json ? self.class.counts_for(spec_json, ai_count) : {}

    # 正規化した spec の件数（画面の確認と MCP の spec_validate）
    def self.counts_for(spec_json, ai_count)
      forms = spec_json["forms"] || []
      { "forms" => forms.size, "items" => forms.sum { |f| f["item_groups"].sum { _1["items"].size } },
        "edit_checks" => (spec_json["edit_checks"] || []).size, "ai_elements" => ai_count }
    end

    # 確かめた内容の要約（適用の時に計算し直して比べる）。入力・基準・要素のハッシュ・差分・エラーを含める
    def finish
      body = {
        "study" => study.oid, "base_revision" => base_revision, "latest_revision" => latest_revision,
        "published_base" => published_base&.id, "change_reason" => change_reason, "source_documents" => source_documents,
        "yaml_sha256" => yaml_sha256.unpack1("H*"), "json_sha256" => json_sha256&.unpack1("H*"),
        "elements" => elements.map { [ _1.key, _1.sha256_hex, _1.removed ] },
        "changes" => change_rows, "errors" => errors.map(&:to_h)
      }
      @digest = "sha256:#{EdcSpec::Jcs.sha256_hex(body)}"
      self
    end
  end
end
