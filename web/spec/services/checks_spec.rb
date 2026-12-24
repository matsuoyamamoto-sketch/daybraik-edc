# frozen_string_literal: true

require "rails_helper"

# エディットチェック（DS-06）: 参照の解決（4.2）・判定（決定 6）・判定からクエリへ（6 章）・保存での評価（5 章）
RSpec.describe "エディットチェック（DS-06）" do
  # 例の spec に、参照の解決を試すチェックを足す
  let!(:world) do
    uat_study! do |spec|
      spec["edit_checks"] += [
        { "oid" => "EC.ECOG.001", "target" => "ECOG.ECOG101", "assert" => "VS.WEIGHT > 50",
          "message" => { "ja" => "同じ Visit の体重", "en" => "Weight at the same visit" } },
        { "oid" => "EC.SURV.001", "target" => "SURV.SURVSTAT", "assert" => "VS.WEIGHT > 50",
          "message" => { "ja" => "Visit が決まらない参照", "en" => "Ambiguous reference" } },
        { "oid" => "EC.SURV.002", "target" => "SURV.SURVSTAT", "assert" => "DM.AGE >= 18 and VS.WEIGHT@SCR > 50",
          "message" => { "ja" => "1 回だけのイベントと Visit の指定", "en" => "Single event and event reference" } }
      ]
    end
  end
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:ctx) { web_ctx(crc) }
  let(:subject) { register!(ctx, study, site) }
  let(:scr) { open_event!(ctx, study, subject, "SCR") }

  def vs(values) = { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }
  def main(group, values) = { group => [ { "row_no" => 1, "values" => values } ] }

  # 今の UAT 版の spec を変えて、下書きを作り UAT に展開し直す（UAT のフォームは新しい版に付け替わる）
  def redeploy!(reason, &mutate)
    yaml = mutate_yaml(read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").order(:seq).last.spec_yaml }, &mutate)
    base = read_scope(study) { StudyVersion.latest_draft(study.id).seq }
    deploy_uat!(dm, study, apply_spec!(web_ctx(dm), study, yaml, base:, reason:))
  end

  # そのチェックの判定の参照値の指紋（16 進。症例・単位が 1 つのとき）
  def digest_of(oid) = read_scope(study) do
    ApplicationRecord.lease_connection.select_value("SELECT encode(refs_digest, 'hex') FROM check_results WHERE study_id = $1 AND check_oid = $2",
                                                     "spec", [ study.id, oid ])
  end

  # 判定の記録 { [チェック, フォーム, 行] => 判定 }
  def results
    read_scope(study) do
      ApplicationRecord.lease_connection.select_rows(<<~SQL.squish, "spec", [ study.id ]).to_h { [ [ _1, _2, _3.to_i ], _4 ] }
        SELECT cr.check_oid, fi.form_oid || '@' || ei.event_oid, cr.row_no, cr.outcome
          FROM check_results cr JOIN form_instances fi ON fi.study_id = cr.study_id AND fi.id = cr.form_instance_id
          JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
         WHERE cr.study_id = $1
      SQL
    end
  end

  def queries
    read_scope(study) do
      ApplicationRecord.lease_connection.select_all(<<~SQL.squish, "spec", [ study.id ]).to_a
        SELECT q.id, q.check_oid, q.status, q.close_kind, q.origin, q.row_no, q.item_oid, q.text, q.raised_by,
               (SELECT m.body FROM query_messages m WHERE m.study_id = q.study_id AND m.query_id = q.id ORDER BY m.id DESC LIMIT 1) AS body
          FROM queries q WHERE q.study_id = $1 ORDER BY q.id
      SQL
    end
  end

  describe "保存での評価と、入力完了でのシステムクエリ", urs: %w[URS-EC-003 URS-EC-004] do
    it "入力中の fail は警告だけ。入力完了でクエリになり、値を直して合えば自動で閉じる" do
      result = save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("230"), "DIABP" => v("80")))
      expect(result[:checks].to_h).to include(fails: 1, issued: 0)
      expect(results).to include([ "EC.VS.001", "VS@SCR", 1 ] => "fail", [ "EC.VS.002", "VS@SCR", 1 ] => "pass")
      expect(queries).to eq([])
      fi = form_instance(study, scr, "VS")
      warnings = read_scope(study) { Checks::Engine.warnings(study_id: study.id, form_instance_id: fi.id) }
      expect(warnings).to eq([ { check: "EC.VS.001", group: "VS_MAIN", row_no: 1, item: "SYSBP",
                                 message: { "ja" => "収縮期血圧が想定範囲（80-200 mmHg）外です。ご確認ください。",
                                            "en" => "SBP is outside 80-200 mmHg. Please verify." }, query: nil } ])

      result = save_form!(ctx, study, scr, "VS", {}, complete: true)
      expect(result[:checks].to_h).to include(issued: 1)
      expect(queries).to match([ include("check_oid" => "EC.VS.001", "status" => "open", "origin" => "system", "item_oid" => "SYSBP",
                                         "raised_by" => crc.id) ])
      raise_event = audit_events(study.id).find { _1.action == "query.raise" }
      expect(raise_event).to have_attributes(origin: "system", channel: "web")

      # もう一度保存しても重ねて発行しない
      save_form!(ctx, study, scr, "VS", vs("PULSE" => v("70")))
      expect(queries.size).to eq(1)

      result = save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("120", reason: "転記の誤り")))
      expect(result[:checks].to_h).to include(closed: 1)
      expect(queries).to match([ include("status" => "closed", "close_kind" => "auto", "body" => I18n.t("checks.auto_close.resolved", locale: :ja)) ])
      expect(results[[ "EC.VS.001", "VS@SCR", 1 ]]).to eq("pass")
    end

    it "未実施・空欄は不明（skip）でクエリにならない" do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v(nil, reason: "測定できず", not_done: true),
                                           "DIABP" => v("80")), complete: true)
      expect(results).to include([ "EC.VS.001", "VS@SCR", 1 ] => "skip", [ "EC.VS.002", "VS@SCR", 1 ] => "skip")
      expect(queries).to eq([])
    end

    # DS-06 6 章の表の最後の行（2026-12-18、OQ-QRY-02 の点検で足した）
    it "開いているシステムクエリは、判定が不明（skip）になっても閉じない（判定できないため開いたまま）" do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("230"), "DIABP" => v("80")), complete: true)
      expect(queries).to match([ include("check_oid" => "EC.VS.001", "status" => "open") ])
      result = save_form!(ctx, study, scr, "VS", vs("SYSBP" => v(nil, reason: "測定できず", not_done: true)))
      expect(results[[ "EC.VS.001", "VS@SCR", 1 ]]).to eq("skip")
      expect(result[:checks].to_h).to include(closed: 0)
      expect(queries).to match([ include("check_oid" => "EC.VS.001", "status" => "open", "close_kind" => nil) ])
    end
  end

  describe "繰り返しの行・非表示・削除した行（決定 6）", urs: %w[URS-EC-003 URS-EC-004] do
    let(:log) { log_event(study, subject) }
    let(:ae) do
      ->(ongo, endat = nil) do
        { "AETERM" => v("頭痛"), "AESTDAT" => v("2026-12-05"), "AEONGO" => v(ongo), "AETOXGR" => v("1"), "AESER" => v("N"),
          "AEREL" => v("RELATED"), "AEENDAT" => (v(endat) if endat) }.compact
      end
    end

    it "行ごとに判定し、非表示になった対象・削除した行は void にしてクエリを自動で閉じる" do
      save_form!(ctx, study, scr, "IC", main("IC_MAIN", "DSSTDAT" => v("2026-11-20")))
      save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae.("N", "2026-12-03") },
                                                        { "key" => "n2", "values" => ae.("N", "2026-12-01") },
                                                        { "key" => "n3", "values" => ae.("Y") } ] }, complete: true)
      expect(results).to include([ "EC.AE.001", "AE@LOG", 1 ] => "fail", [ "EC.AE.001", "AE@LOG", 2 ] => "fail",
                                 [ "EC.AE.002", "AE@LOG", 3 ] => "pass")
      expect(results).not_to have_key([ "EC.AE.001", "AE@LOG", 3 ]) # 対象が非表示（継続中）の行は判定を記録しない
      expect(queries.map { [ _1["check_oid"], _1["row_no"], _1["status"] ] }).to eq([ [ "EC.AE.001", 1, "open" ], [ "EC.AE.001", 2, "open" ] ])

      # 行 1 は継続中に直して終了日を消す（対象が非表示）、行 2 は削除する
      save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "row_no" => 1, "values" => { "AEONGO" => v("Y", reason: "継続中"),
                                                                                      "AEENDAT" => v(nil, reason: "継続中") } } ] },
                 removals: [ { "group" => "AE_MAIN", "row_no" => 2, "reason" => "重複して登録" } ])
      expect(results).to include([ "EC.AE.001", "AE@LOG", 1 ] => "void", [ "EC.AE.001", "AE@LOG", 2 ] => "void",
                                 [ "EC.AE.002", "AE@LOG", 2 ] => "void", [ "EC.AE.002", "AE@LOG", 1 ] => "pass")
      expect(queries.map { [ _1["row_no"], _1["status"], _1["close_kind"], _1["body"] ] })
        .to eq([ [ 1, "closed", "auto", I18n.t("checks.auto_close.target_hidden", locale: :ja) ],
                 [ 2, "closed", "auto", I18n.t("checks.auto_close.row_removed", locale: :ja) ] ])
    end

    it "行ごとの式の指紋はその行の値だけで、ほかの行を足しても変わらない（4.4）" do
      save_form!(ctx, study, scr, "IC", main("IC_MAIN", "DSSTDAT" => v("2026-11-20")))
      save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae.("N", "2026-12-03") } ] }, complete: true)
      digest = -> { read_scope(study) { sql_value("SELECT refs_digest FROM check_results WHERE study_id = $1 AND check_oid = 'EC.AE.001' AND row_no = 1", study.id) } }
      before = digest.call
      save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae.("N", "2026-12-04") } ] })
      expect(digest.call).to eq(before)
      expect(results[[ "EC.AE.001", "AE@LOG", 2 ]]).to eq("fail")
    end
  end

  describe "「データは正しい」の抑止（決定 2）", urs: %w[URS-EC-004] do
    let(:dm_staff) { staff!(study, "DM") }

    # DS-07 の画面の処理の代わり: 判定に今の指紋の抑止を付け、「データは正しい」で閉じる
    def close_data_correct!(query_id)
      Db::Scope.write(web_ctx(dm_staff), studies: [ study.id ]) do
        conn = ApplicationRecord.lease_connection
        conn.select_value("UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = $1 AND id = " \
                          "(SELECT check_result_id FROM queries WHERE study_id = $1 AND id = $2) RETURNING id", "spec", [ study.id, query_id ])
        conn.select_value("INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES ($1, $2, 'close', 'data_correct', $3) " \
                          "RETURNING id", "spec", [ study.id, query_id, "原資料で確認済み" ])
      end
    end

    it "参照の値が同じあいだは発行し直さず、値が変われば発行し直す" do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("230")), complete: true)
      close_data_correct!(queries.first["id"])
      expect(queries.map { _1["close_kind"] }).to eq(%w[data_correct])

      save_form!(ctx, study, scr, "VS", vs("PULSE" => v("70")))
      Checks::Batch.perform(study_id: study.id, run_id: Checks::Batch.request!(kind: "nightly", study_id: study.id))
      expect(queries.size).to eq(1)

      save_form!(ctx, study, scr, "VS", vs("SYSBP" => v("240", reason: "再測定")))
      expect(queries.map { [ _1["status"], _1["close_kind"] ] }).to eq([ %w[closed data_correct], [ "open", nil ] ])
    end
  end

  describe "全例バッチ（7 章）", urs: %w[URS-EC-003] do
    def runs = read_scope(study) { ApplicationRecord.lease_connection.select_all("SELECT * FROM check_runs WHERE study_id = $1 ORDER BY id", "spec", [ study.id ]).to_a }

    it "バッチだけのチェックを評価して入力完了のフォームにクエリを出し、実行の記録と監査証跡を残す。実行中は重ねて依頼しない" do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "WEIGHT" => v("60.0")), complete: true)
      w4 = open_event!(ctx, study, subject, "W4")
      save_form!(ctx, study, w4, "VS", vs("VSDAT" => v("2027-01-05"), "WEIGHT" => v("70.0")), complete: true)
      expect(results.keys.map(&:first)).not_to include("EC.VS.003") # 保存では評価しない（run_on: [batch]）

      run_id = Checks::Batch.request!(kind: "nightly", study_id: study.id)
      expect(Checks::Batch.request!(kind: "nightly", study_id: study.id)).to be_nil
      expect(Checks::BatchJob).to have_been_enqueued.with(study.id, run_id)
      Checks::Batch.perform(study_id: study.id, run_id:)
      Checks::Batch.perform(study_id: study.id, run_id:) # 二重に流しても何もしない

      expect(results).to include([ "EC.VS.003", "VS@SCR", 1 ] => "pass", [ "EC.VS.003", "VS@W4", 1 ] => "fail")
      expect(queries.map { [ _1["check_oid"], _1["status"] ] }).to eq([ %w[EC.VS.003 open] ])
      expect(runs).to match([ include("kind" => "nightly", "status" => "done", "channel" => "system", "subjects_total" => 1,
                                      "subjects_done" => 1, "fails" => 1, "queries_issued" => 1) ])
      expect(audit_events(study.id).select { _1.target_type == "check_run" }.map(&:action)).to eq(%w[check_run.request check_run.finish])
    end

    it "毎晩の依頼は、準備中・実施中の試験ごとに積む（システムの処理でも試験の行が見える）" do
      expect { Checks::Batch.nightly! }.to have_enqueued_job(Checks::RequestJob).with(study.id, "nightly")
    end

    it "無効にした・定義からなくなったチェックの判定は void にしてクエリを自動で閉じる（URS-EC-006）", urs: %w[URS-EC-003 URS-EC-006] do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("70"), "DIABP" => v("80")), complete: true)
      expect(queries.map { [ _1["check_oid"], _1["status"] ] }).to eq([ %w[EC.VS.001 open], %w[EC.VS.002 open] ])

      redeploy!("チェックを見直す") do |spec|
        spec["edit_checks"].find { _1["oid"] == "EC.VS.001" }["active"] = false
        spec["edit_checks"].reject! { _1["oid"] == "EC.VS.002" }
      end
      expect(Checks::RequestJob).to have_been_enqueued.with(study.id, "publish_recheck")
      Checks::Batch.perform(study_id: study.id, run_id: Checks::Batch.request!(kind: "publish_recheck", study_id: study.id))

      expect(results).to include([ "EC.VS.001", "VS@SCR", 1 ] => "void", [ "EC.VS.002", "VS@SCR", 1 ] => "void")
      expect(queries.map { [ _1["check_oid"], _1["status"], _1["body"] ] })
        .to eq([ [ "EC.VS.001", "closed", I18n.t("checks.auto_close.check_inactive", locale: :ja) ],
                 [ "EC.VS.002", "closed", I18n.t("checks.auto_close.check_removed", locale: :ja) ] ])
    end

    it "施設が終了した症例には発行しない（判定は書く）", urs: %w[URS-EC-004] do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "WEIGHT" => v("60.0")), complete: true)
      w4 = open_event!(ctx, study, subject, "W4")
      save_form!(ctx, study, w4, "VS", vs("VSDAT" => v("2027-01-05"), "WEIGHT" => v("70.0")), complete: true)
      apply_bulk!(web_ctx(dm), study, [ { "site" => "11", "status" => "enrollment_closed" } ])
      apply_bulk!(web_ctx(dm), study, [ { "site" => "11", "status" => "closed" } ])
      Checks::Batch.perform(study_id: study.id, run_id: Checks::Batch.request!(kind: "nightly", study_id: study.id))
      expect(results[[ "EC.VS.003", "VS@W4", 1 ]]).to eq("fail")
      expect(queries).to eq([])
    end

    it "手動の実行は check.run が要り、範囲のチェックが今の版にないと INVALID_INPUT" do
      dm_staff = staff!(study, "DM")
      expect(Checks::RequestRun.call(ctx, study:).code).to eq(:PERMISSION_DENIED)
      expect(Checks::RequestRun.call(web_ctx(dm_staff), study:, checks: %w[EC.XX.999]).code).to eq(:INVALID_INPUT)
      result = Checks::RequestRun.call(web_ctx(dm_staff), study:, checks: %w[EC.VS.001], sites: [ "11" ])
      expect(result).to be_success
      expect(Checks::BatchJob).to have_been_enqueued.with(study.id, result.value)
      expect(Checks::RequestRun.call(web_ctx(dm_staff), study:).code).to eq(:STATE_CONFLICT)
      expect(runs).to match([ include("kind" => "manual", "channel" => "web", "requested_by" => dm_staff.id) ])
      expect(JSON.parse(runs.first["scope"])).to eq("sites" => [ "11" ], "checks" => [ "EC.VS.001" ])
    end

    it "失敗すると failed にして、試験の DM に知らせる" do
      dm_staff = staff!(study, "DM")
      subject
      run_id = Checks::Batch.request!(kind: "nightly", study_id: study.id)
      allow(Checks::Engine).to receive(:evaluate_subject).and_raise(RuntimeError, "評価の失敗")
      expect { Checks::Batch.perform(study_id: study.id, run_id:) }.to raise_error(RuntimeError)
      expect(runs).to match([ include("status" => "failed", "error" => "RuntimeError: 評価の失敗") ])
      mail = sent_mails.find { _1[:to] == dm_staff.email }
      expect(mail[:subject]).to eq(I18n.t("checks.batch_failed_mail.subject", study: study.oid, locale: :ja))
      expect(mail[:body]).to include("/studies/#{study.id}/check_runs").and(include("実行 #{run_id}"))
      expect(mail[:body]).not_to include(subject.subject_no) # 本文に症例番号を書かない
    end
  end

  describe "参照の解決（4.2）", urs: %w[URS-EC-001] do
    it "同じ Visit の実施の値、1 回だけのイベントの値、Visit の指定。Visit が決まらない参照は不明" do
      save_form!(ctx, study, scr, "VS", vs("VSDAT" => v("2026-12-01"), "WEIGHT" => v("60.0")))
      save_form!(ctx, study, scr, "IC", main("IC_MAIN", "DSSTDAT" => v("2026-11-20")))
      save_form!(ctx, study, scr, "DM", main("DM_MAIN", "BRTHDAT" => v("1980-05-01")))
      save_form!(ctx, study, scr, "ECOG", main("ECOG_MAIN", "RSDAT" => v("2026-12-01"), "ECOG101" => v("1")))
      w4 = open_event!(ctx, study, subject, "W4")
      save_form!(ctx, study, w4, "ECOG", main("ECOG_MAIN", "RSDAT" => v("2027-01-05"), "ECOG101" => v("1")))
      fu = open_event!(ctx, study, subject, "FU")
      save_form!(ctx, study, fu, "SURV", main("SURV_MAIN", "SSDAT" => v("2027-03-01"), "SURVSTAT" => v("ALIVE")))

      expect(results).to include([ "EC.ECOG.001", "ECOG@SCR", 1 ] => "pass", # 同じ Visit（SCR）の体重
                                 [ "EC.ECOG.001", "ECOG@W4", 1 ] => "skip",  # W4 の VS はまだない
                                 [ "EC.SURV.001", "SURV@FU", 1 ] => "skip",  # VS は FU になく、複数のイベントで使う
                                 [ "EC.SURV.002", "SURV@FU", 1 ] => "pass",  # DM は SCR だけ、VS.WEIGHT@SCR は指定
                                 [ "EC.DM.001", "DM@SCR", 1 ] => "pass")
    end

    it "表示条件で非表示の値は、ほかのフォームから参照しても不明（版の更新で非表示になって残った値）" do
      eot = open_event!(ctx, study, subject, "EOT")
      save_form!(ctx, study, eot, "DSEOT", main("DSEOT_MAIN", "DSSTDAT" => v("2026-12-05"), "DSDECOD" => v("OTHER"), "DSTERM" => v("転居")))
      redeploy!("その他の理由の表示条件を直す") do |spec|
        find_item(spec, "DSEOT", "DSTERM")["show_if"] = "DSEOT.DSDECOD == 'DEATH'"
        spec["edit_checks"] << { "oid" => "EC.SURV.003", "target" => "SURV.SURVSTAT", "assert" => "is_blank(DSEOT.DSTERM)",
                                 "message" => { "ja" => "非表示の値の参照", "en" => "Reference to a hidden value" } }
      end
      fu = open_event!(ctx, study, subject, "FU")
      save_form!(ctx, study, fu, "SURV", main("SURV_MAIN", "SSDAT" => v("2027-03-01"), "SURVSTAT" => v("ALIVE")))
      expect(results[[ "EC.SURV.003", "SURV@FU", 1 ]]).to eq("pass") # DSTERM の値（転居）は残っているが、非表示なので空欄と同じ
    end

    it "in_window() はその Visit の起点（window.anchor）を Day 1 にし、起点の項目を直すと評価し直す（DS-05 7.2）" do
      redeploy!("追跡調査の Visit ウィンドウのチェックを足す") do |spec|
        spec["edit_checks"] << { "oid" => "EC.SURV.004", "target" => "SURV.SSDAT", "assert" => "in_window(SURV.SSDAT)",
                                 "category" => "visit_window", "deviation" => true,
                                 "message" => { "ja" => "追跡調査のウィンドウ", "en" => "Follow-up window" } }
      end
      eot = open_event!(ctx, study, subject, "EOT")
      fu = open_event!(ctx, study, subject, "FU")
      save_form!(ctx, study, fu, "SURV", main("SURV_MAIN", "SSDAT" => v("2027-03-01"), "SURVSTAT" => v("ALIVE")))
      expect(results[[ "EC.SURV.004", "SURV@FU", 1 ]]).to eq("skip") # 起点（治療終了日）がまだない
      # 治療終了日 2026-12-05 を Day 1 に、2027-03-01 は Day 87（許容範囲 Day 71〜99）。割付日ではない（この症例は割り付けていない）
      save_form!(ctx, study, eot, "DSEOT", main("DSEOT_MAIN", "DSSTDAT" => v("2026-12-05")))
      expect(results[[ "EC.SURV.004", "SURV@FU", 1 ]]).to eq("pass")
      save_form!(ctx, study, eot, "DSEOT", main("DSEOT_MAIN", "DSSTDAT" => v("2026-10-01"))) # Day 152
      expect(results[[ "EC.SURV.004", "SURV@FU", 1 ]]).to eq("fail")
      # 判定が同じ fail でも、起点の日が変われば参照値の指紋が変わる（4.4。「データは正しい」の抑止を解く）
      before = digest_of("EC.SURV.004")
      save_form!(ctx, study, eot, "DSEOT", main("DSEOT_MAIN", "DSSTDAT" => v("2026-09-01"))) # Day 182
      expect(results[[ "EC.SURV.004", "SURV@FU", 1 ]]).to eq("fail")
      expect(digest_of("EC.SURV.004")).not_to eq(before)
    end

    it "割付で、起点が割付日の Visit の in_window を評価し直す（5 章）" do
      redeploy!("スクリーニングの Visit ウィンドウのチェックを足す") do |spec|
        spec["edit_checks"] << { "oid" => "EC.ECOG.902", "target" => "ECOG.RSDAT", "assert" => "in_window(ECOG.RSDAT)",
                                 "category" => "visit_window", "deviation" => true,
                                 "message" => { "ja" => "スクリーニングのウィンドウ", "en" => "Screening window" } }
      end
      pi = staff!(study, "PI", site.site_id)
      ready, = ready_subject!(study, site, crc)
      expect(results[[ "EC.ECOG.902", "ECOG@SCR", 1 ]]).to eq("skip") # 起点（割付日）がまだない
      allocate!(study, ready, pi)
      # 評価日（今日）は割付日と同じ Day 1 で、SCR の許容範囲 Day -28〜-1 の外。式は SYS.RANDDT を書いていないが、起点で評価し直す
      expect(results[[ "EC.ECOG.902", "ECOG@SCR", 1 ]]).to eq("fail")
    end
  end
end
