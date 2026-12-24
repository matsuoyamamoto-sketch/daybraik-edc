# frozen_string_literal: true

module Exports
  # 出力（DS-12）の置き場所と決まりごと。本番は S3 の exports/（SSE-KMS、8 日で削除。7.6）に置き、ダウンロードは 5 分の署名付き URL
  # （EDC_EXPORT_BUCKET。DS-01 10.7）。開発・テストは手元のフォルダに置き、アプリがファイルを返す:
  #
  #   置き場所 … EDC_EXPORT_ROOT か config.x.export_root（開発 storage/、テスト tmp/exports_test）。この下の exports/<試験>/<番号>/
  #
  # RAILS_ENV=production では、手元のフォルダを使わない（指定がなければ止める）
  module Settings
    TOOL = { "name" => "Exports::Build", "version" => "1.0.0" }.freeze
    ATTEMPTS = 3              # 失敗したら取り消して 3 回まで（7.3）
    TIME_LIMIT = "1800s"      # 1 件の出力の上限時間 30 分（5 章）
    ENCODINGS = %w[utf8 cp932].freeze
    LANGS = %w[ja en].freeze

    module_function

    def root
      given = ENV["EDC_EXPORT_ROOT"].presence || Rails.configuration.x.export_root
      raise KeyError, "EDC_EXPORT_BUCKET（S3）か EDC_EXPORT_ROOT を設定してください" if given.blank?

      Pathname(given).expand_path(Rails.root)
    end
  end
end
