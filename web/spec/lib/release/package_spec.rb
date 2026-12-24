# frozen_string_literal: true

require "rails_helper"

# 公開のパッケージの部品（DS-11 5.2・6 章の 1、16 章の RSpec（パッケージ））: 署名と検証（鍵の取り違え・改ざんを拒む）、
# zip の安全な展開（決まった 4 つとプロトコルの原本だけ・各 1 回・大きさの上限・パス）、受け取り箱（置く・取り込みに使う・失敗）、
# 本番の結果の知らせ（9 章。本番の鍵で署名し UAT の鍵では確かめられない・形・結果の受け取り箱。2026-12-13）
RSpec.describe "公開のパッケージの部品（DS-11）", urs: %w[URS-REL-004] do
  let(:files) { { manifest_text: '{"format":"edcpkg/1"}', signature: "sig".b, spec_yaml: "study:\n  oid: X\n", spec_json: '{"spec_version":"1"}' } }

  before { clear_release_inbox! }

  def zip(entries)
    Zip::OutputStream.write_buffer(StringIO.new) do |zos|
      entries.each do |name, data|
        zos.put_next_entry(name)
        zos.write(data)
      end
    end.string
  end

  it "受け取り箱の置き場所の名前は、S3 ならバケット（手元のフォルダの設定がなくても出せる。定期処理の記録）、手元ならフォルダ" do
    expect(Release::Inbox::BOX.place_name).to eq(Release::Settings.inbox_root.to_s)
    { "EDC_RELEASE_INBOX_BUCKET" => Release::Inbox::BOX, "EDC_RELEASE_RESULTS_BUCKET" => Release::ResultBox::BOX }.each do |env, box|
      stub_const("ENV", ENV.to_h.merge(env => "box-1"))
      allow(Release::Settings).to receive(:path).and_raise(KeyError)
      expect(box.place_name).to eq("s3://box-1")
    end
  end

  describe Release::Signer do
    it "manifest.json に ECDSA P-256 で署名し、信頼する公開鍵で確かめる。1 バイトでも違えば・別の鍵の署名なら確かめられない" do
      signature, key_id = described_class.sign("manifest")
      expect(key_id).to match(/\Alocal:ecdsa-p256:[0-9a-f]{64}\z/)
      expect(described_class.verify("manifest", signature)).to eq(key_id)
      expect(described_class.verify("manifesT", signature)).to be_nil
      expect(described_class.verify("manifest", "x".b)).to be_nil

      other = OpenSSL::PKey::EC.generate("prime256v1") # 信頼していない鍵
      expect(described_class.verify("manifest", other.sign("SHA256", "manifest"))).to be_nil
      expect(Release::Settings.key_root.join("uat_signing.pem")).to exist # 権限 0600（Windows のフォルダの上では効かない）
      expect(Dir[Release::Settings.key_root.join("trusted", "*.pem").to_s]).not_to be_empty
    end

    it "本番の鍵（結果の知らせ）と UAT の鍵（パッケージ）は別で、互いの署名を確かめない" do
      uat_sig, uat_id = described_class.sign("body")
      prod_sig, prod_id = described_class.sign("body", as: :production)
      expect(prod_id).not_to eq(uat_id)
      expect(described_class.verify("body", prod_sig, from: :production)).to eq(prod_id)
      expect(described_class.verify("body", prod_sig)).to be_nil
      expect(described_class.verify("body", uat_sig, from: :production)).to be_nil
      expect(Release::Settings.key_root.join("production_signing.pem")).to exist
      expect(Dir[Release::Settings.key_root.join("trusted_production", "*.pem").to_s]).not_to be_empty
      expect { described_class.sign("body", as: :other) }.to raise_error(KeyError)
    end
  end

  describe Release::ResultNotice do
    let(:no) { "pkg_#{ULID.generate}" }
    let(:body) do
      { "format" => "edcres/1", "package" => no, "study" => { "oid" => "EX-001" }, "result" => "published", "label" => "v1.1",
        "decided_at" => "2026-12-13T09:00:00Z", "decided_by" => "demo.lead", "source" => "approve" }
    end

    it "本文を JCS にして本番の鍵で署名し、読み戻して確かめる。本文を変えれば確かめられない" do
      bytes, body_text, key_id = described_class.build(body.merge("comment" => nil))
      parsed = described_class.parse(bytes)
      expect(parsed.body).to eq(body)
      expect(parsed.body_text).to eq(body_text)
      expect(described_class.verify(parsed)).to eq(key_id)
      envelope = JSON.parse(bytes)
      envelope["body"] = envelope["body"].sub("v1.1", "v1.2")
      expect(described_class.verify(described_class.parse(JSON.generate(envelope)))).to be_nil
    end

    it "形の違う知らせ・本文の値の違い・大きすぎるものは読まない" do
      bytes, = described_class.build(body)
      envelope = JSON.parse(bytes)
      [ "", "x" * (64 * 1024 + 1), "[]", "{}", JSON.generate(envelope.merge("extra" => 1)), JSON.generate(envelope.merge("format" => "edcres/2")),
        JSON.generate(envelope.merge("signature" => "***")), JSON.generate(envelope.merge("body" => "[1]")) ].each do |bad|
        expect { described_class.parse(bad) }.to raise_error(described_class::Invalid)
      end
      { "result" => "rejected", "label" => "v1.1（u1）", "package" => "pkg_1", "decided_at" => "2026-12-13 09:00",
        "decided_by" => "x", "source" => "import_failed", "study" => { "oid" => "../x" }, "other" => 1 }.each do |k, v|
        expect { described_class.build(body.merge(k => v)) }.to raise_error(described_class::Invalid), k
      end
      expect { described_class.build(body.merge("source" => "reject")) }.to raise_error(described_class::Invalid, /source/) # 却下なのに公開
      rejected = body.merge("result" => "rejected", "label" => nil, "source" => "reject", "comment" => "準備が終わっていない")
      expect { described_class.build(rejected) }.not_to raise_error
      expect { described_class.build(rejected.merge("comment" => "x" * 1001)) }.to raise_error(described_class::Invalid)
    end
  end

  describe Release::ResultBox do
    it "結果の知らせは .edcres で、パッケージの受け取り箱とは別のフォルダに置く" do
      no = "pkg_#{ULID.generate}"
      key = described_class.put("EX-001", no, "notice")
      expect(key).to eq("incoming/EX-001/#{no}.edcres")
      expect(described_class.path(key).to_s).to start_with(Release::Settings.results_root.to_s)
      expect(Release::Inbox.pending).to eq([])
      expect(described_class.pending(oid: "EX-001")).to eq([ key ])
      expect(described_class.pending(oid: "EX-002")).to eq([])
      expect(described_class.pending(oid: "../x")).to eq([])
      processed = described_class.claim(key)
      expect(described_class.pending(oid: "../processed/EX-001")).to eq([]) # 使ったものを OID の形で拾い直さない
      expect(described_class.exist?(processed)).to be(true)
      expect { described_class.read("incoming/EX-001/#{no}.edcpkg") }.to raise_error(Release::Box::Error)
    end
  end

  describe Release::Package do
    it "4 つのファイルを入れた zip を作り、同じ内容を読み戻す" do
      parsed = described_class.parse(described_class.build(**files))
      expect(parsed.to_h).to eq(files.merge(protocols: {}))
      expect(parsed.manifest_text.encoding).to eq(Encoding::UTF_8)
    end

    it "プロトコルの原本は protocol/<SHA-256> で入れ、名前と中身の SHA-256 が合うものを 2 つまで読む（2026-12-14）", urs: "URS-PRT-007" do
      pdf = "%PDF-1.7 原本".b
      docx = "PK\x03\x04 原本".b
      protocols = [ pdf, docx ].to_h { [ Digest::SHA256.hexdigest(_1), _1 ] }
      parsed = described_class.parse(described_class.build(**files, protocols:))
      expect(parsed.protocols).to eq(protocols)
      expect(parsed.protocols.values.map(&:encoding)).to all(eq(Encoding::BINARY))

      base = files.transform_keys { { manifest_text: "manifest.json", signature: "signature.bin", spec_yaml: "spec.yaml", spec_json: "spec.json" }[_1] }
      wrong = base.merge("protocol/#{Digest::SHA256.hexdigest('other')}" => pdf)
      expect { described_class.parse(zip(wrong)) }.to raise_error(Release::Package::Invalid, /SHA-256/)
      three = base.merge(protocols.transform_keys { "protocol/#{_1}" }).merge("protocol/#{Digest::SHA256.hexdigest('c')}" => "c")
      expect { described_class.parse(zip(three)) }.to raise_error(Release::Package::Invalid, /2 つ/)
      upper = base.merge("protocol/#{Digest::SHA256.hexdigest(pdf).upcase}" => pdf)
      expect { described_class.parse(zip(upper)) }.to raise_error(Release::Package::Invalid, /想定外/)
      expect { described_class.parse(zip(base.merge("protocol/../x" => pdf))) }.to raise_error(Release::Package::Invalid, /想定外/)
      stub_const("Release::Package::PROTOCOL_BYTES", 8)
      expect { described_class.parse(zip(base.merge("protocol/#{Digest::SHA256.hexdigest(pdf)}" => pdf))) }
        .to raise_error(Release::Package::Invalid, /大きすぎ/)
      expect { described_class.build(**files, protocols: { "0" * 64 => "x" }) }.to raise_error(Release::Package::Invalid, /SHA-256/)
    end

    it "決まった名前のほかのファイル・同じ名前の 2 つ目・パスつきの名前・足りないファイル・大きすぎるもの・zip でないものは読まない" do
      base = files.transform_keys { { manifest_text: "manifest.json", signature: "signature.bin", spec_yaml: "spec.yaml", spec_json: "spec.json" }[_1] }
      expect { described_class.parse(zip(base.merge("extra.txt" => "x"))) }.to raise_error(Release::Package::Invalid, /想定外/)
      twice = zip(base.to_a + [ [ "spec.yamX", "again" ] ]).gsub("spec.yamX".b, "spec.yaml".b) # 同じ名前の 2 つ目（手で組んだ zip）
      expect { described_class.parse(twice) }.to raise_error(Release::Package::Invalid, /2 つ/)
      expect { described_class.parse(zip(base.except("spec.yaml").merge("../spec.yaml" => "x"))) }.to raise_error(Release::Package::Invalid)
      expect { described_class.parse(zip(base.except("signature.bin"))) }.to raise_error(Release::Package::Invalid, /signature.bin/)
      expect { described_class.parse(zip(base.merge("signature.bin" => "s" * 2000))) }.to raise_error(Release::Package::Invalid, /大きすぎ/)
      expect { described_class.parse(zip(base.merge("spec.yaml" => "\xFF\xFE".b))) }.to raise_error(Release::Package::Invalid, /UTF-8/)
      expect { described_class.parse("not a zip") }.to raise_error(Release::Package::Invalid)
      expect { described_class.parse("") }.to raise_error(Release::Package::Invalid)
    end
  end

  describe Release::Inbox do
    let(:no) { "pkg_#{ULID.generate}" }

    it "試験ごとのフォルダに置き（同じものは置き直さない）、取り込みに使うときに processed へ、失敗は failed へ理由と移す" do
      key = described_class.put("EX-001", no, "first")
      expect(key).to eq("incoming/EX-001/#{no}.edcpkg")
      expect(described_class.put("EX-001", no, "second")).to eq(key)
      expect(described_class.read(key)).to eq("first")
      expect(described_class.pending).to eq([ key ])

      claimed = described_class.claim(key)
      expect(claimed).to eq("processed/EX-001/#{no}.edcpkg")
      expect(described_class.claim(key)).to be_nil # 別のワーカーが先に移した
      expect(described_class.pending).to eq([])

      failed = described_class.fail!(claimed, "署名を確かめられない")
      expect(failed).to eq("failed/EX-001/#{no}.edcpkg")
      expect(File.read(described_class.root.join("failed/EX-001/#{no}.error.txt"))).to include("署名を確かめられない")
    end

    it "試験 OID・パッケージ ID・保存キーの形が違えば（パスを含めば）使わない" do
      expect { described_class.put("../x", no, "a") }.to raise_error(Release::Inbox::Error)
      expect { described_class.put("EX-001", "pkg_1", "a") }.to raise_error(Release::Inbox::Error)
      expect { described_class.read("incoming/../../config/master.key") }.to raise_error(Release::Inbox::Error)
    end
  end
end
