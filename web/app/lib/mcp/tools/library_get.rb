# frozen_string_literal: true

require "yaml"

module Mcp
  module Tools
    # CRF ライブラリのフォーム 1 つ分（spec YAML の断片。version を省くと承認済みの最新。DS-03 10 章）
    module LibraryGet
      module_function

      def call(call)
        oid = call.args["form_oid"]
        form = Tools.read(call) do
          rel = LibraryForm.approved.where(form_oid: oid)
          call.args["version"] ? rel.find_by(version: call.args["version"]) : rel.order(version: :desc).first
        end
        raise ToolError.new("NOT_FOUND", I18n.t("mcp.errors.library_not_found", form: oid)) unless form

        yaml = YAML.dump(StudyBuild::LibraryContent.to_fragment(form.content_json))
        [ { "form_oid" => form.form_oid, "version" => form.version, "sha256" => form.content_sha256_hex, "spec_yaml" => yaml },
          I18n.t("mcp.tools.library_get", form: form.label) ]
      end
    end
  end
end
