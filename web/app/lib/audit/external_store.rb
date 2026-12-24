# frozen_string_literal: true

require "digest"
require "fileutils"

module Audit
  # 監査証跡の外部保管の置き場所（DS-01 7.7。段階 16 の 16-4）。キーは audit/<試験 OID>/<YYYY>/<MM>/<DD>_<開始 seq>-<終了 seq>.jsonl.gz と
  # 同じ名前の .manifest.json（全体（試験 0）は audit/_global/…）。本番・UAT は S3 の audit-archive バケット（EDC_AUDIT_BUCKET。Object Lock・
  # コンプライアンスモード。DS-01 10.7）。手元ではアーカイブと同じ置き場所（Archives::Settings.root。開発 storage/、テスト tmp/archive_test）に置き、
  # 置いたファイルは読むだけにする。同じキーには 2 度書かない（DB を戻した同じ日に同じ範囲を書くと前のものが隠れるため、_2・_3 を付ける。
  # OI-B28）。復元で外れたオブジェクトの登録は audit/<試験 OID>/_restore/<時刻>.json（Audit::ExternalBranch）
  #
  #   ExternalStore.key(oid, date, from, to)        # => "audit/DEMO-001/2026/12/18_1-120.jsonl.gz"
  #   ExternalStore.free_key(key)                   # まだないキー（あれば …_1-120_2.jsonl.gz）
  #   ExternalStore.put(key, bytes)                  # => バージョン ID（手元では "local-" + SHA-256 の先頭 16 桁）
  #   ExternalStore.remove(key)                      # 記録できなかったときに置いたものを消す（S3 では消した印だけ。版は保持期限まで残る）
  #   ExternalStore.extend_lock(oid, study_id, date) # その試験の全オブジェクトの保持期限を延ばす（DS-13 7.5）。=> オブジェクトの数
  #   ExternalStore.dispose(oid)                     # アーカイブの廃棄（DS-13 11.2）で、その試験の全オブジェクトを消す。=> 消した数
  module ExternalStore
    class Error < StandardError; end

    OID = /\A[A-Za-z0-9][A-Za-z0-9_-]{0,49}\z/
    KEY = %r{\Aaudit/(_global|[A-Za-z0-9][A-Za-z0-9_-]{0,49})/(\d{4}/\d{2}/\d{2}_\d+-\d+(_\d+)?\.(jsonl\.gz|manifest\.json)|_restore/\d{8}T\d{12}Z\.json)\z}

    module_function

    def bucket = S3Bucket.from_env("EDC_AUDIT_BUCKET")
    def place_name = bucket ? "s3://#{bucket.name}/audit" : Archives::Settings.root.join("audit").to_s

    def key(oid, date, from, to) = "audit/#{folder_name(oid)}/#{date.strftime('%Y/%m/%d')}_#{from}-#{to}.jsonl.gz"
    def manifest_key(object_key) = object_key.delete_suffix(".jsonl.gz") + ".manifest.json"

    def branch_key(oid, time) = "audit/#{folder_name(oid)}/_restore/#{time.utc.strftime('%Y%m%dT%H%M%S%6N')}Z.json"
    def relative(key) = key.split("/", 3).last

    def free_key(key)
      base = key.delete_suffix(".jsonl.gz")
      ([ key ].each + (2..).lazy.map { "#{base}_#{_1}.jsonl.gz" }).find { |k| !exist?(k) && !exist?(manifest_key(k)) }
    end

    def exist?(key)
      check!(key)
      bucket ? bucket.exist?(key) : path(key).exist?
    end

    def put(key, bytes)
      check!(key)
      return bucket.create(key, bytes) if bucket

      target = path(key)
      FileUtils.mkdir_p(target.dirname)
      File.open(target, File::WRONLY | File::CREAT | File::EXCL, 0o440) { _1.binmode.write(bytes) }
      "local-#{::Digest::SHA256.hexdigest(bytes)[0, 16]}"
    end

    def remove(key)
      check!(key)
      bucket ? bucket.delete(key) : FileUtils.rm_f(path(key))
    end

    def read(key)
      check!(key)
      bucket ? bucket.read(key) : File.binread(path(key))
    end

    # その試験のオブジェクト（.jsonl.gz）と、外れたオブジェクトの登録のキー（どちらも名前の順）
    def object_keys(oid) = keys(oid, "[0-9]*/*/*.jsonl.gz", %r{\A\d{4}/.*\.jsonl\.gz\z})
    def branch_keys(oid) = keys(oid, "_restore/*.json", %r{\A_restore/.*\.json\z})

    def keys(oid, pattern, s3_pattern)
      if (b = bucket)
        prefix = "audit/#{folder_name(oid)}/"
        return b.keys(prefix).select { KEY.match?(_1) && s3_pattern.match?(_1.delete_prefix(prefix)) }
      end

      root = Archives::Settings.root
      root.join("audit", folder_name(oid)).glob(pattern).map { _1.relative_path_from(root).to_s }.sort
    end

    def folders
      return bucket.folders("audit/") if bucket

      dir = Archives::Settings.root.join("audit")
      dir.directory? ? dir.children.select(&:directory?).map { _1.basename.to_s }.sort : []
    end

    # 手元では延ばすものがない（置いたファイルは読むだけ）。数えたオブジェクト（.jsonl.gz と .manifest.json）の数を返す
    def extend_lock(oid, _study_id, until_date)
      return bucket.extend_lock("audit/#{folder_name(oid)}/", until_date) if bucket

      dir = Archives::Settings.root.join("audit", folder_name(oid))
      dir.directory? ? dir.glob("**/*").count(&:file?) : 0
    end

    # S3 では全バージョンを消す。全体（試験 0）は消さない
    def dispose(oid)
      raise Error, "全体の監査証跡は廃棄しません" if oid.nil?
      return bucket.purge("audit/#{folder_name(oid)}/") if bucket

      dir = Archives::Settings.root.join("audit", folder_name(oid))
      count = dir.directory? ? dir.glob("**/*").count(&:file?) : 0
      FileUtils.rm_rf(dir)
      count
    end

    def check!(key)
      raise Error, "外部保管のキーの形が違います: #{key}" unless KEY.match?(key.to_s)
    end

    def path(key)
      check!(key)
      Archives::Settings.root.join(key)
    end

    def folder_name(oid)
      return "_global" if oid.nil?
      raise Error, "試験 OID の形が違います: #{oid}" unless OID.match?(oid.to_s)

      oid
    end
  end
end
