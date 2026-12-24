# frozen_string_literal: true

require "rails_helper"

# 差分と移行の分類（DS-03 6 章）。6.2 の表の行を 1 つずつ確かめる
RSpec.describe EdcSpec::Diff do
  def classify(kind, old, new) = described_class.classify(kind, "change", old, new)
  def migration(kind, old, new) = classify(kind, old, new).first
  def notes(kind, old, new) = classify(kind, old, new)[1]


  let(:item) do
    { "oid" => "AETERM", "label" => { "ja" => "有害事象名" }, "data_type" => "text", "length" => 200, "required" => true,
      "control" => "auto", "identifiable" => false, "ai_exposure" => "redact", "not_submitted" => false, "sdv" => false,
      "item_group" => "AE_G", "source" => { "section" => "8.1" }, "origin" => "ai" }
  end
  let(:form) do
    { "oid" => "AE", "name" => { "ja" => "有害事象" }, "domains" => [ "AE" ], "sdv" => false,
      "item_groups" => [ { "oid" => "AE_G", "label" => { "ja" => "事象" }, "repeating" => true, "layout" => "table", "items" => %w[AETERM AESTDAT] } ] }
  end
  let(:event) do
    { "oid" => "W4", "name" => { "ja" => "4 週" }, "type" => "scheduled", "repeating" => false, "visitnum" => 4,
      "window" => { "anchor" => "SYS.RANDDT", "target_day" => 28, "minus" => 3, "plus" => 3 }, "forms" => %w[VS LB] }
  end
  let(:codelist) do
    { "oid" => "CL.NY", "name" => { "ja" => "はい/いいえ" }, "data_type" => "text",
      "items" => [ { "code" => "Y", "decode" => { "ja" => "はい" } }, { "code" => "N", "decode" => { "ja" => "いいえ" } } ] }
  end
  let(:check) { { "oid" => "EC.AE.001", "target" => "AE.AESTDAT", "assert" => "AE.AESTDAT <= SYS.TODAY", "active" => true } }
  let(:study) do
    { "oid" => "EX-001", "name" => { "ja" => "架空" }, "phase" => "II", "protocol" => { "number" => "EX", "version" => "1.0" },
      "regulatory_category" => "gcp", "blinding" => "double_blind", "languages" => [ "ja" ], "retention_years" => 15,
      "ai" => { "enabled" => true }, "signatures" => { "level" => "subject" }, "sdv" => { "full_first_subjects" => 3 } }
  end
  let(:role) { { "code" => "CRC", "name" => { "ja" => "CRC" }, "permissions" => %w[study.read data.entry], "blinded" => true, "site_scoped" => true } }
  let(:retired) { { "protocol_version" => "2.0", "reason" => "改訂で削除" } }

  def with(h, **changes) = h.merge(changes.transform_keys(&:to_s))

  describe "項目" do
    it "label・help・英訳・control・cdash・sdtm・not_submitted・source は relabel" do
      expect(migration("item", item, with(item, label: { "ja" => "有害事象名", "en" => "AE term" }))).to eq("relabel")
      expect(migration("item", item, with(item, help: { "ja" => "診断名で" }))).to eq("relabel")
      expect(migration("item", item, with(item, control: "textarea"))).to eq("relabel")
      expect(migration("item", item, with(item, cdash: "AETERM"))).to eq("relabel")
      expect(migration("item", item, with(item, sdtm: { "domain" => "AE", "variable" => "AETERM" }))).to eq("relabel")
      expect(migration("item", item, with(item, not_submitted: true))).to eq("relabel")
      expect(migration("item", item, with(item, source: { "section" => "8.2" }))).to eq("relabel")
    end

    it "identifiable・ai_exposure は relabel で、AI に渡す値が変わる注意" do
      expect(classify("item", item, with(item, identifiable: true)).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_AI ] ])
      expect(classify("item", item, with(item, ai_exposure: "pass")).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_AI ] ])
    end

    it "カットオフの基準の日付・終了の日付は relabel で、出力のカットオフが変わる注意（DS-12 決定 24。DB の値は変わらない）" do
      expect(classify("item", item, with(item, cutoff_date: true)).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_CUTOFF ] ])
      expect(classify("item", item, with(item, cutoff_end: { "set" => { "AEONGO" => "Y" } })).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_CUTOFF ] ])
    end

    it "range・required・length・significant_digits・allow_unknown は constraint" do
      expect(migration("item", item, with(item, range: { "min" => 0 }))).to eq("constraint")
      expect(migration("item", item, with(item, allow_unknown: "month_day"))).to eq("constraint") # 保存済みの値は変わらない
      expect(migration("item", item, with(item, required: false))).to eq("constraint")
      expect(migration("item", item, with(item, length: 100))).to eq("constraint")
      expect(migration("item", item, with(item, significant_digits: 1))).to eq("constraint")
    end

    it "show_if・derivation は recheck" do
      expect(migration("item", item, with(item, show_if: "AE.AEYN == 'Y'"))).to eq("recheck")
      expect(migration("item", item, with(item, derivation: "1"))).to eq("recheck")
    end

    it "data_type・codelist・unit・項目グループの移動は不可" do
      expect(migration("item", item, with(item, data_type: "integer"))).to eq("not_allowed")
      expect(migration("item", item, with(item, codelist: "CL.OTHER"))).to eq("not_allowed")
      expect(migration("item", item, with(item, unit: "mg"))).to eq("not_allowed")
      expect(migration("item", item, with(item, item_group: "AE_G2"))).to eq("not_allowed")
    end

    it "追加は add、削除と別フォームへの移動（削除＋追加）は不可" do
      expect(described_class.classify("item", "add", nil, item).first).to eq("add")
      expect(described_class.classify("item", "remove", item, nil).first).to eq("not_allowed")
    end

    it "retired を付ける・外すのは retire" do
      expect(migration("item", item, with(item, retired: retired))).to eq("retire")
      expect(migration("item", with(item, retired: retired), item)).to eq("retire")
    end

    it "sdv は relabel で、署名・SDV の対象が変わる注意" do
      expect(classify("item", item, with(item, sdv: true)).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_SDV ] ])
    end

    it "複数当たるときは強い方（不可 > recheck > constraint > relabel）" do
      expect(migration("item", item, with(item, label: { "ja" => "x" }, required: false))).to eq("constraint")
      expect(migration("item", item, with(item, label: { "ja" => "x" }, required: false, show_if: "1"))).to eq("recheck")
      expect(migration("item", item, with(item, show_if: "1", data_type: "integer"))).to eq("not_allowed")
      expect(classify("item", item, with(item, label: { "ja" => "x" }, required: false))[2]).to eq(%w[label required])
    end

    it "表にない属性の変更は安全側で不可" do
      expect(migration("item", item, with(item, future_attribute: 1))).to eq("not_allowed")
    end
  end

  describe "フォーム" do
    it "name・instructions・domains・項目の並び・グループのラベル・レイアウト・見本の行数は relabel" do
      expect(migration("form", form, with(form, name: { "ja" => "AE" }))).to eq("relabel")
      expect(migration("form", form, with(form, instructions: { "ja" => "説明" }))).to eq("relabel")
      expect(migration("form", form, with(form, domains: %w[AE SUPPAE]))).to eq("relabel")
      g = form["item_groups"][0]
      expect(migration("form", form, with(form, item_groups: [ g.merge("items" => %w[AESTDAT AETERM]) ]))).to eq("relabel")
      expect(migration("form", form, with(form, item_groups: [ g.merge("label" => { "ja" => "x" }) ]))).to eq("relabel")
      expect(migration("form", form, with(form, item_groups: [ g.merge("layout" => "vertical") ]))).to eq("relabel")
      expect(migration("form", form, with(form, item_groups: [ g.merge("sample_rows" => 5) ]))).to eq("relabel")
      expect(migration("form", form, with(form, item_groups: [ g.merge("summary_items" => %w[AETERM]) ]))).to eq("relabel") # 入力画面の要約だけ
    end

    it "項目グループの追加は add、repeating の変更・グループの削除は不可" do
      g = form["item_groups"][0]
      expect(migration("form", form, with(form, item_groups: [ g, { "oid" => "AE_G2", "items" => [] } ]))).to eq("add")
      expect(migration("form", form, with(form, item_groups: [ g.merge("repeating" => false) ]))).to eq("not_allowed")
      expect(migration("form", with(form, item_groups: [ g, { "oid" => "AE_G2", "items" => [] } ]), form)).to eq("not_allowed")
    end

    it "フォームの削除は不可、retired は retire、sdv は relabel（注意つき）" do
      expect(described_class.classify("form", "remove", form, nil).first).to eq("not_allowed")
      expect(migration("form", form, with(form, retired: retired))).to eq("retire")
      expect(classify("form", form, with(form, sdv: true)).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_SDV ] ])
    end
  end

  describe "Visit" do
    it "name・visitnum は relabel、window は recheck" do
      expect(migration("event", event, with(event, name: { "ja" => "Week 4" }))).to eq("relabel")
      expect(migration("event", event, with(event, visitnum: 5))).to eq("relabel")
      expect(migration("event", event, with(event, forms: event["forms"].reverse))).to eq("relabel") # フォームの並び（画面編集。2026-12-18）
      expect(migration("event", event, with(event, window: event["window"].merge("plus" => 7)))).to eq("recheck")
      expect(migration("event", event, with(event, window: event["window"].merge("anchor" => "SYS.ENRLDT")))).to eq("recheck") # 起点（DS-05 7.2）
    end

    it "使うフォームの追加は add、その Visit だけの使用終了・戻すのは retire" do
      expect(migration("event", event, with(event, forms: %w[VS LB EG]))).to eq("add")
      ret = with(event, forms: [ "VS", { "form" => "LB", "retired" => retired } ])
      expect(migration("event", event, ret)).to eq("retire")
      expect(migration("event", ret, event)).to eq("retire")
    end

    it "使うフォームの削除・type・repeating の変更・Visit の削除は不可" do
      expect(migration("event", event, with(event, forms: %w[VS]))).to eq("not_allowed")
      expect(migration("event", event, with(event, type: "unscheduled"))).to eq("not_allowed")
      expect(migration("event", event, with(event, repeating: true))).to eq("not_allowed")
      expect(described_class.classify("event", "remove", event, nil).first).to eq("not_allowed")
    end

    it "Visit の retired は retire" do
      expect(migration("event", event, with(event, retired: retired))).to eq("retire")
    end
  end

  describe "コードリスト" do
    it "選択肢の decode・submission_value・ct_code、cdisc_ct、name は relabel" do
      y, n = codelist["items"]
      expect(migration("codelist", codelist, with(codelist, items: [ y.merge("decode" => { "ja" => "有" }), n ]))).to eq("relabel")
      expect(migration("codelist", codelist, with(codelist, items: [ y.merge("submission_value" => "Y"), n ]))).to eq("relabel")
      expect(migration("codelist", codelist, with(codelist, items: [ y.merge("ct_code" => "C49488"), n ]))).to eq("relabel")
      expect(migration("codelist", codelist, with(codelist, cdisc_ct: { "codelist_code" => "C66742" }))).to eq("relabel")
      expect(migration("codelist", codelist, with(codelist, name: { "ja" => "NY" }))).to eq("relabel")
    end

    it "選択肢の追加は add、retired は retire" do
      expect(migration("codelist", codelist, with(codelist, items: codelist["items"] + [ { "code" => "U", "decode" => { "ja" => "不明" } } ]))).to eq("add")
      y, n = codelist["items"]
      expect(migration("codelist", codelist, with(codelist, items: [ y, n.merge("retired" => retired) ]))).to eq("retire")
    end

    it "選択肢の削除・data_type の変更・コードリストの削除は不可" do
      expect(migration("codelist", codelist, with(codelist, items: [ codelist["items"][0] ]))).to eq("not_allowed")
      expect(migration("codelist", codelist, with(codelist, data_type: "integer"))).to eq("not_allowed")
      expect(described_class.classify("codelist", "remove", codelist, nil).first).to eq("not_allowed")
    end
  end

  describe "チェック" do
    it "追加・変更・active の切り替えは recheck、削除は不可" do
      expect(described_class.classify("check", "add", nil, check).first).to eq("recheck")
      expect(migration("check", check, with(check, assert: "AE.AESTDAT <= SYS.TODAY + 1"))).to eq("recheck")
      expect(migration("check", check, with(check, active: false))).to eq("recheck")
      expect(described_class.classify("check", "remove", check, nil).first).to eq("not_allowed")
    end
  end

  describe "study" do
    it "name・protocol・languages・ai・phase は relabel" do
      expect(migration("study", study, with(study, name: { "ja" => "x" }))).to eq("relabel")
      expect(migration("study", study, with(study, protocol: { "number" => "EX", "version" => "2.0" }))).to eq("relabel")
      expect(migration("study", study, with(study, languages: %w[ja en]))).to eq("relabel")
      expect(migration("study", study, with(study, ai: { "enabled" => false }))).to eq("relabel")
      expect(migration("study", study, with(study, phase: "III"))).to eq("relabel")
    end

    it "regulatory_category・blinding・oid は不可" do
      expect(migration("study", study, with(study, regulatory_category: "non_gcp"))).to eq("not_allowed")
      expect(migration("study", study, with(study, blinding: "open"))).to eq("not_allowed")
      expect(migration("study", study, with(study, oid: "EX-002"))).to eq("not_allowed")
    end

    it "retention_years は relabel（短くすると注意）" do
      expect(classify("study", study, with(study, retention_years: 20)).first(2)).to eq([ "relabel", [] ])
      expect(classify("study", study, with(study, retention_years: 10)).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_RETENTION ] ])
    end

    it "visit_schedule（入力の猶予日数。DS-05 7.2）は relabel" do
      expect(classify("study", study, with(study, visit_schedule: { "entry_grace_days" => 7 })).first(2)).to eq([ "relabel", [] ])
    end

    it "signatures・sdv は relabel（署名・SDV の注意）" do
      expect(classify("study", study, with(study, signatures: { "level" => "form" })).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_SDV ] ])
      expect(classify("study", study, with(study, sdv: { "full_first_subjects" => 5 })).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_SDV ] ])
    end
  end

  describe "randomization" do
    let(:rz) { { "method" => "permuted_block", "trigger_event" => "RAND", "arms" => [ { "code" => "A" }, { "code" => "B" } ], "block_sizes" => [ 2 ] } }
    let(:rb) { rz.merge("id" => "RB", "cohorts" => [ "B" ]) }
    let(:rs) do
      { "cohort_item" => "DM.DMCOHORT", "fixed_arms" => [ { "cohort" => "A", "code" => "XA", "name" => "XY-123" } ], "list" => [ rb ] }
    end
    let(:w_rand) { [ EdcSpec::Diff::W_RAND ] }

    def change(old, new) = classify("randomization", old, new).values_at(0, 2)

    it "割付のない試験に足すのは add（DS-09 決定 22。前は不可）、設計の変更は不可" do
      expect(described_class.classify("randomization", "add", nil, rz).first(2)).to eq([ "add", w_rand ])
      expect(migration("randomization", rz, rz.merge("block_sizes" => [ 4 ]))).to eq("not_allowed")
      expect(described_class.classify("randomization", "remove", rz, nil).first).to eq("not_allowed")
    end

    it "群ごとの形: 割付・決まった群・群を足すのは add、すでにある割付の設計・段・群を減らす・群の項目・決まった群を変えるのは不可" do
      rc = rz.merge("id" => "RC", "cohorts" => [ "C" ], "block_sizes" => [ 4 ])
      expect(change(rs, rs.merge("list" => [ rb, rc ]))).to eq([ "add", [ "list[RC]" ] ])
      expect(classify("randomization", rs, rs.merge("list" => [ rb, rc ]))[1]).to eq(w_rand)
      expect(change(rs, rs.merge("list" => [ rb.merge("cohorts" => %w[B C]) ]))).to eq([ "add", [ "list[RB]" ] ])
      expect(change(rs, rs.merge("fixed_arms" => rs["fixed_arms"] + [ { "cohort" => "C", "code" => "XC", "name" => "C" } ]))).to eq([ "add", [ "fixed_arms[C]" ] ])
      expect(change(rs, rs.merge("list" => [ rb.merge("block_sizes" => [ 4 ]) ]))).to eq([ "not_allowed", [ "list[RB]" ] ])
      expect(change(rs, rs.merge("list" => [ rb.merge("stage" => 2) ]))).to eq([ "not_allowed", [ "list[RB]" ] ])
      expect(change(rs.merge("list" => [ rb.merge("cohorts" => %w[B C]) ]), rs)).to eq([ "not_allowed", [ "list[RB]" ] ])
      expect(change(rs, rs.merge("list" => [ rc ]))).to eq([ "not_allowed", [ "list[RB]", "list[RC]" ] ])
      expect(change(rs, rs.merge("cohort_item" => "DM.DMPART"))).to eq([ "not_allowed", [ "cohort_item" ] ])
      expect(change(rs, rs.merge("fixed_arms" => [ { "cohort" => "A", "code" => "XB", "name" => "XY-123" } ]))).to eq([ "not_allowed", [ "fixed_arms[A]" ] ])
      expect(change(rs, rs.merge("fixed_arms" => []))).to eq([ "not_allowed", [ "fixed_arms[A]" ] ])
    end

    it "1 つの形から群ごとの形へは、id R1 の割付が前の設計のままなら add（群の項目と R1 の群を足す）" do
      r1 = rz.merge("id" => "R1", "cohorts" => [ "B" ])
      expect(change(rz, rs.merge("list" => [ r1 ]))).to eq([ "add", [ "cohort_item", "list[R1]", "fixed_arms[A]" ] ])
      expect(change(rz, rs.merge("list" => [ r1.merge("block_sizes" => [ 4 ]) ]))).to eq([ "not_allowed", [ "cohort_item", "list[R1]", "fixed_arms[A]" ] ])
      expect(change(rz, rs)).to eq([ "not_allowed", [ "cohort_item", "list[R1]", "list[RB]", "fixed_arms[A]" ] ])
    end

    it "同じ症例の再割付（DS-09 決定 23）: 2 段目の割付を足すのは add（注意）、今の割付の対象（target）を変えるのは不可" do
      r1 = rz.merge("id" => "R1")
      r2 = { "id" => "R2", "stage" => 2, "target" => { "arms" => [ "A" ] }, "method" => "permuted_block", "trigger_event" => "RAND2",
             "arms" => [ { "code" => "M" }, { "code" => "O" } ], "block_sizes" => [ 2 ] }
      one = { "list" => [ r1 ] }
      two = { "list" => [ r1, r2 ] }
      expect(change(one, two)).to eq([ "add", [ "list[R2]" ] ])
      expect(classify("randomization", one, two)[1]).to eq(w_rand)
      expect(change(two, { "list" => [ r1, r2.merge("target" => { "arms" => %w[A B] }) ] })).to eq([ "not_allowed", [ "list[R2]" ] ])
      expect(change(two, { "list" => [ r1, r2.merge("target" => { "arms" => [ "A" ], "condition" => "RESP.RSORRES == 'CR'" }) ] }))
        .to eq([ "not_allowed", [ "list[R2]" ] ])
      expect(change(two, { "list" => [ r1, r2.merge("stage" => 3) ] })).to eq([ "not_allowed", [ "list[R2]" ] ])
    end
  end

  describe "ロール" do
    it "追加は add、name・permissions・blinded・site_scoped は relabel（既存の付与の注意）" do
      expect(described_class.classify("role", "add", nil, role).first).to eq("add")
      expect(classify("role", role, with(role, permissions: %w[study.read])).first(2)).to eq([ "relabel", [ EdcSpec::Diff::W_ROLE ] ])
      expect(migration("role", role, with(role, name: { "ja" => "x" }))).to eq("relabel")
      expect(migration("role", role, with(role, blinded: false))).to eq("relabel")
      expect(migration("role", role, with(role, site_scoped: false))).to eq("relabel")
    end

    it "retired は retire、削除は不可" do
      expect(migration("role", role, with(role, retired: retired))).to eq("retire")
      expect(described_class.classify("role", "remove", role, nil).first).to eq("not_allowed")
    end
  end

  describe "変更の一覧（changes）" do
    def el(kind, key, content) = EdcSpec::Elements.build(kind, key, key, content)

    it "追加・変更・削除を新しい spec の順に並べ、削除は最後。削除の印は「ない」として比べる" do
      base = [ el("item", "item:AE.A", item), el("item", "item:AE.B", item.merge("oid" => "B")),
               EdcSpec::Elements.removed("item:AE.Z", "item", "forms/AE/items/Z") ]
      now = [ el("item", "item:AE.C", item.merge("oid" => "C")), el("item", "item:AE.A", with(item, required: false)),
              EdcSpec::Elements.removed("item:AE.B", "item", "forms/AE/items/B") ]
      changes = described_class.changes(base, now)
      expect(changes.map { [ _1.op, _1.key, _1.migration ] })
        .to eq([ %w[add item:AE.C add], %w[change item:AE.A constraint], %w[remove item:AE.B not_allowed] ])
      expect(changes.last.breaking?).to be(true)
      expect(changes[1].summary).to eq("項目 AE.A を変更（required）")
    end

    it "内容が同じ要素は変更にならない" do
      expect(described_class.changes([ el("item", "item:AE.A", item) ], [ el("item", "item:AE.A", item.dup) ])).to be_empty
    end
  end
end
