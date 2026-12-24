# frozen_string_literal: true

module StudyBuild
  # 計算した plan（StudyBuild::Plan）から、下書きの新しい改訂（seq = 基準 + 1）と要素を書く（DS-03 4.1）。
  # 取り込み・MCP の適用（ApplySpec）と、レビューの差し戻しで要素を「前」に戻す改訂（RejectElement。決定 13）が使う。
  # 記録者・経路・要求 ID は DB がセッションの文脈から入れる。AI 支援・変更者は要素のトリガが決める（8.1）
  #
  #   version = StudyBuild::VersionWriter.write!(plan)   # Db::Scope の中で。同じ改訂番号がすでにあれば STALE_OBJECT
  module VersionWriter
    module_function

    def write!(plan)
      version = insert_version(plan)
      insert_elements(plan, version)
      version
    end

    def insert_version(plan)
      ApplicationRecord.transaction(requires_new: true) do
        StudyVersion.create!(
          study_id: plan.study.id, kind: "draft", seq: plan.revision, based_on_id: plan.base&.id,
          published_base_id: plan.published_base&.id, spec_version: plan.spec["spec_version"].to_s,
          spec_yaml: plan.spec_yaml, spec_json: plan.spec_json, yaml_sha256: plan.yaml_sha256, json_sha256: plan.json_sha256,
          change_reason: plan.change_reason, source_documents: plan.source_documents,
          warnings: plan.warnings.map(&:to_h)
        )
      end
    rescue ActiveRecord::RecordNotUnique
      raise ServiceError.new(:STALE_OBJECT)
    end

    def insert_elements(plan, version)
      rows = plan.elements.map do |e|
        { study_id: plan.study.id, version_id: version.id, element_key: e.key, element_kind: e.kind,
          content_sha256: e.sha256, removed: e.removed, declared_origin: e.declared_origin }
      end
      rows.each_slice(1000) { SpecElement.insert_all!(_1, returning: false) }
    end
  end
end
