# 運用の確認のバケットと鍵をエミュレータに作り、環境変数の形で標準出力に出す（UAT の分と本番環境の分）。DS-01 10.7
abort "エミュレータ以外には流しません" unless ENV["AWS_ENDPOINT_URL"].to_s.start_with?("https://127.0.0.1:")
require "aws-sdk-s3"
require "aws-sdk-kms"
require "openssl"

s3 = Aws::S3::Client.new
kms = Aws::KMS::Client.new
bucket = lambda do |name, lock: false|
  s3.create_bucket(bucket: name, object_lock_enabled_for_bucket: lock)
  if lock
    s3.put_object_lock_configuration(bucket: name, object_lock_configuration: {
      object_lock_enabled: "Enabled", rule: { default_retention: { mode: "COMPLIANCE", days: 90 } }
    })
  end
  name
end
keys = %w[uat prod].to_h do |env|
  arn = kms.create_key(key_spec: "ECC_NIST_P256", key_usage: "SIGN_VERIFY").key_metadata.arn
  [ env, { arn:, pem: OpenSSL::PKey.read(kms.get_public_key(key_id: arn).public_key).public_to_pem.gsub("\n", "\\n") } ]
end
inbox = bucket.call("edc-ops-release-inbox")
results = bucket.call("edc-ops-release-results")
%w[uat prod].each do |env|
  vars = { EDC_DOCUMENTS_BUCKET: bucket.call("edc-ops-#{env}-documents"), EDC_UNBLINDED_BUCKET: bucket.call("edc-ops-#{env}-unblinded"),
           EDC_EXPORT_BUCKET: bucket.call("edc-ops-#{env}-exports"), EDC_ARCHIVE_BUCKET: bucket.call("edc-ops-#{env}-archive", lock: true),
           EDC_AUDIT_BUCKET: bucket.call("edc-ops-#{env}-audit", lock: true), EDC_RELEASE_INBOX_BUCKET: inbox, EDC_RELEASE_RESULTS_BUCKET: results,
           EDC_RELEASE_SIGN_KEY: keys[env][:arn], EDC_RELEASE_TRUSTED_KEYS: keys[env == "uat" ? "prod" : "uat"][:pem] }
  File.write("#{ARGV.fetch(0)}/aws_#{env}.env", vars.map { |k, v| "export #{k}='#{v}'\n" }.join, perm: 0o600)
end
