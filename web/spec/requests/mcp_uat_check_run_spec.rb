# frozen_string_literal: true

require "rails_helper"

# MCP の uat_check_run（DS-06 8 章）: UAT のテスト症例でチェックを試し、uat_testdata_plan の expect と照合する。
# クエリは出さず check_results も書かない。試行は check_runs（uat_trial）と check_trial_results に残し、続きのページはその記録から読む
RSpec.describe "MCP の uat_check_run", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:token) { issue_mcp_token!(dm, scopes: "edc.read edc.build edc.data") }

  before { https! }

  def vs(sysbp) = { "form" => "VS", "values" => { "VSDAT" => "2027-01-05", "SYSBP" => sysbp } }

  let(:subjects) do
    [ { "subject" => "TEST-001", "site" => "11",
        "visits" => [ { "event" => "SCR", "forms" => [ vs(230) ] }, { "event" => "W4", "forms" => [ vs(120) ] } ],
        "expect" => { "EC.VS.001" => "fail", "EC.VS.002" => "pass", "EC.AE.001" => "pass" } },
      { "subject" => "TEST-002", "site" => "11", "visits" => [ { "event" => "SCR", "forms" => [ vs(120) ] } ],
        "expect" => { "EC.VS.001" => "fail" } } ]
  end

  def load_test_data!
    plan = mcp_call(token, "uat_testdata_plan", { study: study.oid, mode: "append", subjects: })["structuredContent"]["plan"]
    result = mcp_call(token, "uat_testdata_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: plan["plan_digest"] })
    raise result.inspect[0, 1500] if result["isError"]
  end

  def count(table) = read_scope(study) { sql_value("SELECT count(*) FROM #{table} WHERE study_id = $1", study.id).to_i }

  describe "試行と照合", urs: %w[URS-EC-005 URS-MCP-003 URS-MCP-004] do
    it "テスト症例を評価して期待と照合し、続きのページは試行の記録から読む。クエリ・判定の記録は作らない" do
      crc_ctx = web_ctx(staff!(study, "CRC", site.site_id))
      real = register!(crc_ctx, study, site) # テスト症例でない症例（11-001）は試行に入れない
      save_form!(crc_ctx, study, open_event!(crc_ctx, study, real, "SCR"), "VS",
                 { "VS_MAIN" => [ { "row_no" => 1, "values" => { "VSDAT" => v("2026-12-01"), "SYSBP" => v("230") } } ] })
      load_test_data!
      results_before = count("check_results")

      first = mcp_call(token, "uat_check_run", { study: study.oid, checks: %w[EC.VS.001 EC.VS.002 EC.AE.001], page_size: 2 })
      expect(first["isError"]).to be_falsey, first.inspect[0, 1500]
      body = first["structuredContent"]
      expect(body["summary"]).to eq("evaluated" => 6, "fail" => 1, "mismatches" => 3,
                                    "not_evaluated" => [ { "subject" => "TEST-001", "check" => "EC.AE.001", "expected" => "pass" } ])
      expect(body["spec_revision"]).to eq(1)
      # TEST-001: SCR は fail（期待 fail に一致）、W4 の pass は期待を記録しない。EC.VS.002 は DIABP がなく skip（期待 pass と不一致）
      expect(body["items"]).to eq([
        { "subject" => "TEST-001", "event" => "SCR", "repeat" => 1, "row" => 1, "check" => "EC.VS.001", "outcome" => "fail",
          "expected" => "fail", "mismatch" => false, "message" => "収縮期血圧が想定範囲（80-200 mmHg）外です。ご確認ください。" },
        { "subject" => "TEST-001", "event" => "W4", "repeat" => 1, "row" => 1, "check" => "EC.VS.001", "outcome" => "pass", "mismatch" => false }
      ])
      second = mcp_call(token, "uat_check_run", { study: study.oid, checks: %w[EC.VS.001 EC.VS.002 EC.AE.001], page_size: 2,
                                                  cursor: body["next_cursor"] })["structuredContent"]
      expect(second["items"].map { [ _1["subject"], _1["event"], _1["check"], _1["outcome"], _1["expected"] ] })
        .to eq([ [ "TEST-001", "SCR", "EC.VS.002", "skip", "pass" ], [ "TEST-001", "W4", "EC.VS.002", "skip", "pass" ] ])
      expect(second["summary"]).not_to have_key("not_evaluated")
      third = mcp_call(token, "uat_check_run", { study: study.oid, checks: %w[EC.VS.001 EC.VS.002 EC.AE.001], page_size: 2,
                                                 cursor: second["next_cursor"] })["structuredContent"]
      expect(third["items"].map { [ _1["subject"], _1["check"], _1["outcome"], _1["expected"], _1["mismatch"] ] })
        .to eq([ [ "TEST-002", "EC.VS.001", "pass", "fail", true ], [ "TEST-002", "EC.VS.002", "skip", nil, false ] ])
      expect(third["next_cursor"]).to be_nil

      # 条件を変えた cursor は使えない
      other = mcp_call(token, "uat_check_run", { study: study.oid, page_size: 2, cursor: body["next_cursor"] })
      expect(error_code(other)).to eq("INVALID_INPUT")

      expect(count("check_runs")).to eq(1)
      expect(count("check_trial_results")).to eq(6)
      expect(count("check_results")).to eq(results_before)
      expect(count("queries")).to eq(0)
      run = read_scope(study) { ApplicationRecord.lease_connection.select_all("SELECT * FROM check_runs WHERE study_id = $1", "spec", [ study.id ]).first }
      expect(run).to include("kind" => "uat_trial", "status" => "done", "channel" => "mcp", "requested_by" => dm.id, "subjects_total" => 2,
                             "evaluated" => 6, "fails" => 1, "mismatches" => 3)
      audits = audit_events(study.id).select { _1.target_type == "check_run" }
      expect(audits.map { [ _1.action, _1.channel, _1.mcp_plan_id ] }).to eq([ [ "check_run.request", "mcp", nil ], [ "check_run.finish", "mcp", nil ] ])
    end

    it "期待だけで絞り、テスト症例・チェックの誤りは INVALID_INPUT。テスト症例がなければ評価 0 件" do
      empty = mcp_call(token, "uat_check_run", { study: study.oid })
      expect(empty["structuredContent"]["summary"]).to include("evaluated" => 0, "mismatches" => 0)

      load_test_data!
      only = mcp_call(token, "uat_check_run", { study: study.oid, subjects: %w[TEST-002], only_mismatches: true })["structuredContent"]
      expect(only["items"].map { [ _1["subject"], _1["check"], _1["mismatch"] ] }).to eq([ [ "TEST-002", "EC.VS.001", true ] ])

      # バッチだけのチェック（保存では評価しない）を試しても、判定の記録は作らない
      batch_only = mcp_call(token, "uat_check_run", { study: study.oid, checks: %w[EC.VS.003] })["structuredContent"]
      expect(batch_only["summary"]["evaluated"]).to eq(3)
      expect(read_scope(study) { sql_value("SELECT count(*) FROM check_results WHERE study_id = $1 AND check_oid = 'EC.VS.003'", study.id) }.to_i).to eq(0)

      expect(error_code(mcp_call(token, "uat_check_run", { study: study.oid, subjects: %w[TEST-999] }))).to eq("INVALID_INPUT")
      expect(error_code(mcp_call(token, "uat_check_run", { study: study.oid, checks: %w[EC.XX.001] }))).to eq("INVALID_INPUT")
    end

    it "uat.test のないロールには見えない。本番ではツールを公開しない" do
      crc = staff!(study, "CRC", site.site_id)
      expect(mcp_tools(issue_mcp_token!(crc, scopes: "edc.read edc.build"))).not_to include("uat_check_run")
      expect(mcp_tools(token)).to include("uat_check_run")

      with_edc_env("production") do
        expect(mcp_tools(token)).not_to include("uat_check_run")
        result = mcp_call(token, "uat_check_run", { study: study.oid }) # 公開していないツールは呼べない（JSON-RPC のエラー）
        expect(result["error"] || result.dig("structuredContent", "error")).to be_present
        # DB が本番の試行を拒むことは DDL のテスト（07_edit_checks_test.sql）で確かめる
      end
    end
  end
end
