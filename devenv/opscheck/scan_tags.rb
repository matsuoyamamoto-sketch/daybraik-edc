# GuardDuty の代わり: 今の環境の原本のバケットで、検査の結果のタグがないものに「問題なし」を付ける（エミュレータだけ）
abort "エミュレータ以外には流しません" unless ENV["AWS_ENDPOINT_URL"].to_s.start_with?("https://127.0.0.1:")
require "aws-sdk-s3"
s3 = Aws::S3::Client.new
bucket = ENV.fetch("EDC_DOCUMENTS_BUCKET")
s3.list_objects_v2(bucket:).contents.each do |o|
  next if s3.get_object_tagging(bucket:, key: o.key).tag_set.any? { _1.key == "GuardDutyMalwareScanStatus" }

  s3.put_object_tagging(bucket:, key: o.key, tagging: { tag_set: [ { key: "GuardDutyMalwareScanStatus", value: "NO_THREATS_FOUND" } ] })
  puts "検査済みのタグ: #{o.key}"
end
