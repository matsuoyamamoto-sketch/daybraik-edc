# frozen_string_literal: true

module Release
  # 公開の受け渡しのフォルダ（DS-11 5.2・6 章・9 章）。本番の受け取り箱（Release::Inbox、.edcpkg）と、UAT の結果の受け取り箱
  # （Release::ResultBox、.edcres。2026-12-13）が同じ形を使う。本番・UAT は S3（EDC_RELEASE_INBOX_BUCKET・EDC_RELEASE_RESULTS_BUCKET。
  # 送る側のロールは書き込みだけ。DS-01 10.7）、手元（開発・テスト）はフォルダ。S3 でも同じキー:
  #   incoming/<試験 OID>/<パッケージ ID><拡張子>   … 送る側が置く（同じ名前があれば置き直さない）
  #   processed/…  … 受け取る側が使ったもの（使う前に移す。2 つのワーカーが同じものを使わない）
  #   failed/…     … 使えなかったもの（理由は同じ名前の .error.txt）
  class Box
    class Error < StandardError; end

    OID = /\A[A-Za-z0-9][A-Za-z0-9_.-]{0,39}\z/
    PACKAGE = /\Apkg_[0-9A-Z]{26}\z/

    attr_reader :ext

    def initialize(ext:, bucket_env:, &root)
      @ext = ext
      @bucket_env = bucket_env
      @root = root
      @key = %r{\A(incoming|processed|failed)/[A-Za-z0-9][A-Za-z0-9_.-]{0,39}/pkg_[0-9A-Z]{26}#{Regexp.escape(ext)}\z}
    end

    def root = @root.call
    def bucket = S3Bucket.from_env(@bucket_env)
    def place_name = bucket ? "s3://#{bucket.name}" : root.to_s # 定期処理の記録に出す

    def key_for(oid, package_no, box = "incoming")
      raise Error, "試験 OID の形が違います: #{oid.inspect[0, 60]}" unless OID.match?(oid.to_s)
      raise Error, "パッケージ ID の形が違います: #{package_no.inspect[0, 60]}" unless PACKAGE.match?(package_no.to_s)

      "#{box}/#{oid}/#{package_no}#{ext}"
    end

    def check!(key)
      raise Error, "保存キーの形が違います: #{key.inspect[0, 120]}" unless @key.match?(key.to_s)

      key
    end

    def path(key) = root.join(check!(key))

    # S3 で送る側に読む権限がなければ「ない」とみなす（put は、もうあれば置き直さない）
    def exist?(key)
      return path(key).exist? unless (b = bucket)

      b.exist?(check!(key))
    rescue AwsCalls::Forbidden
      false
    end

    def read(key)
      return File.binread(path(key)) unless (b = bucket)

      b.read(check!(key))
    end

    # 一時の名前で書いてから名前を変える（受け取る側が書きかけを読まない）。同じキーがあれば置かない
    def put(oid, package_no, bytes)
      key = key_for(oid, package_no)
      return put_object(key, bytes) if bucket

      dest = path(key)
      return key if dest.exist?

      FileUtils.mkdir_p(dest.dirname)
      tmp = dest.dirname.join(".#{package_no}.#{SecureRandom.hex(4)}.tmp")
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o440) { _1.binmode.write(bytes) }
      File.rename(tmp, dest)
      key
    end

    def put_object(key, bytes)
      bucket.create(key, bytes)
      key
    rescue AwsCalls::Conflict
      key
    end

    # まだ使っていないもの（古い順）。oid を渡せばその試験のものだけ
    def pending(oid: nil)
      return pending_objects(oid) if bucket

      folder = oid.nil? ? "*" : (OID.match?(oid.to_s) ? oid.to_s : (return []))
      Dir[root.join("incoming", folder, "pkg_*#{ext}").to_s].sort_by { [ File.mtime(_1), _1 ] }.filter_map do |file|
        key = Pathname(file).relative_path_from(root).to_s
        key if @key.match?(key)
      end
    end

    def pending_objects(oid)
      return [] unless oid.nil? || OID.match?(oid.to_s)

      bucket.objects(oid ? "incoming/#{oid}/" : "incoming/").sort_by { [ _1.last_modified, _1.key ] }.map(&:key).grep(@key)
    end

    # 使う（processed へ移す）。別のワーカーが先に移していれば nil
    def claim(key) = move(key, "processed")

    # 使えなかった（failed へ移し、理由を書く）
    def fail!(key, message)
      to = move(key, "failed") or return nil
      text = "#{Time.current.utc.iso8601} #{message}\n"
      bucket ? bucket.write("#{to.delete_suffix(ext)}.error.txt", text) : File.write(path(to).sub_ext(".error.txt"), text)
      to
    end

    # S3 には名前の変更がないので、写してから消す。同時に 2 つのワーカーが写すことはありうるが、2 度目の取り込み・記録は DB が断る
    def move(key, box)
      if (b = bucket)
        to = check!(key).sub(%r{\A[a-z]+/}, "#{box}/")
        b.write(to, b.read(key))
        b.delete(key)
        return to
      end

      from = path(key)
      to = key.sub(%r{\A[a-z]+/}, "#{box}/")
      dest = path(to)
      FileUtils.mkdir_p(dest.dirname)
      File.rename(from, dest)
      to
    rescue Errno::ENOENT, AwsCalls::Missing
      nil
    end
  end
end
