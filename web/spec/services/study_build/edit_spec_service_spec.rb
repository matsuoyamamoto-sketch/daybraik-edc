# frozen_string_literal: true

require "rails_helper"

# 画面編集（DS-03 決定 3・10、11.1。2026-12-12 のユーザーの選択）: 直した spec を取り込みと同じ plan で検査し、確かめた digest と
# 同じなら下書きの新しい改訂を作る。最新の改訂だけ、spec.define、画面・人だけ
RSpec.describe StudyBuild::EditSpec do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:lead) { reviewer!(study) }
  let(:yaml) { sample_yaml(study.oid) }
  let(:label_edit) { { "item:VS.WEIGHT" => { "label" => { "ja" => "体重（kg）", "en" => "Body weight" }, "range" => { "min" => 25, "max" => 200 } } } }

  before { apply_spec!(web_ctx(dm), study, yaml) }

  def preview(edits, who: dm, revision: 1) = described_class.plan(web_ctx(who), study:, revision:, edits:)

  def apply(edits, who: dm, revision: 1, reason: "体重のラベルと範囲を直す", digest: nil)
    digest ||= preview(edits, who:, revision:).value&.digest
    described_class.call(web_ctx(who), study:, revision:, edits:, change_reason: reason, digest:)
  end

  def find_version(seq) = StudyVersion.find_by!(study_id: study.id, kind: "draft", seq:)
  def version(seq) = read_scope(study) { find_version(seq) }
  def status(seq, key)
    read_scope(study) { SpecElementReviewStatus.find_by(study_id: study.id, version_id: find_version(seq).id, element_key: key) }
  end

  it "確かめ（何も書かない）と適用: 直した項目だけが変わった改訂を作り、経路は画面、監査証跡に直した要素を残す", urs: "URS-CRF-008" do
    p = preview(label_edit)
    expect(p).to be_success
    expect(p.value.plan.changes.map { [ _1.key, _1.op ] }).to eq([ [ "item:VS.WEIGHT", "change" ] ])
    expect(p.value.plan).to be_applicable
    expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(1)

    result = apply(label_edit)
    expect(result).to be_success
    expect(result.value).to have_attributes(seq: 2, based_on_id: version(1).id, channel: "web", change_reason: "体重のラベルと範囲を直す")
    weight = find_item(result.value.spec_json, "VS", "WEIGHT")
    expect(weight).to include("label" => { "ja" => "体重（kg）", "en" => "Body weight" }, "range" => { "min" => 25, "max" => 200 })
    expect(result.value.spec_yaml).to include("体重（kg）")
    expect(status(2, "item:VS.WEIGHT")).to have_attributes(ai_assisted: false, needs_review: false)
    audit = read_scope(study) { AuditEvent.where(study_id: study.id, action: "spec_version.create").order(:seq).last }
    expect(audit.new_value).to include("revision" => 2, "screen_edit" => [ "item:VS.WEIGHT" ])
  end

  it "Visit のフォームの並びを画面で変えると、その並びの改訂を作り、症例の画面の順（Definition#event_forms）が変わる（2026-12-18）",
     urs: "URS-CRF-008" do
    edits = { "event:SCR" => { "forms" => %w[IC IE DM VS ECOG] } }
    p = preview(edits)
    expect(p.value.plan.changes.map { [ _1.key, _1.op ] }).to eq([ [ "event:SCR", "change" ] ])
    expect(p.value.plan).to be_applicable
    result = apply(edits, reason: "スクリーニングのフォームを入力する順に並べる")
    expect(result).to be_success
    expect(DataCapture::Definition.new(result.value.spec_json).event_forms("SCR").map(&:first)).to eq(%w[IC IE DM VS ECOG])
    expect(DataCapture::Definition.new(version(1).spec_json).event_forms("SCR").map(&:first)).to eq(%w[IC DM IE VS ECOG])
    expect(result.value.spec_yaml).to match(/forms:\n\s*- IC\n\s*- IE\n\s*- DM/)

    expect(preview({ "event:SCR" => { "forms" => %w[IC IE DM VS] } }, revision: 2)).to have_attributes(code: :INVALID_INPUT)
  end

  it "未レビューの AI の要素を画面で直しても AI 支援のまま（8.1 の ③）。人の要素は人のまま" do
    expect(status(1, "item:AE.AEIRR")).to have_attributes(ai_assisted: true, needs_review: true)
    edits = { "item:AE.AEIRR" => { "label" => { "ja" => "irAE（免疫関連）" } }, "check:EC.VS.001" => { "active" => false } }
    expect(apply(edits, reason: "irAE のラベルとチェックを直す")).to be_success
    expect(status(2, "item:AE.AEIRR")).to have_attributes(ai_assisted: true, needs_review: true)
    expect(status(2, "check:EC.VS.001")).to have_attributes(ai_assisted: false, needs_review: false)
    expect(version(2).spec_json["edit_checks"].find { _1["oid"] == "EC.VS.001" }["active"]).to be(false)
  end

  it "検査のエラーがあれば適用しない。変更がなければ適用しない。最小が最大より大きい範囲は直す計算が断る" do
    # 画面編集の範囲で lint のエラーになる直しはふつうないため、plan にエラーを足して確かめる
    allow(StudyBuild::PlanSpec).to receive(:build).and_wrap_original { |m, *a, **k| m.call(*a, **k).tap { _1.error("forms/VS", "テストのエラー") } }
    p = preview(label_edit)
    expect(p).to be_success
    expect(p.value.plan).not_to be_applicable
    result = apply(label_edit)
    expect([ result.code, result.details[:errors].map { _1["message"] } ]).to eq([ :INVALID_INPUT, [ "テストのエラー" ] ])
    allow(StudyBuild::PlanSpec).to receive(:build).and_call_original

    bad = preview({ "item:VS.WEIGHT" => { "range" => { "min" => 300, "max" => 20 } } })
    expect([ bad.code, bad.message ]).to eq([ :INVALID_INPUT, I18n.t("study_build.edit.errors.range_order", key: "item:VS.WEIGHT") ])

    same = { "item:VS.WEIGHT" => { "label" => { "ja" => "体重", "en" => "Weight" } } }
    result = apply(same)
    expect([ result.code, result.message ]).to eq([ :INVALID_INPUT, I18n.t("study_build.edit.no_change") ])
    expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(1)
  end

  it "確かめた後に別の改訂ができたら適用しない（古い基準・digest の違い）。最新でない改訂では確かめも適用もしない" do
    digest = preview(label_edit).value.digest
    apply_spec!(web_ctx(dm), study, mutate_yaml(yaml) { find_item(_1, "VS", "PULSE")["label"] = { "ja" => "脈拍", "en" => "Pulse" } }, base: 1,
                reason: "脈拍のラベル")
    stale = apply(label_edit, digest:)
    expect(stale.code).to eq(:STATE_CONFLICT)
    expect(stale.message).to eq(I18n.t("study_build.edit.not_latest", latest: "r2"))
    expect(preview(label_edit).code).to eq(:STATE_CONFLICT)

    expect(apply(label_edit, revision: 2, digest: "sha256:0").code).to eq(:STALE_OBJECT)
    expect(apply(label_edit, revision: 2)).to be_success
  end

  it "入力の確かめ: spec.define・画面・人だけ、変更理由 5 文字以上、範囲の外の属性" do
    expect(preview(label_edit, who: lead).code).to eq(:PERMISSION_DENIED)
    expect(apply(label_edit, who: lead, digest: "x").code).to eq(:PERMISSION_DENIED)
    expect(described_class.call(mcp_ctx(dm), study:, revision: 1, edits: label_edit, change_reason: "MCP から直す", digest: "x").code)
      .to eq(:INVALID_INPUT)
    expect(apply(label_edit, reason: "").code).to eq(:REASON_REQUIRED)
    short = apply(label_edit, reason: "直す")
    expect([ short.code, short.message ]).to eq([ :INVALID_INPUT, I18n.t("study_build.plan.reason_length") ])
    outside = preview({ "item:VS.WEIGHT" => { "derivation" => "VS.SYSBP" } })
    expect([ outside.code, outside.message ]).to eq([ :INVALID_INPUT, I18n.t("study_build.edit.errors.unknown_attr", key: "item:VS.WEIGHT", attr: "derivation") ])
  end
end
