# frozen_string_literal: true

module Mcp
  module Tools
    # 試験の基本情報・定義の版・利用者の権限・AI の設定（相対日の起点。MCP 設計書 4 章 A）
    module StudyGet
      module_function

      def call(call)
        study = call.study
        body = Tools.read(call) do
          draft = StudyVersion.latest_draft(study.id)
          uat = StudyVersion.where(study_id: study.id, kind: "uat").order(seq: :desc).first
          published = StudyVersion.latest_published(study.id)
          spec = (published || uat || draft)&.spec_json
          {
            "study" => study.oid, "name" => Tools.name_of(study), "protocol" => spec&.dig("study", "protocol")&.slice("number", "version"),
            "regulatory_category" => study.regulatory_category, "blinding" => BLINDING.fetch(study.blinding),
            "versions" => { "draft_revision" => draft&.seq, "uat_version" => uat&.label, "published_version" => published&.label },
            "ai" => spec && ai(spec), "my_permissions" => call.study_permissions.to_a.sort
          }.compact
        end
        [ body, I18n.t("mcp.tools.study_get", study: study.oid, draft: body.dig("versions", "draft_revision") || "-") ]
      end

      # 起点の既定は、割付があれば割付日、なければ登録日（spec のスキーマの説明。URS-MCP-007）
      def ai(spec)
        ai = spec.dig("study", "ai") || {}
        { "enabled" => ai.fetch("enabled", true),
          "reference_date" => ai["reference_date"] || (EdcSpec::Randomizations.any?(spec) ? "SYS.RANDDT" : "SYS.ENRLDT"),
          "reference_fallback" => ai["reference_fallback"] }
      end
    end
  end
end
