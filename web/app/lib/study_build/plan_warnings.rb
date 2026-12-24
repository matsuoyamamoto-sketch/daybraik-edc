# frozen_string_literal: true

require "set"

module StudyBuild
  # plan の警告を、今回の変更で増えた警告と、基準の改訂からある警告に分ける（情報（EC テストの「OK」など）は出さない）。
  # 画面編集の確かめの窓と取り込みの確認画面で、差分を押し出さないように、増えた警告だけを開いて出し、前からある警告は閉じてまとめる
  # （2026-12-12 のユーザーの選択。DS-03 11.1）
  #
  #   StudyBuild::PlanWarnings.split(plan)
  #   # => { new: [{ path:, message: }], existing: [{ path:, message: }], base: true }（基準の改訂がなければ base: false で、すべて new）
  #
  # 基準の改訂からある警告: その改訂を作ったときに残した警告と、その改訂の spec を今の検査（lint）で調べた警告（検査の文が変わっても
  # 前からある警告を増えた警告と見誤らないように）。位置と文が同じものを同じ警告とみなす。plan が足す警告（プロトコルの原本・
  # 未レビューの数など）は、その改訂に残した警告とだけ比べる
  module PlanWarnings
    module_function

    def split(plan, except: [])
      warnings = plan.warnings.select { _1.severity == "warning" }.reject { except.include?(_1.message) }
      known = known_keys(plan.base)
      fresh, existing = warnings.partition { !known.include?([ _1.path, _1.message ]) }
      { new: fresh.map { row(_1) }, existing: existing.map { row(_1) }, base: !plan.base.nil? }
    end

    def known_keys(base)
      return Set.new unless base

      keys = Array(base.warnings).filter_map { [ _1["path"], _1["message"] ] unless _1["severity"] == "info" }.to_set
      spec, = EdcSpec::Loader.load(base.spec_yaml)
      Engine.lint.run(spec, base.spec_yaml).warnings.each { keys << [ _1["where"], _1["msg"] ] } if spec
      keys
    end

    def row(message) = { path: message.path, message: message.message }
  end
end
