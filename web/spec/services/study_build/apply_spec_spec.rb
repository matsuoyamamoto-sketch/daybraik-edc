# frozen_string_literal: true

require "rails_helper"

# spec の取り込み（DS-03 4〜8 章）: plan（何も保存しない）→ 適用（改訂・要素・監査証跡）
RSpec.describe StudyBuild::ApplySpec do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:ctx) { web_ctx(dm) }
  let(:yaml) { sample_yaml(study.oid) }

  describe "plan" do
    it "エラーのない spec は適用でき、差分・件数・未レビューの数を返す（何も保存しない）", urs: %w[URS-REL-002 URS-CRF-008] do
      plan = plan_spec(ctx, study, yaml)
      expect(plan.errors).to be_empty
      expect(plan).to be_applicable
      expect(plan.revision).to eq(1)
      expect(plan.changes.map(&:op).uniq).to eq([ "add" ])
      expect(plan.summary["item"]["add"]).to eq(plan.counts["items"])
      expect(plan.unreviewed).to eq(1) # 例の spec の origin: ai は項目 AE.AEIRR だけ
      expect(plan.digest).to match(/\Asha256:[0-9a-f]{64}\z/)
      expect(plan.warnings.map(&:path)).to include("study.protocol.version") # 原本が未登録
      expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(0)
    end

    it "同じ入力なら plan_digest は同じ。変更理由・YAML が違えば変わる" do
      a = plan_spec(ctx, study, yaml).digest
      expect(plan_spec(ctx, study, yaml).digest).to eq(a)
      expect(plan_spec(ctx, study, yaml, reason: "別の理由です").digest).not_to eq(a)
      expect(plan_spec(ctx, study, "#{yaml}\n# コメント\n").digest).not_to eq(a)
    end

    it "検査のエラー・試験の属性の不一致はエラー" do
      bad = mutate_yaml(yaml) { _1["study"]["blinding"] = "open" }
      expect(plan_spec(ctx, study, bad).errors.map(&:path)).to eq([ "study.blinding" ])
      other = mutate_yaml(yaml) do
        _1["study"]["oid"] = "OTHER-001"
        _1["study"]["regulatory_category"] = "non_gcp"
      end
      expect(plan_spec(ctx, study, other).errors.map(&:path)).to include("study.oid", "study.regulatory_category")
      broken = mutate_yaml(yaml) { find_item(_1, "DM", "SEX")["codelist"] = "CL.NONE" }
      expect(plan_spec(ctx, study, broken).errors.map(&:message)).to include(match(/コードリスト 'CL.NONE' が存在しません/))
      expect(plan_spec(ctx, study, "a: [").errors.first.path).to start_with("YAML")
      expect(plan_spec(ctx, study, yaml, reason: "短い").errors.map(&:path)).to eq([ "change_reason" ])
    end

    it "試験の EDC のロールが spec の roles にないとエラー" do
      create_role!(study, code: "EXTRA", permissions: %w[study.read])
      expect(plan_spec(ctx, study, yaml).errors.map(&:message)).to include(match(/ロール EXTRA が spec の roles にありません/))
    end

    it "全施設の付与があるロールを site_scoped にできない" do
      crc = create_role!(study, code: "CRC", permissions: %w[study.read]) # EDC では施設単位でない（spec では site_scoped）
      grant!(create_user!, crc)
      expect(plan_spec(ctx, study, yaml).errors.map(&:path)).to include("roles/CRC")
    end

    it "登録済みのプロトコルの版なら警告しない" do
      ProtocolDocuments::Upload.call(ctx, study:, doc_kind: "protocol", protocol_version: "1.0", file_name: "p.pdf", bytes: "%PDF-1.7 x")
      expect(plan_spec(ctx, study, yaml).warnings.map(&:path)).not_to include("study.protocol.version")
    end

    it "study.protocol.sha256 を書いたら、登録済みの使用可の原本と照らす（違えば警告。protocol_get で渡した原本。2026-12-14）", urs: "URS-PRT-007" do
      bytes = "%PDF-1.7 x".b
      ProtocolDocuments::Upload.call(ctx, study:, doc_kind: "protocol", protocol_version: "1.0", file_name: "p.pdf", bytes:)
      with_sha = ->(sha) { mutate_yaml(yaml) { _1["study"]["protocol"]["sha256"] = sha } }
      expect(plan_spec(ctx, study, with_sha.call(Digest::SHA256.hexdigest(bytes))).warnings.map(&:path)).not_to include("study.protocol.sha256")
      warning = plan_spec(ctx, study, with_sha.call("0" * 64)).warnings.find { _1.path == "study.protocol.sha256" }
      expect(warning.message).to include("1.0", "000000000000…")
    end
  end

  describe "適用" do
    it "改訂 r1 と要素を作り、記録者・経路は DB が入れ、監査証跡に残す", urs: %w[URS-REL-001 URS-AUD-001] do
      version = apply_spec!(ctx, study, yaml, sources: [ "プロトコル 1.0" ])
      expect(version).to have_attributes(kind: "draft", seq: 1, created_by: dm.id, channel: "web", origin: "human",
                                         change_reason: "プロトコル 1.0 からの作成", source_documents: [ "プロトコル 1.0" ])
      plan = plan_spec(ctx, study, yaml, base: 1)
      expect(version.json_sha256).to eq(EdcSpec::Jcs.sha256(EdcSpec::Normalize.call(EdcSpec::Loader.load(yaml).first, StudyBuild::Engine.schema)))
      expect(version.spec_yaml).to eq(yaml)
      expect(plan.changes).to be_empty # 同じ spec をもう一度送ると差分なし
      rows = read_scope(study) { SpecElement.where(study_id: study.id, version_id: version.id).to_a }
      expect(rows.size).to eq(plan.elements.size)
      ev = audit_events(study.id).last
      expect(ev).to have_attributes(action: "spec_version.create", target_ref: "#{study.oid}/r1", reason: "プロトコル 1.0 からの作成")
      expect(ev.new_value).to include("revision" => 1, "json_sha256" => version.json_sha256_hex)
    end

    # MCP の改訂（変わった要素がすべてレビューの対象）は、DB が MCP の plan の適用の中でだけ版を作らせるため、MCP の段で試す
    it "画面の改訂では origin: ai の要素だけがレビューの対象", urs: "URS-PRT-005" do
      v1 = apply_spec!(ctx, study, yaml)
      pending = read_scope(study) { SpecElementReviewStatus.where(study_id: study.id, version_id: v1.id, needs_review: true).pluck(:element_key) }
      expect(pending).to eq([ "item:AE.AEIRR" ])
    end

    it "基準の改訂が古ければ STALE_OBJECT（楽観ロック）", urs: "URS-REL-001" do
      apply_spec!(ctx, study, yaml)
      second = mutate_yaml(yaml) { _1["study"]["name"]["ja"] = "名前を変えた" }
      expect(apply_spec(ctx, study, second, base: nil).code).to eq(:STALE_OBJECT)
      plan = plan_spec(ctx, study, second, base: 1)
      apply_spec!(web_ctx(builder!(study)), study, mutate_yaml(yaml) { _1["study"]["phase"] = "III" }, base: 1)
      result = apply_spec(ctx, study, second, base: 1, digest: plan.digest)
      expect(result.code).to eq(:STALE_OBJECT)
    end

    it "確かめた plan と内容が違えば適用しない（plan_digest の不一致）" do
      result = apply_spec(ctx, study, yaml, digest: "sha256:#{'0' * 64}")
      expect(result.code).to eq(:STALE_OBJECT)
      expect(result.message).to match(/確認した内容から変わっています/)
    end

    it "エラーのある plan は適用しない（INVALID_INPUT と一覧）" do
      bad = mutate_yaml(yaml) { _1["study"]["blinding"] = "open" }
      result = apply_spec(ctx, study, bad)
      expect(result.code).to eq(:INVALID_INPUT)
      expect(result.details[:errors].first).to include("path" => "study.blinding")
    end

    it "spec.define がなければ適用できない" do
      reader = builder!(study, permissions: %w[study.read])
      expect(apply_spec(web_ctx(reader), study, yaml, digest: "sha256:#{'0' * 64}").code).to eq(:PERMISSION_DENIED)
      expect(apply_spec(web_ctx(create_user!), study, yaml, digest: "sha256:#{'0' * 64}").code).to eq(:NOT_FOUND)
    end

    it "消した要素は削除の印として残し、次の改訂にも引き継ぐ" do
      apply_spec!(ctx, study, yaml)
      fewer = mutate_yaml(yaml) { |s| s["edit_checks"].pop }
      removed_key = "check:#{EdcSpec::Loader.load(yaml).first['edit_checks'].last['oid']}"
      v2 = apply_spec!(ctx, study, fewer, base: 1)
      v3 = apply_spec!(ctx, study, mutate_yaml(fewer) { _1["study"]["phase"] = "III" }, base: 2)
      [ v2, v3 ].each do |v|
        mark = read_scope(study) { SpecElement.find_by(study_id: study.id, version_id: v.id, element_key: removed_key) }
        expect(mark).to have_attributes(removed: true, content_sha256: Digest::SHA256.digest("removed:#{removed_key}"))
      end
    end

    it "origin: ai を外す変更はエラー（8.2）" do
      apply_spec!(ctx, study, yaml)
      human = mutate_yaml(yaml) { |s| s["forms"].each { |f| f.delete("origin") ; f["item_groups"].each { |g| g["items"].each { _1.delete("origin") } } } }
      plan = plan_spec(ctx, study, human, base: 1)
      expect(plan.errors.map(&:message)).to include(match(/AI 生成の要素です/))
    end
  end

  describe "公開版がある試験（移行の分類）" do
    # 公開版を基準にした改訂の保存（published_base_id）は、公開版を作れる DS-11 の段で試す
    it "公開版から移行できない変更はエラー、できる変更は分類を付ける", urs: "URS-REL-005" do
      v1 = apply_spec!(ctx, study, yaml)
      stub_published!(study, v1)
      relabel = mutate_yaml(yaml) { find_item(_1, "DM", "SEX")["help"] = { "ja" => "出生時の性別" } }
      plan = plan_spec(ctx, study, relabel, base: 1)
      expect(plan.errors).to be_empty
      expect(plan.change_rows).to eq([ { "key" => "item:DM.SEX", "op" => "change", "path" => "forms/DM/items/SEX",
                                         "summary" => "項目 DM.SEX を変更（help）", "migration" => "relabel", "breaking" => false } ])

      plan = plan_spec(ctx, study, mutate_yaml(yaml) { find_item(_1, "DM", "AGE")["unit"] = "years" }, base: 1)
      expect(plan.errors.map(&:message)).to include(match(/公開版 v1.0 からは移行できない変更です/))
      expect(plan).not_to be_applicable
    end

    it "公開前は不可の変更も適用でき、breaking を付ける" do
      apply_spec!(ctx, study, yaml)
      plan = plan_spec(ctx, study, mutate_yaml(yaml) { find_item(_1, "DM", "AGE")["unit"] = "years" }, base: 1)
      expect(plan.errors).to be_empty
      expect(plan.change_rows).to eq([ { "key" => "item:DM.AGE", "op" => "change", "path" => "forms/DM/items/AGE",
                                         "summary" => "項目 DM.AGE を変更（unit）", "breaking" => true } ])
    end
  end
end
