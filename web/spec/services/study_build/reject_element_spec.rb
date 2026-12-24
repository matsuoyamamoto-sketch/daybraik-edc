# frozen_string_literal: true

require "rails_helper"

# レビューの差し戻し（DS-03 決定 13。2026-12-12 のユーザーの決定）: 差し戻すと、その要素を「前」の内容に戻した改訂を作り、
# 差し戻した内容はレビュー済み（差し戻し）になる。追加は消え、変更は前の内容に、削除は前の位置に戻る
RSpec.describe StudyBuild::RejectElement do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:lead) { reviewer!(study) }
  let(:yaml) { sample_yaml(study.oid) }

  let(:weight_check) do
    { "oid" => "EC.VS.004", "name" => { "ja" => "体重のソフトレンジ", "en" => "Weight soft range" }, "category" => "range",
      "target" => "VS.WEIGHT", "assert" => "VS.WEIGHT >= 30 and VS.WEIGHT <= 150",
      "message" => { "ja" => "体重が想定範囲外です。", "en" => "Weight is out of range." },
      "tests" => [ { "data" => { "VS.WEIGHT" => 60.0 }, "expect" => "pass" } ] }
  end
  let(:bmi) { { "oid" => "BMI", "label" => { "ja" => "BMI", "en" => "BMI" }, "data_type" => "float", "significant_digits" => 1 } }

  # r1 は画面で人が作る（例の spec の AEIRR だけが AI 生成の印）。AEIRR は承認しておく
  before do
    apply_spec!(web_ctx(dm), study, yaml)
    expect(StudyBuild::RecordReview.call(web_ctx(lead), study:, revision: 1, keys: :all)).to be_success
  end

  # Claude Code の MCP の適用と同じ経路（AI 支援）で次の改訂を作る
  def mcp_apply!(base:, &)
    mcp_apply_spec!(dm, study, mutate_yaml(yaml, &), base:)
  end

  def reject(key, who: lead, revision: 2, reason: "プロトコルにない（不要）")
    described_class.call(web_ctx(who), study:, revision:, key:, reason:)
  end

  def find_version(seq) = StudyVersion.find_by!(study_id: study.id, kind: "draft", seq:)
  def version(seq) = read_scope(study) { find_version(seq) }

  def status(seq, key)
    read_scope(study) { SpecElementReviewStatus.find_by(study_id: study.id, version_id: find_version(seq).id, element_key: key) }
  end

  def pending(seq)
    read_scope(study) do
      SpecElementReviewStatus.where(study_id: study.id, version_id: find_version(seq).id, needs_review: true).pluck(:element_key).sort
    end
  end

  def checks(seq) = version(seq).spec_json["edit_checks"].map { _1["oid"] }

  it "AI が足したチェックを差し戻すと、チェックのない改訂を作る。差し戻しの記録・監査が残り、次の改訂に未レビューはない", urs: "URS-PRT-005" do
    mcp_apply!(base: 1) { _1["edit_checks"] << weight_check }
    expect(pending(2)).to eq([ "check:EC.VS.004" ])

    result = reject("check:EC.VS.004")
    expect(result).to be_success
    expect(result.value).to have_attributes(seq: 3, kind: "draft", based_on_id: version(2).id, channel: "web")
    expect(result.value.change_reason).to include("EC.VS.004").and include("プロトコルにない（不要）")
    expect(checks(3)).not_to include("EC.VS.004")
    expect(checks(3)).to eq(checks(1))
    expect(pending(3)).to be_empty

    review = read_scope(study) { SpecReview.where(study_id: study.id, result: "rejected").sole }
    expect(review).to have_attributes(version_id: version(2).id, comment: "プロトコルにない（不要）", reviewer_id: lead.id)
    expect(read_scope(study) { SpecReviewItem.where(review_id: review.id).pluck(:element_key) }).to eq([ "check:EC.VS.004" ])
    actions = audit_events(study.id).last(2)
    expect(actions.map(&:action)).to eq(%w[spec_review.record spec_version.create])
    expect(actions.first.new_value).to include("result" => "rejected", "elements" => [ "check:EC.VS.004" ], "reverted_revision" => 3)
    expect(actions.last.new_value).to include("revision" => 3, "rejected_review_id" => review.id)
  end

  it "AI が変えた人の項目を差し戻すと、人が作った内容に戻り、AI 支援ではなくなる" do
    mcp_apply!(base: 1) { find_item(_1, "DM", "AGE")["derivation"] = "age(DM.BRTHDAT, IC.DSSTDAT) + 1" }
    expect(status(2, "item:DM.AGE")).to have_attributes(ai_assisted: true, needs_review: true)

    expect(reject("item:DM.AGE")).to be_success
    age = find_item(version(3).spec_json, "DM", "AGE")
    expect(age["derivation"]).to eq("age(DM.BRTHDAT, IC.DSSTDAT)")
    expect(find_item(version(3).spec_json, "DM", "AGE")).to eq(find_item(version(1).spec_json, "DM", "AGE"))
    expect(status(3, "item:DM.AGE")).to have_attributes(ai_assisted: false, needs_review: false)
    expect(status(3, "form:DM")).to have_attributes(ai_assisted: false)
  end

  it "AI が消したチェックを差し戻すと、前の位置に戻る" do
    mcp_apply!(base: 1) { |spec| spec["edit_checks"].reject! { _1["oid"] == "EC.VS.002" } }
    expect(status(2, "check:EC.VS.002")).to have_attributes(removed: true, needs_review: true)

    expect(reject("check:EC.VS.002")).to be_success
    expect(checks(3)).to eq(checks(1))
    expect(status(3, "check:EC.VS.002")).to have_attributes(removed: false, ai_assisted: false)
  end

  it "フォームを差し戻すと、そのフォームで AI が足した未レビューの項目もいっしょに戻す" do
    mcp_apply!(base: 1) { |spec| spec["forms"].find { _1["oid"] == "VS" }["item_groups"].first["items"] << bmi }
    expect(pending(2)).to eq([ "form:VS", "item:VS.BMI" ])

    expect(reject("form:VS")).to be_success
    expect(version(3).spec_json["forms"].find { _1["oid"] == "VS" }).to eq(version(1).spec_json["forms"].find { _1["oid"] == "VS" })
    expect(pending(3)).to be_empty
    items = read_scope(study) { SpecReviewItem.joins("JOIN spec_reviews r ON r.id = spec_review_items.review_id AND r.result = 'rejected'").pluck(:element_key).sort }
    expect(items).to eq([ "form:VS", "item:VS.BMI" ])
  end

  it "戻すと検査に通らないとき（戻す項目を未レビューのチェックが使う）は、何も記録せずに問題を示す" do
    mcp_apply!(base: 1) do |spec|
      spec["forms"].find { _1["oid"] == "VS" }["item_groups"].first["items"] << bmi
      spec["edit_checks"] << weight_check.merge("oid" => "EC.VS.005", "target" => "VS.BMI", "assert" => "VS.BMI >= 10",
                                                "tests" => [ { "data" => { "VS.BMI" => 22.0 }, "expect" => "pass" } ])
    end
    result = reject("item:VS.BMI")
    expect(result.code).to eq(:INVALID_INPUT)
    expect(result.message).to include("EC.VS.005").or include("VS.BMI")
    expect(read_scope(study) { StudyVersion.where(study_id: study.id).count }).to eq(2)
    expect(read_scope(study) { SpecReview.where(study_id: study.id, result: "rejected").count }).to eq(0)

    # いっしょに戻す要素（チェック）を先に差し戻せば、項目も差し戻せる
    expect(reject("check:EC.VS.005")).to be_success
    expect(reject("item:VS.BMI", revision: 3)).to be_success
    expect(pending(4)).to be_empty
  end

  it "差し戻さなかった要素は次の改訂でも未レビューのまま。そこで承認できる" do
    mcp_apply!(base: 1) do |spec|
      spec["edit_checks"] << weight_check
      find_item(spec, "DM", "AGE")["derivation"] = "age(DM.BRTHDAT, IC.DSSTDAT) + 1"
    end
    expect(reject("check:EC.VS.004")).to be_success
    expect(pending(3)).to eq([ "item:DM.AGE" ])
    expect(StudyBuild::RecordReview.call(web_ctx(lead), study:, revision: 3, keys: [ "item:DM.AGE" ])).to be_success
    expect(pending(3)).to be_empty
  end

  it "入力・状態の確かめ: 最新の改訂だけ、未レビューの要素だけ、理由は 5 文字以上、spec.review、画面・人だけ" do
    mcp_apply!(base: 1) { _1["edit_checks"] << weight_check }
    short = reject("check:EC.VS.004", reason: "不要") # DB の検査制約より前に、読める文で断る
    expect([ short.code, short.message ]).to eq([ :INVALID_INPUT, I18n.t("study_build.reject.reason_length", min: 5, max: 1000) ])
    expect(reject("check:EC.VS.001").code).to eq(:STATE_CONFLICT) # 人が作った要素
    expect(reject("check:EC.VS.004", who: dm).code).to eq(:PERMISSION_DENIED)
    expect(described_class.call(mcp_ctx(lead), study:, revision: 2, key: "check:EC.VS.004", reason: "プロトコルにない").code)
      .to eq(:INVALID_INPUT)
    expect(reject("bad key").code).to eq(:NOT_FOUND)
    expect(reject("check:EC.VS.004")).to be_success
    result = reject("check:EC.VS.004") # 古い改訂
    expect(result.code).to eq(:STATE_CONFLICT)
    expect(result.message).to eq(I18n.t("study_build.review.not_latest", latest: "r3"))
  end
end
