# frozen_string_literal: true

require "rails_helper"

# 本番・UAT の置き場所（S3）と公開の署名（KMS）の呼び出し（DS-01 10.7）。AWS Emulator に対して流す（EDC_AWS_EMULATOR=1。CI と
# tools/aws_emulator）。IAM・Object Lock・アカウントをまたぐアクセスは、AWS の UAT で確かめる（基本設計 10 章）
RSpec.describe "AWS の置き場所と署名", if: ENV["EDC_AWS_EMULATOR"] == "1" do
  let(:s3) { AwsCalls.s3 }
  let(:kms) { AwsCalls.kms }

  before do
    raise "エミュレータ以外には流さない" unless ENV["AWS_ENDPOINT_URL"].to_s.start_with?("https://127.0.0.1:")

    stub_const("ENV", ENV.to_h)
  end

  def bucket!(env_name, lock: false)
    "edc-#{SecureRandom.hex(6)}".tap do |name|
      s3.create_bucket(bucket: name, object_lock_enabled_for_bucket: lock)
      ENV[env_name] = name
    end
  end

  def fetch(url)
    uri = URI(url)
    Net::HTTP.start(uri.host, uri.port, use_ssl: true, ca_file: ENV.fetch("AWS_CA_BUNDLE")) { _1.get(uri.request_uri) }
  end

  def folder(files)
    Dir.mktmpdir do |dir|
      files.each { |name, text| File.join(dir, name).then { |p| FileUtils.mkdir_p(File.dirname(p)); File.write(p, text) } }
      yield dir
    end
  end

  describe FileStore do
    it "原本と非盲検の報告を別のバケットに置く", urs: %w[URS-PRT-001 URS-RND-010] do
      documents = bucket!("EDC_DOCUMENTS_BUCKET")
      unblinded = bucket!("EDC_UNBLINDED_BUCKET")
      a = described_class.put("protocol_documents/1", "原本".b)
      b = described_class.put("rand_verify/1", "群")
      expect([ described_class.read(a), described_class.read(b).force_encoding("UTF-8") ]).to eq([ "原本".b, "群" ])
      expect([ S3Bucket.new(documents).keys(""), S3Bucket.new(unblinded).keys("") ]).to eq([ [ a ], [ b ] ])
    end

    it "片方だけの指定・同じバケットは止める" do
      name = bucket!("EDC_DOCUMENTS_BUCKET")
      expect { described_class.put("rand_verify/1", "x") }.to raise_error(KeyError)
      ENV["EDC_UNBLINDED_BUCKET"] = name
      expect { described_class.put("rand_verify/1", "x") }.to raise_error(KeyError)
    end
  end

  describe Exports::Store do
    it "置いて、5 分の署名付き URL を返す。ない・期限を過ぎた・書き換えた URL では取れない", urs: %w[URS-EXP-001] do
      bucket!("EDC_EXPORT_BUCKET")
      prefix = "exports/1/exp_#{'0' * 26}"
      source = Rails.root.join("tmp/aws_#{SecureRandom.hex(4)}.zip").tap { File.binwrite(_1, "zip") }
      key = described_class.put(prefix, "a.zip", source)
      expect(source).not_to exist
      url = described_class.download(key, filename: "データ.zip", type: "application/zip")
      expect(url).to include("X-Amz-Expires=300")
      res = fetch(url)
      expect([ res.code, res.body, res["content-type"] ]).to eq(%w[200 zip application/zip])
      expect(res["content-disposition"]).to include("attachment", "filename*=UTF-8''")
      expect(fetch(url.sub("a.zip", "b.zip")).code).to eq("403")
      expect(described_class.download("#{prefix}/none.zip", filename: "x", type: "application/zip")).to be_nil
      expect { described_class.download("exports/../x", filename: "x", type: "x") }.to raise_error(Exports::Store::Error)
    end
  end

  describe Archives::Store do
    let(:prefix) { "archive/EX-1/arc_#{'0' * 26}" }

    it "置く・作り直す・検証のために写す・保持期限を延ばす（短くはしない）・期限の前は廃棄できない", urs: %w[URS-REC-005] do
      name = bucket!("EDC_ARCHIVE_BUCKET", lock: true)
      folder("manifest.json" => "old", "old.txt" => "x") { described_class.place(prefix, _1) }
      described_class.clear(prefix)
      folder("manifest.json" => "{}", "db/a.jsonl" => "1\n") { described_class.place(prefix, _1) }
      folder("addendum/manifest.json" => "+") { described_class.place(prefix, _1) }
      files = described_class.with_folder(prefix) { |d| d.glob("**/*").select(&:file?).to_h { |f| [ f.relative_path_from(d).to_s, f.read ] } }
      expect(files).to eq("manifest.json" => "{}", "db/a.jsonl" => "1\n", "addendum/manifest.json" => "+")
      described_class.clear_addendum(prefix)
      expect(described_class.download("#{prefix}/addendum/manifest.json", filename: "m", type: "x")).to be_nil
      expect(fetch(described_class.download("#{prefix}/db/a.jsonl", filename: "a.jsonl", type: "text/plain")).body).to eq("1\n")

      date = 1.year.from_now.to_date
      expect(described_class.extend_lock(prefix, date.to_s)).to eq(2)
      expect(described_class.extend_lock(prefix, (date - 30).to_s)).to eq(2)
      until_time = s3.head_object(bucket: name, key: "#{prefix}/manifest.json").object_lock_retain_until_date
      expect(until_time.in_time_zone("Asia/Tokyo").iso8601).to eq("#{date.iso8601}T00:00:00+09:00")
      expect { described_class.dispose(prefix) }.to raise_error(AwsCalls::Error)
      expect(fetch(described_class.download("#{prefix}/manifest.json", filename: "m", type: "x")).body).to eq("{}")
    end

    it "保持期限のないものは、前の版と消した印も含めて廃棄する" do
      name = bucket!("EDC_ARCHIVE_BUCKET", lock: true)
      2.times { folder("a.txt" => "x", "b.txt" => "y") { described_class.place(prefix, _1) } }
      described_class.clear(prefix)
      expect(described_class.dispose(prefix)).to eq(4)
      left = s3.list_object_versions(bucket: name)
      expect([ left.versions.to_a, left.delete_markers.to_a ]).to eq([ [], [] ])
    end
  end

  describe Audit::ExternalStore do
    it "同じキーには 2 度書かず、一覧・登録・保持期限・削除の印が手元と同じに動く", urs: %w[URS-REC-005] do
      bucket!("EDC_AUDIT_BUCKET", lock: true)
      key = described_class.key("EX-1", Date.new(2026, 12, 1), 1, 5)
      expect(described_class.free_key(key)).to eq(key)
      expect(described_class.put(key, "a")).to be_present
      expect { described_class.put(key, "b") }.to raise_error(AwsCalls::Conflict)
      described_class.put(described_class.manifest_key(key), "{}")
      described_class.put(described_class.key(nil, Date.new(2026, 12, 1), 1, 2), "g")
      branch = described_class.branch_key("EX-1", Time.utc(2026, 12, 22))
      described_class.put(branch, "{}")
      expect(described_class.free_key(key)).to end_with("01_1-5_2.jsonl.gz")
      expect(described_class.object_keys("EX-1")).to eq([ key ])
      expect(described_class.branch_keys("EX-1")).to eq([ branch ])
      expect(described_class.folders).to eq(%w[EX-1 _global])
      expect(described_class.read(key)).to eq("a")
      expect(described_class.extend_lock("EX-1", 1, 1.year.from_now.to_date.to_s)).to eq(3)
      expect { described_class.dispose("EX-1") }.to raise_error(AwsCalls::Error)
      described_class.remove(described_class.key(nil, Date.new(2026, 12, 1), 1, 2))
      expect(described_class.object_keys(nil)).to eq([])
    end
  end

  describe Release::Box do
    it "置く（2 度目は変えない）・古い順に取り出す・使う・使えなかった", urs: %w[URS-BLD-010] do
      name = bucket!("EDC_RELEASE_INBOX_BUCKET")
      box = Release::Inbox
      no1, no2 = Array.new(2) { "pkg_#{ULID.generate}" }
      k1 = box.put("EX-1", no1, "one")
      expect(box.put("EX-1", no1, "changed")).to eq(k1)
      expect(box.read(k1)).to eq("one")
      k2 = box.put("EX-2", no2, "two")
      S3Bucket.new(name).write("incoming/EX-1/other.txt", "x")
      expect(box.pending).to contain_exactly(k1, k2)
      expect(box.pending(oid: "EX-2")).to eq([ k2 ])
      claimed = box.claim(k1)
      expect([ claimed, box.read(claimed), box.exist?(k1), box.claim(k1) ]).to eq([ k1.sub("incoming", "processed"), "one", false, nil ])
      failed = box.fail!(claimed, "理由")
      expect(S3Bucket.new(name).read(failed.sub(".edcpkg", ".error.txt")).force_encoding("UTF-8")).to include("理由")
      expect(box.exist?(claimed)).to be(false)
    end

    it "読む権限のない送る側では、あるかどうかを「ない」とみなす" do
      bucket!("EDC_RELEASE_INBOX_BUCKET")
      key = Release::Inbox.key_for("EX-1", "pkg_#{ULID.generate}")
      allow(s3).to receive(:head_object).and_raise(Aws::S3::Errors::Forbidden.new(nil, "403"))
      expect(Release::Inbox.exist?(key)).to be(false)
    end
  end

  describe Release::Signer do
    def key! = kms.create_key(key_spec: "ECC_NIST_P256", key_usage: "SIGN_VERIFY").key_metadata.arn
    def pem(arn) = OpenSSL::PKey.read(kms.get_public_key(key_id: arn).public_key).public_to_pem

    it "KMS で署名し、固定した公開鍵だけを信頼する。鍵の交代の間は 2 つ", urs: %w[URS-BLD-010] do
      uat, other, following = Array.new(3) { key! }
      ENV["EDC_RELEASE_SIGN_KEY"] = uat
      expect { described_class.verify("m", "s") }.to raise_error(KeyError, /TRUSTED_KEYS/)
      ENV["EDC_RELEASE_TRUSTED_KEYS"] = pem(uat).gsub("\n", "\\n") + pem(following)
      signature, id = described_class.sign("manifest")
      expect(id).to match(/\Akms:ecdsa-p256:[0-9a-f]{64}\z/)
      expect(described_class.verify("manifest", signature)).to eq(id)
      expect(described_class.verify("manifesT", signature)).to be_nil
      ENV["EDC_RELEASE_SIGN_KEY"] = following
      expect(described_class.verify("x", described_class.sign("x").first)).to be_present
      ENV["EDC_RELEASE_SIGN_KEY"] = other
      expect(described_class.verify("x", described_class.sign("x").first)).to be_nil
      ENV["EDC_RELEASE_SIGN_KEY"] = "arn:aws:kms:us-east-1:000000000000:key/none"
      expect { described_class.sign("x") }.to raise_error(AwsCalls::Error)
    end
  end

  describe ProtocolDocuments::ScanResults do
    let!(:world) { uat_study! }
    let(:study) { world[0] }
    let(:dm) { world[1] }

    def upload!(version)
      allow(Rails.configuration.x).to receive(:malware_scan).and_return(nil)
      r = ProtocolDocuments::Upload.call(web_ctx(dm), study:, doc_kind: "protocol", protocol_version: version, file_name: "p.pdf", bytes: "%PDF-1.7 #{version}")
      expect(r).to be_success
      r.value
    end

    def tag!(doc, value)
      s3.put_object_tagging(bucket: ENV.fetch("EDC_DOCUMENTS_BUCKET"), key: doc.storage_key,
                            tagging: { tag_set: [ { key: S3Bucket::SCAN_TAG, value: } ] })
    end

    def status(doc) = read_scope(study) { ProtocolDocument.find_by!(study_id: study.id, id: doc.id).scan_status }

    it "タグで使用可・検出を記録し、検査できないもの・遅いものは使えないまま知らせる", urs: %w[URS-PRT-001] do
      bucket!("EDC_DOCUMENTS_BUCKET")
      bucket!("EDC_UNBLINDED_BUCKET")
      clean, infected, unsupported, late = %w[11.0 12.0 13.0 14.0].map { upload!(_1) }
      tag!(clean, "NO_THREATS_FOUND")
      tag!(infected, "THREATS_FOUND")
      tag!(unsupported, "UNSUPPORTED")
      expect(described_class.run!).to include(clean: 1, infected: 1, waiting: 2, problems: [ a_string_including("原本 #{unsupported.id}", "UNSUPPORTED") ])
      expect([ clean, infected, unsupported, late ].map { status(_1) }).to eq(%w[clean infected pending pending])
      expect(described_class.run!(now: 2.hours.from_now)[:problems].size).to eq(2)
    end
  end
end
