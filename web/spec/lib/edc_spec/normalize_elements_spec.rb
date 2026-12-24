# frozen_string_literal: true

require "rails_helper"

# 正規化（DS-03 4.3）と要素・ハッシュ（5 章）
RSpec.describe "spec の正規化と要素" do
  let(:schema) { StudyBuild::Engine.schema }
  let(:spec) do
    EdcSpec::Loader.load(<<~YAML).first
      spec_version: "0.1"
      study:
        oid: EX-001
        name: {ja: 架空試験}
        protocol: {number: EX-001, version: "1.0"}
        regulatory_category: gcp
        blinding: open
        languages: [ja]
        signatures: {}
      codelists:
        - oid: CL.NY
          name: {ja: はい/いいえ}
          data_type: text
          items: [{code: Y, decode: {ja: はい}}, {code: N, decode: {ja: いいえ}}]
      events:
        - {oid: SCR, name: {ja: スクリーニング}, type: scheduled, forms: [DM]}
      forms:
        - oid: DM
          name: {ja: 患者背景}
          origin: ai
          item_groups:
            - oid: DM_G
              items:
                - {oid: BRTHDAT, label: {ja: 生年月日}, data_type: date}
                - {oid: INITIAL, label: {ja: イニシャル}, data_type: text, identifiable: true, origin: human}
                - {oid: COMM, label: {ja: コメント}, data_type: text}
                - {oid: SMOKE, label: {ja: 喫煙}, data_type: text, codelist: CL.NY, ai_exposure: mask}
    YAML
  end
  let(:json) { EdcSpec::Normalize.call(spec, schema) }
  let(:items) { json["forms"][0]["item_groups"][0]["items"].index_by { _1["oid"] } }

  describe "正規化" do
    it "書かれているオブジェクトの中だけ、スキーマの既定値を補う" do
      expect(items["COMM"]).to include("required" => false, "control" => "auto", "identifiable" => false, "sdv" => false)
      expect(json["study"]["signatures"]).to eq("level" => "subject")   # 書かれた signatures の中は補う
      expect(json["study"]).not_to have_key("sdv")                      # 書かれていない sdv は作らない
      expect(json["events"][0]).to include("repeating" => false)
      expect(json["events"][0]).not_to have_key("window")
    end

    it "項目の origin はフォームの値を継承する（項目に書いたものはそのまま）" do
      expect(items["BRTHDAT"]["origin"]).to eq("ai")
      expect(items["INITIAL"]["origin"]).to eq("human")
    end

    it "ai_exposure の既定: 日付は relative_date、identifiable は mask、自由記載は redact、ほかは書いた値か pass" do
      expect(items.transform_values { _1["ai_exposure"] })
        .to eq("BRTHDAT" => "relative_date", "INITIAL" => "mask", "COMM" => "redact", "SMOKE" => "mask")
    end

    it "元の spec は変えない" do
      json
      expect(spec["forms"][0]["item_groups"][0]["items"][2]).not_to have_key("required")
    end
  end

  describe "要素" do
    let(:elements) { EdcSpec::Elements.split(json) }
    let(:by_key) { elements.index_by(&:key) }

    it "spec を要素に分け、キーと位置を付ける" do
      expect(elements.map(&:key)).to eq(%w[study codelist:CL.NY event:SCR form:DM item:DM.BRTHDAT item:DM.INITIAL item:DM.COMM item:DM.SMOKE])
      expect(by_key["item:DM.SMOKE"].path).to eq("forms/DM/items/SMOKE")
      expect(elements.map(&:key)).to all(match(EdcSpec::Elements::KEY_FORMAT))
    end

    it "フォームは項目の中身を含まず、項目の並び（OID の列）を持つ。項目は属する項目グループを持つ" do
      expect(by_key["form:DM"].content["item_groups"]).to eq([ { "oid" => "DM_G", "items" => %w[BRTHDAT INITIAL COMM SMOKE],
                                                                 "repeating" => false, "layout" => "vertical", "sample_rows" => 3 } ])
      expect(by_key["item:DM.COMM"].content["item_group"]).to eq("DM_G")
    end

    it "origin を申告として持つのはフォーム・項目・チェックだけ" do
      expect(by_key["form:DM"].declared_origin).to eq("ai")
      expect(by_key["item:DM.INITIAL"].declared_origin).to eq("human")
      expect(by_key["codelist:CL.NY"].declared_origin).to be_nil
    end

    it "ハッシュは要素の JCS の SHA-256（固定のテストベクトル）" do
      expected = '{"ai_exposure":"redact","control":"auto","data_type":"text","identifiable":false,"item_group":"DM_G",' \
                 '"label":{"ja":"コメント"},"not_submitted":false,"oid":"COMM","origin":"ai","required":false,"sdv":false}'
      expect(EdcSpec::Jcs.dump(by_key["item:DM.COMM"].content)).to eq(expected)
      expect(by_key["item:DM.COMM"].sha256_hex).to eq(Digest::SHA256.hexdigest(expected))
    end

    it "削除の印のハッシュは SHA-256(\"removed:\" + キー)" do
      mark = EdcSpec::Elements.removed("item:DM.COMM", "item", "forms/DM/items/COMM")
      expect(mark.removed).to be(true)
      expect(mark.sha256_hex).to eq(Digest::SHA256.hexdigest("removed:item:DM.COMM"))
    end

    it "フォーム OID に _ を含むキーも DB の形に合う" do
      expect("item:AE_X.AETERM").to match(EdcSpec::Elements::KEY_FORMAT)
      expect("check:#{'A' * 41}").not_to match(EdcSpec::Elements::KEY_FORMAT)
    end
  end
end
