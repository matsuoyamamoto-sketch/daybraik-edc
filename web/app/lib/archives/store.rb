# frozen_string_literal: true

require "fileutils"

module Archives
  # アーカイブのファイルの置き場所（DS-13 7.2）。キーは DB の object_prefix（archive/<試験 OID>/<番号>）＋ファイル名（フォルダは /）。
  # 本番・UAT は S3（EDC_ARCHIVE_BUCKET。版と Object Lock のあるバケット。DS-01 10.7）、開発・テストは手元のフォルダ（置いたファイルは読むだけ）
  #
  #   Store.place(prefix, dir)   # 一時のフォルダの中身をそのまま置く（同じ名前があれば置き換える）
  #   Store.clear(prefix)        # 作り直しの前に、同じ番号の前の試みの残りを消す（作成が完了する前だけ）
  #   Store.with_folder(prefix) { |dir| } # 置いたファイルのフォルダ（検証ツールが読む）。S3 なら一時のフォルダに写す
  #   Store.extend_lock(prefix, date) # 確定の後に、全オブジェクトの保持期限（Object Lock）を延ばす（DS-13 7.5）。=> オブジェクトの数
  #   Store.clear_addendum(prefix)    # DB からの削除で、追補（addendum/）を書き直す前に前の試みの残りを消す（削除が完了する前だけ）
  #   Store.dispose(prefix)           # 廃棄（DS-13 11.2。保持期限の後）で全オブジェクトを消す。=> 消したオブジェクトの数
  #   Store.download(key, filename:, type:) # ダウンロードのキー（DB の archive_download が返す <保存先>/<ファイル>）の 5 分の URL かファイル（DS-13 10 章）
  module Store
    class Error < StandardError; end

    PREFIX = %r{\Aarchive/[A-Za-z0-9][A-Za-z0-9_-]{0,49}/arc_[0-9A-Z]{26}\z}
    NAME = %r{\A[A-Za-z0-9][A-Za-z0-9_.-]*(/[A-Za-z0-9][A-Za-z0-9_.-]*)*\z}

    module_function

    def bucket = S3Bucket.from_env("EDC_ARCHIVE_BUCKET")

    def place(prefix, dir)
      check!(prefix)
      b = bucket
      base = b ? nil : folder(prefix)
      Pathname(dir).glob("**/*").select(&:file?).each do |src|
        name = src.relative_path_from(Pathname(dir)).to_s
        raise Error, "ファイルの名前の形が違います: #{name}" unless NAME.match?(name) && !name.include?("..")

        if b
          b.upload("#{prefix}/#{name}", src)
          next
        end

        path = base.join(name)
        FileUtils.mkdir_p(path.dirname)
        FileUtils.rm_f(path)
        FileUtils.cp(src, path)
        File.chmod(0o440, path)
      end
    end

    # S3 では消した印を付ける（前の試みの版は、作成のときの短い保持期限の後に、バケットのライフサイクルで消える）
    def clear(prefix) = remove(prefix, nil)
    def clear_addendum(prefix) = remove(prefix, "addendum")

    def remove(prefix, name)
      check!(prefix)
      return bucket.delete_prefix([ prefix, name ].compact.join("/") + "/") if bucket

      FileUtils.rm_rf(name ? folder(prefix).join(name) : folder(prefix))
    end

    def with_folder(prefix)
      return yield(folder(prefix)) unless (b = bucket)

      check!(prefix)
      Dir.mktmpdir("edc-archive-read-") do |tmp|
        b.download("#{prefix}/", tmp)
        yield Pathname(tmp)
      end
    end

    # S3 では全バージョンを消す。手元ではフォルダを消す
    def dispose(prefix)
      check!(prefix)
      return bucket.purge("#{prefix}/") if bucket

      base = folder(prefix)
      count = base.directory? ? base.glob("**/*").count(&:file?) : 0
      FileUtils.rm_rf(base)
      count
    end

    # S3 なら 5 分の署名付き URL（String。DS-12 7.4 と同じ）、手元ならファイル（Pathname）。なければ nil
    def download(key, filename:, type:)
      if (b = bucket)
        check_key!(key)
        return b.exist?(key) ? b.url(key, filename:, type:) : nil
      end

      path(key).then { _1.file? ? _1 : nil }
    end

    def path(key)
      prefix, name = check_key!(key)
      folder(prefix).join(name)
    end

    # オブジェクト（追補を含む全ファイル）の数を返す。手元のフォルダでは延ばすものがない（置いたファイルは読むだけ）
    def extend_lock(prefix, until_date)
      check!(prefix)
      return bucket.extend_lock("#{prefix}/", until_date) if bucket

      folder(prefix).glob("**/*").count(&:file?)
    end

    def check_key!(key)
      prefix, name = key.to_s.split("/", 4).then { [ _1.first(3).join("/"), _1[3] ] }
      check!(prefix)
      raise Error, "ファイルの名前の形が違います: #{name}" unless NAME.match?(name.to_s) && !name.include?("..")

      [ prefix, name ]
    end

    def check!(prefix)
      raise Error, "保存場所の形が違います: #{prefix}" unless PREFIX.match?(prefix.to_s)
    end

    def folder(prefix)
      check!(prefix)

      Settings.root.join(prefix)
    end
  end
end
