# frozen_string_literal: true

require "rails_helper"

# AI 生成要素のレビューの承認（DS-03 8.3）。2026-12-12 のユーザーの決定で、要素ごと（とまとめて）の承認にした
RSpec.describe StudyBuild::RecordReview do
  let!(:study) { create_study! }
  let(:dm) { builder!(study) }
  let(:lead) { reviewer!(study) }
  let(:yaml) { sample_yaml(study.oid) }
  # 例の spec に、AI 生成の印のあるチェック（体重のソフトレンジ）を足したもの
  let(:with_check) do
    mutate_yaml(yaml) do |spec|
      spec["edit_checks"] << { "oid" => "EC.VS.004", "name" => { "ja" => "体重のソフトレンジ", "en" => "Weight soft range" },
                               "category" => "range", "target" => "VS.WEIGHT", "assert" => "VS.WEIGHT >= 30 and VS.WEIGHT <= 150",
                               "message" => { "ja" => "体重が想定範囲外です。", "en" => "Weight is out of range." }, "origin" => "ai",
                               "tests" => [ { "data" => { "VS.WEIGHT" => 60.0 }, "expect" => "pass" } ] }
    end
  end

  before { apply_spec!(web_ctx(dm), study, with_check) }

  def review(who: lead, revision: 1, keys: :all, **args)
    described_class.call(web_ctx(who), study:, revision:, keys:, **args)
  end

  def pending(revision)
    read_scope(study) do
      version = StudyVersion.find_by!(study_id: study.id, kind: "draft", seq: revision)
      SpecElementReviewStatus.where(study_id: study.id, version_id: version.id, needs_review: true).pluck(:element_key).sort
    end
  end

  it "要素ごとに承認すると、その要素だけをキーとハッシュで記録し、ほかは未レビューのまま", urs: %w[URS-PRT-005 URS-AUD-001] do
    expect(pending(1)).to eq([ "check:EC.VS.004", "item:AE.AEIRR" ])
    result = review(keys: [ "item:AE.AEIRR" ], comment: "出典と照合済み")
    expect(result).to be_success
    expect(result.value).to have_attributes(result: "approved", comment: "出典と照合済み")
    items = read_scope(study) { SpecReviewItem.where(review_id: result.value.id).to_a }
    expect(items.map(&:element_key)).to eq([ "item:AE.AEIRR" ])
    expect(pending(1)).to eq([ "check:EC.VS.004" ])
    expect(audit_events(study.id).last).to have_attributes(action: "spec_review.record", target_ref: "#{study.oid}/r1")
    expect(audit_events(study.id).last.new_value).to include("result" => "approved", "elements" => [ "item:AE.AEIRR" ])
    # レビュー済みの要素はもう承認できない
    expect(review(keys: [ "item:AE.AEIRR" ]).code).to eq(:STATE_CONFLICT)
  end

  it "まとめて承認すると、未レビューの要素をすべて記録する。未レビューがなければ STATE_CONFLICT" do
    result = review
    expect(result).to be_success
    items = read_scope(study) { SpecReviewItem.where(review_id: result.value.id).pluck(:element_key).sort }
    expect(items).to eq([ "check:EC.VS.004", "item:AE.AEIRR" ])
    expect(pending(1)).to be_empty
    expect(review.code).to eq(:STATE_CONFLICT)
  end

  it "承認した内容と同じ要素は、次の改訂でもレビュー済みのまま。内容が変われば再びレビューの対象" do
    review
    apply_spec!(web_ctx(dm), study, mutate_yaml(with_check) { _1["study"]["phase"] = "III" }, base: 1)
    expect(pending(2)).to be_empty
    changed = mutate_yaml(with_check) { find_item(_1, "AE", "AEIRR")["label"]["ja"] = "注入に伴う反応" }
    apply_spec!(web_ctx(dm), study, changed, base: 2)
    expect(pending(3)).to eq([ "item:AE.AEIRR" ])
  end

  it "自分が変更した要素も承認できる（2026-12-12 のユーザーの決定）。変更した人は未レビューの変更者に残る", urs: "URS-PRT-005" do
    both = builder!(study, permissions: %w[study.read spec.define spec.review], code: "MONITOR")
    changed = mutate_yaml(with_check) { find_item(_1, "AE", "AEIRR")["label"]["ja"] = "注入に伴う反応" }
    apply_spec!(web_ctx(both), study, changed, base: 1)
    authors = read_scope(study) do
      version = StudyVersion.find_by!(study_id: study.id, kind: "draft", seq: 2)
      SpecElementReviewStatus.find_by!(study_id: study.id, version_id: version.id, element_key: "item:AE.AEIRR").unreviewed_authors
    end
    expect(authors).to include(both.id)
    expect(review(who: both, revision: 2, keys: [ "item:AE.AEIRR" ])).to be_success
    expect(pending(2)).to eq([ "check:EC.VS.004" ])
  end

  it "最新の下書きの改訂だけで承認する（古い改訂は新しい改訂で確かめる）" do
    apply_spec!(web_ctx(dm), study, mutate_yaml(with_check) { _1["study"]["phase"] = "III" }, base: 1)
    result = review(revision: 1)
    expect(result.code).to eq(:STATE_CONFLICT)
    expect(result.message).to eq(I18n.t("study_build.review.not_latest", latest: "r2"))
    expect(review(revision: 2)).to be_success
  end

  it "入力の確かめ: 未レビューでないキー・空のキー・長すぎるコメント" do
    result = review(keys: [ "item:DM.SEX" ])
    expect(result.code).to eq(:STATE_CONFLICT)
    expect(result.message).to include("item:DM.SEX")
    expect(review(keys: []).code).to eq(:INVALID_INPUT)
    expect(review(comment: "あ" * 1001).code).to eq(:INVALID_INPUT)
    expect(pending(1).size).to eq(2)
  end

  it "spec.review がなければ記録できない。画面・人以外の経路では記録できない" do
    expect(review(who: dm).code).to eq(:PERMISSION_DENIED)
    result = described_class.call(mcp_ctx(lead), study:, revision: 1, keys: :all)
    expect(result.code).to eq(:INVALID_INPUT)
    expect(review(revision: 9).code).to eq(:NOT_FOUND)
  end
end
