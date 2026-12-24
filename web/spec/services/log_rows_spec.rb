# frozen_string_literal: true

require "rails_helper"

# 行ごとの入力完了（DS-05 決定 12。2026-12-15 のユーザーの決定）: log の Visit のフォームは、行（1 事象）ごとに一時保存・入力完了・取り消しを行い、
# フォームの入力完了は DB が行から決める（削除していない行が 1 つ以上あり、すべて入力完了）。システムクエリは入力完了の行にだけ出す
RSpec.describe "行ごとの入力完了（DS-05 決定 12）" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site_a) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site_a.site_id) }
  let(:ctx) { web_ctx(crc) }
  let(:subj) { register!(ctx, study, site_a) }
  let(:log) { log_event(study, subj) }

  def events(action) = audit_events(study.id).select { _1.action == action }
  def ae(term, **extra) = { "AETERM" => v(term), "AESTDAT" => v("2026-11-20"), "AEONGO" => v("Y"), "AETOXGR" => v("1"),
                            "AESER" => v("N"), "AEREL" => v("RELATED") }.merge(extra)
  def ae_rows = read_scope(study) { ItemGroupRow.where(study_id: study.id, group_oid: "AE_MAIN").order(:row_no).to_a }
  def row_status = ae_rows.to_h { [ _1.row_no, _1.entry_status ] }
  def save_row(row, values, **) = save_form(ctx, study, log, "AE", { "AE_MAIN" => [ row.merge("values" => values) ] },
                                            row: row.except("values").merge("group" => "AE_MAIN"), **)
  def save_row!(row, values, **)
    result = save_row(row, values, **)
    raise "保存できません: #{result.code} #{result.message} #{result.details}" unless result.success?

    result.value
  end

  it "行ごとに保存と入力完了。フォームは削除していないすべての行が入力完了のときだけ入力完了（DB が決めて監査証跡に残す）",
     urs: %w[URS-DAT-002 URS-AUD-001] do
    expect(save_row!({ "key" => "n1" }, ae("頭痛"))[:row_no]).to eq(1)
    expect(row_status).to eq(1 => "in_progress")
    expect(form_instance(study, log, "AE")).to have_attributes(entry_status: "in_progress")

    # 行 1 を入力完了 → フォームも入力完了（by_rows・発生源 system）
    save_row!({ "row_no" => 1 }, {}, complete: true)
    expect(row_status).to eq(1 => "complete")
    expect(ae_rows.first).to have_attributes(completed_by: crc.id)
    expect(events("item_group_row.complete").map(&:row_no)).to eq([ 1 ])
    fi = form_instance(study, log, "AE")
    expect(fi).to have_attributes(entry_status: "complete", completed_by: crc.id)
    expect(events("form_instance.complete").last).to have_attributes(origin: "system")
    expect(events("form_instance.complete").last.new_value).to include("by_rows" => true)

    # 2 つめの事象を足すと、フォームは入力中に戻る。行 1 は入力完了のまま
    expect(save_row!({ "key" => "n1" }, ae("発熱"))[:row_no]).to eq(2)
    expect(row_status).to eq(1 => "complete", 2 => "in_progress")
    expect(form_instance(study, log, "AE")).to have_attributes(entry_status: "in_progress")
    expect(events("form_instance.reopen").last.new_value).to include("by_rows" => true)

    # 理由の要否は行で決める（DS-05 決定 13）: フォームを入力完了にしたことがあっても、入力完了にしていない行 2 は理由なしで直せ、
    # 入力完了にした行 1 は理由が要る
    save_row!({ "row_no" => 2 }, { "AETERM" => v("高熱") })
    expect(save_row({ "row_no" => 1 }, { "AETOXGR" => v("2") }).details[:errors]).to include("AE_MAIN.1.AETOXGR:reason")

    # 入力完了の行を直しても（必須が空にならなければ）入力完了のまま
    save_row!({ "row_no" => 1 }, { "AETOXGR" => v("2", reason: "転記の誤り") })
    expect(row_status).to eq(1 => "complete", 2 => "in_progress")

    # 入力中の行を削除すると、残る行がすべて入力完了なのでフォームは入力完了
    save_form!(ctx, study, log, "AE", {}, removals: [ { "group" => "AE_MAIN", "row_no" => 2, "reason" => "重複して登録" } ])
    expect(form_instance(study, log, "AE")).to have_attributes(entry_status: "complete")
  end

  it "行の保存はその行だけ。ほかの行・行の削除を混ぜない。値のない新しい行は保存しない。必須の不足はその行だけ", urs: %w[URS-DAT-002] do
    save_row!({ "key" => "n1" }, ae("頭痛"))
    mixed = save_form(ctx, study, log, "AE", { "AE_MAIN" => [ { "row_no" => 1, "values" => {} }, { "key" => "n2", "values" => ae("発熱") } ] },
                      row: { "group" => "AE_MAIN", "row_no" => 1 })
    expect(mixed.details[:errors]).to eq("form" => I18n.t("data_capture.errors.row_mode"))
    with_removal = save_form(ctx, study, log, "AE", {}, row: { "group" => "AE_MAIN", "row_no" => 1 },
                                                        removals: [ { "group" => "AE_MAIN", "row_no" => 1, "reason" => "重複" } ])
    expect(with_removal.details[:errors]).to eq("form" => I18n.t("data_capture.errors.row_mode"))
    expect(save_row({ "key" => "n2" }, { "AETERM" => v("") }).details[:errors]).to eq("form" => I18n.t("data_capture.errors.row_empty"))

    missing = save_row({ "key" => "n2" }, { "AETERM" => v("発熱") }, complete: true)
    expect(missing.code).to eq(:INVALID_INPUT)
    expect(missing.details[:errors].keys).to all(start_with("AE_MAIN.n2."))
    expect(missing.details[:errors].keys).to include("AE_MAIN.n2.AESTDAT")
    expect(row_status).to eq(1 => "in_progress")

    # 行ごとにしないフォーム（Visit のフォーム）には row を使えない
    scr = open_event!(ctx, study, subj, "SCR")
    vs = save_form(ctx, study, scr, "VS", { "VS_MAIN" => [ { "row_no" => 1, "values" => { "SYSBP" => v("120") } } ] },
                   row: { "group" => "VS_MAIN", "row_no" => 1 })
    expect(vs.details[:errors]).to eq("form" => I18n.t("data_capture.errors.row_mode"))
  end

  it "入力完了の行の必須を空にするときは確かめて、その行だけ入力中に戻す。取り消しは行ごとで理由が要る", urs: %w[URS-DAT-002] do
    save_row!({ "key" => "n1" }, ae("頭痛"), complete: true)
    save_row!({ "key" => "n1" }, ae("発熱"), complete: true)
    conflict = save_row({ "row_no" => 2 }, { "AETOXGR" => v("", reason: "確認中") })
    expect(conflict.code).to eq(:STATE_CONFLICT)
    expect(conflict.details).to include(confirm_reopen: true, missing: %w[AE_MAIN.2.AETOXGR])
    # 結果の値は、この保存で入力完了にしていないことと、行の後の状態（入力中に戻った）を返す（画面の知らせを選ぶ。DS-05 6.4）
    expect(save_row!({ "row_no" => 2 }, { "AETOXGR" => v("", reason: "確認中") }, complete: true, confirm_reopen: true))
      .to include(completed_now: false, row_status: "in_progress")
    expect(row_status).to eq(1 => "complete", 2 => "in_progress")
    expect(events("item_group_row.reopen").last).to have_attributes(row_no: 2, reason: I18n.t("data_capture.auto_reopen_reason"))

    fi = form_instance(study, log, "AE")
    reopen = ->(**args) { DataCapture::ReopenForm.call(ctx, study:, form_instance: fi, lock_version: fi.lock_version, **args) }
    expect(reopen.(reason: "SDV で誤りを確認").message).to eq(I18n.t("data_capture.errors.row_mode")) # フォームの単位では取り消せない
    expect(reopen.(reason: "", row: { "group" => "AE_MAIN", "row_no" => 1 }).code).to eq(:REASON_REQUIRED)
    expect(reopen.(reason: "SDV で誤りを確認", row: { "group" => "AE_MAIN", "row_no" => 2 }).message)
      .to eq(I18n.t("data_capture.errors.row_not_complete"))
    expect(reopen.(reason: "SDV で誤りを確認", row: { "group" => "AE_MAIN", "row_no" => 1 })).to be_success
    expect(row_status).to eq(1 => "in_progress", 2 => "in_progress")
    expect(events("item_group_row.reopen").last).to have_attributes(row_no: 1, reason: "SDV で誤りを確認")
    expect(reopen.(reason: "もう一度", row: { "group" => "AE_MAIN", "row_no" => 1 }).code).to eq(:STALE_OBJECT)
  end

  it "row なしの入力完了はすべての行（テストデータ）。行がなければ入力完了にできない", urs: %w[URS-DAT-002] do
    bad = save_form(ctx, study, log, "AE", {}, complete: true)
    expect(bad.details[:errors]).to eq("form" => I18n.t("data_capture.errors.no_rows"))
    save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae("頭痛") }, { "key" => "n2", "values" => ae("発熱") } ] },
               complete: true)
    expect(row_status).to eq(1 => "complete", 2 => "complete")
    expect(form_instance(study, log, "AE")).to have_attributes(entry_status: "complete")
  end

  it "チェックに合わない値は、入力完了の行のときだけシステムクエリになる（入力中の行は画面の警告だけ）", urs: %w[URS-DAT-002 URS-QRY-001] do
    late = ->(term) { ae(term, "AEONGO" => v("N"), "AEENDAT" => v("2026-11-10")) } # 終了日が開始日より前（EC.AE.001）
    save_row!({ "key" => "n1" }, late.("頭痛"))
    save_row!({ "key" => "n1" }, late.("発熱"))
    fi = form_instance(study, log, "AE")
    queries = -> { read_scope(study) { Query.where(study_id: study.id, form_instance_id: fi.id).pluck(:row_no) } }
    expect(queries.call).to eq([])

    expect(save_row!({ "row_no" => 2 }, {}, complete: true)[:checks].issued).to eq(1)
    expect(queries.call).to eq([ 2 ])
    expect(row_status).to eq(1 => "in_progress", 2 => "complete")
  end
end
