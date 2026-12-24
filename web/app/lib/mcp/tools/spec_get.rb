# frozen_string_literal: true

require "yaml"

module Mcp
  module Tools
    # 試験定義（spec YAML）の取得。draft（下書きの最新）/ uat / published / r12 / v1.0。sections で一部だけ（MCP 設計書 4 章 B）
    module SpecGet
      module_function

      def call(call)
        label = call.args["version"]
        version = Tools.read(call) { find(call.study.id, label) }
        raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.version_not_found", version: label)) unless version

        yaml = sections(version.spec_yaml, call.args["sections"])
        body = { "version" => version.label, "revision" => version.kind == "draft" ? version.seq : nil,
                 "sha256" => version.yaml_sha256.unpack1("H*"), "spec_yaml" => yaml }.compact
        [ body, I18n.t("mcp.tools.spec_get", study: call.study.oid, version: version.label) ]
      end

      def find(study_id, label)
        rel = StudyVersion.where(study_id:)
        case label
        when "draft" then StudyVersion.latest_draft(study_id)
        when "uat" then rel.where(kind: "uat").order(seq: :desc).first
        when "published" then StudyVersion.latest_published(study_id)
        when /\Ar([0-9]+)\z/ then rel.find_by(kind: "draft", seq: Regexp.last_match(1).to_i)
        else rel.find_by(kind: "published", version_label: label)
        end
      end

      # 一部だけ返すときは、保存した spec YAML を安全に読み、spec_version と指定の部分を YAML に書き直す
      def sections(yaml, names)
        return yaml if names.blank?

        spec, = EdcSpec::Loader.load(yaml)
        raise ToolError.new("INTERNAL") unless spec

        YAML.dump(spec.slice("spec_version", *names))
      end
    end
  end
end
