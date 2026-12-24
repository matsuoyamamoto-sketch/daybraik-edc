# frozen_string_literal: true

require "fileutils"

module Exports
  # 出力のファイルの置き場所（DS-12 4.2）。キーは DB の object_prefix（exports/<試験>/<番号>）＋ファイル名。
  # 本番・UAT は S3（EDC_EXPORT_BUCKET。DS-01 10.7）、開発・テストは手元のフォルダ（置いたファイルは読むだけ）
  module Store
    class Error < StandardError; end

    NAME = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,199}\z/
    KEY = %r{\Aexports/[0-9]+/exp_[0-9A-Z]{26}/[A-Za-z0-9][A-Za-z0-9_.-]{0,199}\z}

    module_function

    def bucket = S3Bucket.from_env("EDC_EXPORT_BUCKET")

    # 一時のファイルを置き場所へ移す。同じキーのファイルがあれば置き換える（コミットできなかった前の試みの残り）
    def put(prefix, name, source)
      key = "#{prefix}/#{name}"
      raise Error, "保存場所の形が違います: #{key}" unless KEY.match?(key)

      if (b = bucket)
        b.upload(key, source)
        FileUtils.rm_f(source)
        return key
      end

      path = Settings.root.join(key)
      FileUtils.mkdir_p(path.dirname)
      FileUtils.rm_f(path)
      FileUtils.mv(source, path)
      File.chmod(0o440, path)
      key
    end

    # ダウンロード: S3 なら 5 分の署名付き URL（String）、手元ならファイル（Pathname）。なければ nil
    def download(key, filename:, type:)
      return path(key).then { _1.file? ? _1 : nil } unless (b = bucket)
      raise Error, "保存場所の形が違います: #{key}" unless KEY.match?(key.to_s)

      b.url(key, filename:, type:) if b.exist?(key)
    end

    def path(key)
      raise Error, "保存場所の形が違います: #{key}" unless KEY.match?(key.to_s)

      Settings.root.join(key)
    end
  end
end
