# frozen_string_literal: true

require "rails_helper"

# MCP の症例・データの読み取り（DS-05 14 章、DS-08 7・8 章）: subject_list・form_data_get・data_listing。
# 値は AI ビュー（相対日・伏せ字・秘匿・コードと表示）で返し、読み取りは mcp_record_read で access_logs に残す
RSpec.describe "MCP の症例・データの読み取り", type: :request do
  # 同意撤回の症例のデータを使わない試験（study.subjects.withdrawal_data: exclude）
  let!(:world) { uat_study! { |spec| spec["study"]["subjects"] = { "withdrawal_data" => "exclude" } } }
  let(:study) { world[0] }
  let(:dm) { world[1] } # spec の DM（data.read_ai を持つ。施設を限らない）
  let!(:site_a) { enrolling_site!(study, dm, "11") }
  let!(:site_b) { enrolling_site!(study, dm, "12") }
  let(:crc) { staff!(study, "CRC", site_a.site_id) }
  let(:ctx) { web_ctx(crc) }
  let(:today) { Time.current.in_time_zone(site_a.timezone).to_date }
  let(:consent) { today - 2 } # 同意取得日（起点の代わり。割付前のため）
  let(:token) { issue_mcp_token!(dm, scopes: "edc.read edc.data") }

  before { https! }

  def dy(date) = AiView::Transform.study_day(date, consent)
  def main(group, values) = { group => [ { "row_no" => 1, "values" => values } ] }
  def logs(tool) = access_logs(study_id: study.id).select { _1.event == "data_read" && _1.tool == tool }
  def age = consent.year - 1960 - ([ consent.month, consent.day ] <=> [ 5, 10 ]).clamp(-1, 0).abs # 生年月日 1960-05-10

  # 送ったメール（コミットの後に積まれたもの）。読んだら空にする
  def new_mails
    mails = sent_mails
    ActionMailer::Base.deliveries.clear
    mails
  end

  # 11-001: 同意・人口統計・バイタル・有害事象（2 行、1 行目は削除）。11-002: 同意撤回（データを使わない）。12-001: 施設 12
  let!(:subjects) do
    s1 = register!(ctx, study, site_a)
    scr = open_event!(ctx, study, s1, "SCR")
    save_form!(ctx, study, scr, "IC", main("IC_MAIN", "DSSTDAT" => v(consent.iso8601)), complete: true)
    save_form!(ctx, study, scr, "DM", main("DM_MAIN", "BRTHDAT" => v("1960-05-10"), "SEX" => v("F")))
    save_form!(ctx, study, scr, "VS", main("VS_MAIN", "VSDAT" => v(today.iso8601), "SYSBP" => v("120"), "WEIGHT" => v("65.2"),
                                                      "PULSE" => v(nil, not_done: true, reason: "測定機器の故障")))
    log = log_event(study, s1)
    ae = ->(term, grade) { { "AETERM" => v(term), "AESTDAT" => v("2026-11"), "AEONGO" => v("Y"), "AETOXGR" => v(grade), "AESER" => v("N"), "AEREL" => v("RELATED") } }
    save_form!(ctx, study, log, "AE", { "AE_MAIN" => [ { "key" => "n1", "values" => ae.("頭痛", "1") },
                                                       { "key" => "n2", "values" => ae.("発熱（2026/11/20 受診、カルテ 1234567）", "3") },
                                                       { "key" => "n3", "values" => ae.("悪心", "1") } ] })
    save_form!(ctx, study, log, "AE", {}, removals: [ { "group" => "AE_MAIN", "row_no" => 1, "reason" => "重複して登録" } ])

    s2 = register!(ctx, study, site_a) # 撤回前に入れたデータ（返さない）
    save_form!(ctx, study, open_event!(ctx, study, s2, "SCR"), "VS", main("VS_MAIN", "SYSBP" => v("140")))
    s2 = subject_of(study, s2)
    s2 = call!(Subjects::ChangeStatus, ctx, study:, subject: s2, lock_version: s2.lock_version, to: "screen_failed", date: today.iso8601,
                                            consent_withdrawn_on: today.iso8601, reason: "同意撤回")
    other = staff!(study, "CRC", site_b.site_id)
    s3 = register!(web_ctx(other), study, site_b)
    [ s1, s2, s3 ]
  end

  it "DM には 3 つのツールが見え、施設・状態・症例などの絞り込みがないと FILTER_REQUIRED", urs: %w[URS-MCP-006] do
    expect(mcp_tools(token)).to include("subject_list", "form_data_get", "data_listing")
    expect(error_code(mcp_call(token, "subject_list", { study: study.oid }))).to eq("FILTER_REQUIRED")
    expect(error_code(mcp_call(token, "data_listing", { study: study.oid, form: "AE" }))).to eq("FILTER_REQUIRED")
    read_only = issue_mcp_token!(dm, scopes: "edc.read") # スコープ edc.data がなければ見えず、呼べない（JSON-RPC のエラー）
    expect(mcp_tools(read_only)).not_to include("subject_list", "form_data_get", "data_listing")
    expect(mcp_call(read_only, "subject_list", { study: study.oid, site: "11" }).dig("error", "code")).to eq(-32_602)
  end

  describe "subject_list", urs: %w[URS-MCP-006 URS-MCP-008 URS-DAT-004] do
    it "施設か状態で絞った症例の一覧。起点の種類・フォームの数・同意撤回の印。読み取りは記録するが数えない" do
      result = mcp_call(token, "subject_list", { study: study.oid, site: "11" })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      expect(body).to include("total" => 2, "next_cursor" => nil)
      first, second = body["items"]
      expect(first).to include("subject" => "11-001", "site" => "11", "status" => "screening", "day_basis" => "fallback",
                               # 随時記録（LOG）は登録で先に開くため、最後に開いた Visit は SCR（2026-12-13）
                               "last_event" => { "event" => "SCR", "repeat" => 1 }, "forms_entered" => 4, "forms_missing" => 3,
                               "open_queries" => 0, "data_excluded" => false, "lock" => "none", "signed" => false, "forms_unsigned" => 4)
      expect(first["forms_sdv_pending"]).to be_a(Integer)
      expect(second).to include("subject" => "11-002", "status" => "screen_failed", "day_basis" => "none", "data_excluded" => true,
                                # 未入力は SCR の 4 つと、登録で開いた随時記録の有害事象・併用薬（2026-12-13）
                                "last_event" => { "event" => "SCR", "repeat" => 1 }, "forms_entered" => 1, "forms_missing" => 6)
      expect(body.to_json).not_to include(consent.iso8601)

      screening = mcp_call(token, "subject_list", { study: study.oid, status: "screening" })["structuredContent"]
      expect(screening["items"].map { _1["subject"] }).to eq(%w[11-001 12-001])
      page = mcp_call(token, "subject_list", { study: study.oid, status: "screening", page_size: 1 })["structuredContent"]
      expect(page["items"].map { _1["subject"] }).to eq(%w[11-001])
      rest = mcp_call(token, "subject_list", { study: study.oid, status: "screening", page_size: 1, cursor: page["next_cursor"] })
      expect(rest["structuredContent"]).to include("next_cursor" => nil)
      expect(rest.dig("structuredContent", "items").map { _1["subject"] }).to eq(%w[12-001])

      log = logs("subject_list").first
      expect(log).to have_attributes(channel: "mcp", actor_id: dm.id, filters: { "study" => study.oid, "site" => "11" },
                                     request_id: body["request_id"], user_agent: "claude-code/rspec")
      expect(log.returned).to eq("subject_ids" => subjects.first(2).map(&:id).sort, "forms" => [])
    end
  end

  describe "form_data_get", urs: %w[URS-MCP-007 URS-MCP-008 URS-AI-002 URS-AI-005] do
    it "相対日・識別情報の秘匿・未実施・コードと表示・伏せ字。削除した行は返さず、行番号は詰めない。実日付は返さない" do
      result = mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001" })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      expect(body).to include("subject" => "11-001", "day_basis" => "fallback", "next_cursor" => nil)
      expect(body).not_to have_key("data_excluded")
      forms = body["items"].index_by { "#{_1['event']}/#{_1['form']}" }
      expect(forms.keys).to eq(%w[SCR/IC SCR/DM SCR/VS LOG/AE])
      expect(forms["SCR/IC"]).to include("repeat" => 1, "status" => "complete", "lock" => "none", "signed" => false,
                                         "values" => { "DSSTDAT" => { "dy" => 1 } }, "rows" => {}, "open_queries" => [])
      expect(forms["SCR/DM"]["values"]).to eq("BRTHDAT" => { "masked" => true, "reason" => "identifiable" }, "AGE" => age,
                                              "SEX" => { "code" => "F", "decode" => "女性" })
      expect(forms["SCR/VS"]).to include("status" => "in_progress")
      expect(forms["SCR/VS"]["values"]).to eq("VSDAT" => { "dy" => dy(today) }, "SYSBP" => 120, "DIABP" => nil,
                                              "PULSE" => { "not_done" => true }, "WEIGHT" => 65.2)
      rows = forms["LOG/AE"]["rows"]["AE_MAIN"]
      expect(rows.map { _1["row"] }).to eq([ 2, 3 ])
      expect(rows.map { _1["status"] }).to eq(%w[in_progress in_progress]) # 行ごとの入力の状態（DS-05 決定 12）
      expect(rows.first["values"]).to include("AETERM" => "発熱（[日付]受診、カルテ [番号]）",
                                              "AESTDAT" => { "dy_min" => dy(Date.new(2026, 11, 1)), "dy_max" => dy(Date.new(2026, 11, 30)),
                                                             "precision" => "month" },
                                              "AETOXGR" => { "code" => 3, "decode" => "Grade 3" },
                                              "AEREL" => { "code" => "RELATED", "decode" => "関連あり" })
      expect(forms["LOG/AE"]["values"]).to eq({})
      expect(body.to_json).not_to include(consent.iso8601, today.iso8601, "1960", "頭痛", "1234567")

      log = logs("form_data_get").last
      expect(log.returned).to eq("subject_ids" => [ subjects[0].id ], "forms" => %w[SCR/IC SCR/DM SCR/VS LOG/AE], "subjects_today" => 1,
                                 "daily_warning" => false)
      expect(log.filters).to eq("study" => study.oid, "subject" => "11-001")
      expect(log.to_json).not_to include("発熱", "Grade")
    end

    it "フォーム・イベントで絞り、ページングする。同意撤回でデータを使わない症例は値を返さない。ない症例は NOT_FOUND" do
      vs = mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001", forms: %w[VS AE], events: %w[SCR] })
      expect(vs.dig("structuredContent", "items").map { _1["form"] }).to eq(%w[VS])

      page = mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001", page_size: 3 })["structuredContent"]
      expect(page["items"].map { _1["form"] }).to eq(%w[IC DM VS])
      rest = mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001", page_size: 3, cursor: page["next_cursor"] })
      expect(rest.dig("structuredContent", "items").map { _1["form"] }).to eq(%w[AE])
      other = mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001", page_size: 3, forms: %w[VS], cursor: page["next_cursor"] })
      expect(error_code(other)).to eq("INVALID_INPUT")

      excluded = mcp_call(token, "form_data_get", { study: study.oid, subject: "11-002" })
      expect(excluded["structuredContent"]).to include("subject" => "11-002", "data_excluded" => true, "items" => [], "day_basis" => "none")
      expect(logs("form_data_get").last.returned).to include("subject_ids" => [])

      expect(error_code(mcp_call(token, "form_data_get", { study: study.oid, subject: "11-999" }))).to eq("NOT_FOUND")
    end
  end

  describe "data_listing", urs: %w[URS-MCP-006 URS-MCP-007 URS-MCP-008] do
    it "1 フォームの症例横断の一覧。繰り返しグループは行ごと。where で行を絞る" do
      result = mcp_call(token, "data_listing", { study: study.oid, form: "AE", site: "11", items: %w[AETERM AETOXGR] })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      expect(body).to include("total" => 2, "next_cursor" => nil)
      expect(body["items"]).to eq([
        { "subject" => "11-001", "day_basis" => "fallback", "event" => "LOG", "repeat" => 1, "row" => 2,
          "values" => { "AETERM" => "発熱（[日付]受診、カルテ [番号]）", "AETOXGR" => { "code" => 3, "decode" => "Grade 3" } } },
        { "subject" => "11-001", "day_basis" => "fallback", "event" => "LOG", "repeat" => 1, "row" => 3,
          "values" => { "AETERM" => "悪心", "AETOXGR" => { "code" => 1, "decode" => "Grade 1" } } }
      ])

      high = mcp_call(token, "data_listing", { study: study.oid, form: "AE", site: "11", items: %w[AETOXGR], where: "AE.AETOXGR >= 3" })
      expect(high.dig("structuredContent", "items").map { _1["row"] }).to eq([ 2 ])
      expect(logs("data_listing").last).to have_attributes(filters: include("where" => "AE.AETOXGR >= 3", "form" => "AE"))
      expect(logs("data_listing").last.returned).to include("subject_ids" => [ subjects[0].id ], "forms" => %w[LOG/AE], "subjects_today" => 1)

      vs = mcp_call(token, "data_listing", { study: study.oid, form: "VS", events: %w[SCR], items: %w[VSDAT SYSBP], where: "VS.SYSBP > 100" })
      expect(vs.dig("structuredContent", "items")).to eq([ { "subject" => "11-001", "day_basis" => "fallback", "event" => "SCR", "repeat" => 1,
                                                             "values" => { "VSDAT" => { "dy" => dy(today) }, "SYSBP" => 120 } } ])
      site_vs = mcp_call(token, "data_listing", { study: study.oid, form: "VS", site: "11", items: %w[SYSBP] })["structuredContent"]
      expect(site_vs["items"].map { [ _1["subject"], _1["values"] ] }).to eq([ [ "11-001", { "SYSBP" => 120 } ] ]) # 11-002 は返さない
      none = mcp_call(token, "data_listing", { study: study.oid, form: "VS", subjects: %w[11-002 12-001] })
      expect(none["structuredContent"]).to include("total" => 0, "items" => [])
    end

    it "where で使えるのは、このフォームの、値をそのまま返す数値・選択肢・時刻の項目だけ（伏せた値・実日付を探らせない）" do
      bad = {
        "AE.AETERM == '頭痛'" => "AE.AETERM",                   # 自由記載（伏せ字・削除した行の値を探れる）
        "AE.AESTDAT > '2026-11'" => "AE.AESTDAT",               # 日付（実日付を探れる）
        "VS.SYSBP > 100" => "VS.SYSBP",                         # ほかのフォーム
        "SYS.ENRLDT == '2026-12-01'" => "SYS.ENRLDT",
        "AE.AETOXGR@LOG >= 3" => "AE.AETOXGR@LOG"
      }
      bad.each do |where, ref|
        result = mcp_call(token, "data_listing", { study: study.oid, form: "AE", site: "11", where: })
        expect(error_code(result)).to eq("INVALID_INPUT"), where
        expect(result.dig("structuredContent", "error", "message")).to include(ref)
      end
      masked = mcp_call(token, "data_listing", { study: study.oid, form: "DM", site: "11", where: "DM.BRTHDAT == '1960-05-10'" })
      expect(error_code(masked)).to eq("INVALID_INPUT")
      expect(error_code(mcp_call(token, "data_listing", { study: study.oid, form: "AE", site: "11", where: "AE.AETOXGR >=" }))).to eq("INVALID_INPUT")
      expect(error_code(mcp_call(token, "data_listing", { study: study.oid, form: "AE", site: "11", items: %w[NOPE] }))).to eq("INVALID_INPUT")
      expect(error_code(mcp_call(token, "data_listing", { study: study.oid, form: "ZZ", site: "11" }))).to eq("NOT_FOUND")
      expect(logs("data_listing")).to eq([]) # 拒否した呼び出しは値を返していない
    end
  end

  describe "権限", urs: %w[URS-USR-003 URS-MCP-002] do
    it "data.read_ai のないロール（CRC）にはツールが見えず、呼べない" do
      crc_token = issue_mcp_token!(crc, scopes: "edc.read edc.data")
      expect(mcp_tools(crc_token)).not_to include("subject_list", "form_data_get", "data_listing")
      expect(mcp_call(crc_token, "form_data_get", { study: study.oid, subject: "11-001" }).dig("error", "code")).to eq(-32_602)
    end
  end

  describe "試験ごとの AI への受け渡し（study.ai.enabled。DS-08 16 章 No.4）", urs: %w[URS-MCP-004] do
    it "今の版の study.ai.enabled が false の試験では、臨床データを返すツールを使えない（試験定義のツールは使える）" do
      yaml = mutate_yaml(read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").order(:seq).last.spec_yaml }) do |spec|
        spec["study"]["ai"]["enabled"] = false
      end
      base = read_scope(study) { StudyVersion.latest_draft(study.id).seq }
      deploy_uat!(dm, study, apply_spec!(web_ctx(dm), study, yaml, base:, reason: "AI への受け渡しを止める"))

      result = mcp_call(token, "subject_list", { study: study.oid, site: "11" })
      expect(error_code(result)).to eq("PERMISSION_DENIED")
      expect(result.dig("structuredContent", "error", "message")).to eq(I18n.t("mcp.errors.ai_disabled", study: study.oid, locale: :ja))
      expect(error_code(mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001" }))).to eq("PERMISSION_DENIED")
      expect(logs("subject_list")).to eq([]) # 読まなかったので記録もない
      expect(mcp_call(token, "study_get", { study: study.oid })["isError"]).to be_falsey
    end
  end

  describe "1 日の読み取り数の警告（DS-08 7 章、決定 2）", urs: %w[URS-AI-006 URS-MCP-008] do
    it "目安を初めて超えたら、読み取りは止めず、警告を記録して試験の管理者に 1 回だけ知らせる（症例番号は書かない）" do
      setup_scope([ study.id ]) { Study.where(id: study.id).update_all(mcp_daily_read_warn: 1) }
      lead = create_user!
      grant!(lead, spec_role(study, "LEAD_DM"))
      ActionMailer::Base.deliveries.clear

      expect(mcp_call(token, "form_data_get", { study: study.oid, subject: "11-001", forms: %w[IC] })["isError"]).to be_falsey
      expect(new_mails).to eq([])
      mcp_call(token, "subject_list", { study: study.oid, site: "12" }) # 一覧は数えない
      third = mcp_call(token, "data_listing", { study: study.oid, form: "VS", site: "11" }) # 11-001 は同じ日に読んだ症例
      expect(third["isError"]).to be_falsey
      expect(new_mails).to eq([])

      other = staff!(study, "CRC", site_b.site_id) # 12-001 にフォームの記録を作る
      scr = open_event!(web_ctx(other), study, subjects[2], "SCR")
      save_form!(web_ctx(other), study, scr, "VS", main("VS_MAIN", "SYSBP" => v("110")))
      over = mcp_call(token, "data_listing", { study: study.oid, form: "VS", events: %w[SCR] })
      expect(over.dig("structuredContent", "items").size).to eq(2) # 止めない
      mails = new_mails
      expect(mails.map { _1[:to] }).to eq([ lead.email ])
      expect(mails.first[:subject]).to include(study.oid)
      expect(mails.first[:body]).to include(dm.login, "2 例", "1 例")
      expect(mails.first[:body]).not_to include("11-001", "12-001")

      warning = access_logs(study_id: study.id).select { _1.event == "mcp_read_warning" }
      expect(warning.map(&:returned)).to match([ include("subjects_today" => 2, "threshold" => 1) ])
      mcp_call(token, "form_data_get", { study: study.oid, subject: "12-001" })
      expect(new_mails).to eq([]) # 1 日 1 回
      expect(logs("form_data_get").last.returned).to include("subjects_today" => 2, "daily_warning" => true)
    end
  end
end
