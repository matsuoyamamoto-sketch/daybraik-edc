# frozen_string_literal: true

module StudyBuild
  # spec の検証エンジンの設定（DS-03 4 章）。スキーマ・権限・職務分離・標準のロールを起動時に 1 回読む。
  # 検査器（EdcSpec::Lint）は状態を持たないため、スレッドをまたいで使い回す
  module Engine
    # spec の study.blinding と、試験（studies.blinding）の値の対応
    BLINDING = { "open" => "open", "single_blind" => "single", "double_blind" => "double" }.freeze

    module_function

    def config = @config ||= EdcSpec.load_config(Rails.root)
    def lint = @lint ||= config.lint
    def schema = config.schema
    def standard_roles = config.standard_roles
  end
end
