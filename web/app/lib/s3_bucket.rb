# frozen_string_literal: true

# S3 のバケット（本番・UAT の置き場所。DS-01 10.7）。FileStore・Exports::Store・Archives::Store・Audit::ExternalStore・Release::Box が、
# それぞれの環境変数にバケットの名前があるときに使う（なければ手元のフォルダ）。暗号化（SSE-KMS）・版・Object Lock の既定の保持期限・
# 公開の禁止はバケットの設定で決める。ここでは指定しない
#
#   bucket = S3Bucket.from_env("EDC_EXPORT_BUCKET")   # => S3Bucket か nil
#   bucket.create(key, bytes)        # 同じキーがあれば AwsCalls::Conflict。=> バージョン ID
#   bucket.upload(key, path)         # 大きなファイルも（分けて送る）。同じキーがあれば新しい版になる
#   bucket.url(key, filename:, type:) # 5 分の署名付き URL
class S3Bucket
  URL_SECONDS = 300
  SCAN_TAG = "GuardDutyMalwareScanStatus"

  attr_reader :name

  def self.from_env(env_name) = ENV[env_name].presence&.then { new(_1) }

  def initialize(name)
    @name = name
  end

  def create(key, bytes) = call(key) { s3.put_object(bucket: name, key:, body: bytes, if_none_match: "*").version_id }
  def write(key, bytes) = call(key) { s3.put_object(bucket: name, key:, body: bytes).version_id }
  def read(key) = call(key) { s3.get_object(bucket: name, key:).body.read.b }
  def upload(key, path) = call(key) { transfer.upload_file(path.to_s, bucket: name, key:) }

  # 最新の版を消した印を付ける（版のあるバケットでは、前の版は保持期限まで残る）
  def delete(key) = call(key) { s3.delete_object(bucket: name, key:) }
  def delete_prefix(prefix) = keys(prefix).each { delete(_1) }

  def exist?(key)
    call(key) { s3.head_object(bucket: name, key:) }
    true
  rescue AwsCalls::Missing
    false
  end

  # 最新の版（消した印の付いたものを除く）
  def objects(prefix)
    call(prefix) { s3.list_objects_v2(bucket: name, prefix:).flat_map { _1.contents.to_a } }
  end

  def keys(prefix) = objects(prefix).map(&:key).sort

  def folders(prefix)
    call(prefix) { s3.list_objects_v2(bucket: name, prefix:, delimiter: "/").flat_map { _1.common_prefixes.to_a } }
      .map { _1.prefix.delete_prefix(prefix).delete_suffix("/") }.sort
  end

  # prefix の下を dir に写す（prefix を除いた名前で）
  def download(prefix, dir)
    keys(prefix).each do |key|
      path = Pathname(dir).join(key.delete_prefix(prefix))
      raise AwsCalls::Error, "キーの形が違います: #{key}" unless path.cleanpath.to_s.start_with?("#{Pathname(dir).cleanpath}/")

      FileUtils.mkdir_p(path.dirname)
      call(key) { s3.get_object(bucket: name, key:, response_target: path.to_s) }
    end
  end

  # 最新の版の保持期限（コンプライアンスモード）を date の 0 時（日本時間。DB の廃棄の決まりと同じ）まで延ばす。もう長いものは変えない
  def extend_lock(prefix, date)
    until_time = date.to_date.in_time_zone("Asia/Tokyo").to_time
    keys(prefix).each do |key|
      call(key) do
        current = s3.head_object(bucket: name, key:).object_lock_retain_until_date
        next if current && current >= until_time

        s3.put_object_retention(bucket: name, key:, retention: { mode: "COMPLIANCE", retain_until_date: until_time })
      end
    end.size
  end

  # すべての版と消した印を消す。=> 消した版の数。保持期限の前のものが 1 つでもあれば AwsCalls::Error
  def purge(prefix)
    pages = call(prefix) { s3.list_object_versions(bucket: name, prefix:).map { [ _1.versions.to_a, _1.delete_markers.to_a ] } }
    versions = pages.flat_map(&:first)
    (versions + pages.flat_map(&:last)).each_slice(1000) do |slice|
      errors = call(prefix) do
        s3.delete_objects(bucket: name, delete: { quiet: true, objects: slice.map { { key: _1.key, version_id: _1.version_id } } }).errors
      end
      raise AwsCalls::Error, "#{prefix}: 消せないオブジェクトがあります（#{errors.first.code}）" if errors.any?
    end
    versions.size
  end

  def url(key, filename:, type:)
    call(key) do
      Aws::S3::Presigner.new(client: s3).presigned_url(
        :get_object, bucket: name, key:, expires_in: URL_SECONDS, response_content_type: type, response_cache_control: "no-store",
                     response_content_disposition: ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename:)
      )
    end
  end

  # GuardDuty のマルウェアの検査の結果（NO_THREATS_FOUND・THREATS_FOUND・UNSUPPORTED・ACCESS_DENIED・FAILED）。まだなら nil
  def scan_result(key)
    call(key) { s3.get_object_tagging(bucket: name, key:).tag_set }.find { _1.key == SCAN_TAG }&.value
  end

  private

  def s3 = AwsCalls.s3
  def transfer = Aws::S3::TransferManager.new(client: s3)
  def call(key, &) = s3 && AwsCalls.wrap("s3://#{name}/#{key}", &)
end
