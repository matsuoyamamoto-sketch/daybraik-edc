# frozen_string_literal: true

module Mcp
  module Tools
    # spec YAML の検査（サーバの検証エンジン。何も保存しない。MCP 設計書 4 章 B）。手元の spec_lint と違えばこちらが正
    module SpecValidate
      module_function

      def call(call)
        yaml = call.args["spec_yaml"]
        errors = []
        warnings = []
        counts = {}
        spec, load_errors = EdcSpec::Loader.load(yaml)
        load_errors.each { errors << message("error", _1) }
        if spec
          report = StudyBuild::Engine.lint.run(spec, yaml)
          report.errors.each { errors << message("error", _1) }
          report.warnings.each { warnings << message("warning", _1) }
          report.infos.each { warnings << message("info", _1) }
          if report.ok?
            json = EdcSpec::Normalize.call(spec, StudyBuild::Engine.schema)
            counts = StudyBuild::Plan.counts_for(json, report.ai_count.values.sum)
          end
        end
        [ { "validation" => { "errors" => errors, "warnings" => warnings }, "counts" => counts },
          I18n.t("mcp.tools.spec_validate", errors: errors.size, warnings: warnings.count { _1["severity"] == "warning" }) ]
      end

      def message(severity, row) = { "severity" => severity, "path" => row["where"].to_s, "message" => row["msg"].to_s }
    end
  end
end
