# frozen_string_literal: true

# 試験スペック（spec YAML）の読み込み・検査・正規化・要素・差分（DS-03 4〜7 章）。
# Rails に依存しない（bin/spec_lint から Rails なしでも使う）。Rails の自動読み込みの外（config/application.rb が require する）。
#   ecdsl.rb・spec_yaml.rb・config/spec/study_spec.schema.json・config/access/standard_roles.yml は spec/ の写し
#   （spec/config/edc_spec_copies_spec.rb が一致を確かめる）
module EdcSpec
  # 設定一式（スキーマ・権限の一覧・職務分離・標準のロール）と、それを使う検査器
  Config = Data.define(:schema, :permissions, :sod, :standard_roles) do
    def lint = EdcSpec::Lint.new(schema:, permissions:, sod:, standard_roles:)
  end

  def self.load_config(root)
    yaml = ->(rel) { YAML.safe_load_file(File.join(root, rel)) }
    Config.new(
      schema: JSON.parse(File.read(File.join(root, "config/spec/study_spec.schema.json"), encoding: "UTF-8")).freeze,
      permissions: yaml.call("config/access/permissions.yml").fetch("permissions").transform_values { _1.fetch("scope") }.freeze,
      sod: yaml.call("config/access/sod.yml").fetch("sod").freeze,
      standard_roles: yaml.call("config/access/standard_roles.yml").fetch("roles").freeze
    )
  end
end

require "json"
require "yaml"
require_relative "edc_spec/ecdsl"
require_relative "edc_spec/spec_yaml"
require_relative "edc_spec/util"
require_relative "edc_spec/randomizations"
require_relative "edc_spec/arm_codelist"
require_relative "edc_spec/lint"
require_relative "edc_spec/loader"
require_relative "edc_spec/jcs"
require_relative "edc_spec/normalize"
require_relative "edc_spec/elements"
require_relative "edc_spec/diff"
require_relative "edc_spec/crf_spec_sheet"
