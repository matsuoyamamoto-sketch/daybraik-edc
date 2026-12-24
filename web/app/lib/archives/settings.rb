# frozen_string_literal: true

require "etc"

module Archives
  # アーカイブ（DS-13 7 章）の置き場所と決まりごと。本番は S3 の archive バケット（Object Lock・SSE-KMS。7.2・7.5。
  # EDC_ARCHIVE_BUCKET。DS-01 10.7）。開発・テストは手元のフォルダに置く:
  #
  #   置き場所 … EDC_ARCHIVE_ROOT か config.x.archive_root（開発 storage/、テスト tmp/archive_test）。この下の archive/<試験 OID>/<番号>/
  #   検証ツール … EDC_PYTHON か python3（アーカイブの中の tools/verify_archive.py を、Python の標準ライブラリだけで動かす。7.4）
  #   症例 PDF を並べて描くブラウザの数 … EDC_ARCHIVE_PDF_WORKERS（1〜16）。なければ CPU の数（4 まで）
  #
  # RAILS_ENV=production では、手元のフォルダを使わない（指定がなければ止める）
  module Settings
    TOOL = { "name" => "Archives::Build", "version" => "1.0.0" }.freeze
    ATTEMPTS = 3              # 段ごと（盲検の部分・非盲検の部分・検証）に 3 回まで。だめなら archive_fail（7.1 の 5）
    TIME_LIMIT = "1800s"      # 1 つの段のトランザクションの上限 30 分（出力と同じ）
    VERIFY_TIMEOUT = 600      # 検証ツールの上限（秒）
    VERIFIER = Rails.root.join("lib/archive/verify_archive.py")

    module_function

    def root
      given = ENV["EDC_ARCHIVE_ROOT"].presence || Rails.configuration.x.archive_root
      raise KeyError, "EDC_ARCHIVE_BUCKET（S3）か EDC_ARCHIVE_ROOT を設定してください" if given.blank?

      Pathname(given).expand_path(Rails.root)
    end

    def pdf_workers
      given = ENV["EDC_ARCHIVE_PDF_WORKERS"].presence or return Etc.nprocessors.clamp(1, 4)
      n = Integer(given, 10, exception: false)
      raise ArgumentError, "EDC_ARCHIVE_PDF_WORKERS は 1〜16 の整数で指定してください: #{given}" unless n&.between?(1, 16)

      n
    end

    def python = ENV["EDC_PYTHON"].presence || "python3"
  end
end
