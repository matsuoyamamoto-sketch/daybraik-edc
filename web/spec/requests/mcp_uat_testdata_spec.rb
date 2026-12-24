# frozen_string_literal: true

require "rails_helper"

# MCP の UAT のテストデータ（DS-05 11 章、DS-08 6 章）: uat_testdata_plan・uat_testdata_apply。
# UAT（開発は UAT と同じ）のテスト症例（TEST-…）に限り、MCP から値を入れられる（URS-DAT-006 の例外）。本番では公開せず、DB も拒む
RSpec.describe "MCP の UAT のテストデータ", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] } # spec の DM（uat.test・data.read_ai を持つ）
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:token) { issue_mcp_token!(dm, scopes: "edc.read edc.build edc.data") }

  before { https! }

  let(:subjects) do
    [ { "subject" => "TEST-001", "site" => "11", "system_values" => { "SYS.ENRLDT" => "2027-01-05", "SYS.RANDDT" => "2027-01-10" },
        "visits" => [
          { "event" => "SCR", "forms" => [ { "form" => "IC", "values" => { "DSSTDAT" => "2027-01-03" } },
                                           { "form" => "VS", "values" => { "VSDAT" => "2027-01-05", "SYSBP" => 120, "WEIGHT" => "65.2" } } ] },
          { "event" => "LOG", "forms" => [ { "form" => "AE", "rows" => { "AE_MAIN" => [
            { "AETERM" => "頭痛", "AESTDAT" => "2027-01", "AEONGO" => "Y", "AETOXGR" => 3, "AESER" => "N", "AEREL" => "RELATED" }
          ] } } ] }
        ],
        "expect" => { "EC.VS.001" => "pass" } },
      { "subject" => "TEST-002", "site" => "11", "visits" => [] } ]
  end

  def plan!(subjects = self.subjects, mode: "append", who: token)
    mcp_call(who, "uat_testdata_plan", { study: study.oid, mode:, subjects: })
  end

  def apply!(plan, who: token, digest: nil)
    mcp_call(who, "uat_testdata_apply", { study: study.oid, plan_id: plan["plan_id"], plan_digest: digest || plan["plan_digest"] })
  end

  def test_subjects = read_scope(study) { Subject.where(study_id: study.id, is_test: true).order(:subject_no).to_a }

  def plan_row(number) = read_scope(study) { McpPlan.find_by(study_id: study.id, number:) }

  describe "plan と apply", urs: %w[URS-MCP-004 URS-MCP-005 URS-DAT-006 URS-DAT-008] do
    it "plan では何も書かず、apply でテスト症例・Visit・値を入れる。値の発生源は test_data、記録は経路 mcp・AI 支援・plan の ID" do
      result = plan!
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      plan = body["plan"]
      expect(plan).to include("applicable" => true, "effect" => "direct")
      expect(body["summary"]).to eq("subjects" => 2, "forms" => 3, "values" => 10, "replaced_subjects" => 0)
      expect(body["rejected"]).to eq([])
      expect(test_subjects).to eq([])
      expect(plan_row(plan["plan_id"]).input["subjects"].first["expect"]).to eq("EC.VS.001" => "pass") # uat_check_run が使う

      applied = apply!(plan)
      expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
      expect(applied["structuredContent"]).to include("effect" => "direct", "ref" => plan["plan_id"])
      first, second = test_subjects
      expect(first).to have_attributes(subject_no: "TEST-001", is_test: true, status: "randomized", enrolled_on: Date.new(2027, 1, 5),
                                       randomized_on: Date.new(2027, 1, 10), study_site_id: site.id)
      expect(second).to have_attributes(subject_no: "TEST-002", status: "screening")
      # 随時記録（種類が log の Visit）は入力になくても開く（画面の登録と同じ。2026-12-13）。入力にあれば 2 回目は開かない
      opened = read_scope(study) { EventInstance.where(study_id: study.id).pluck(:subject_id, :event_oid, :repeat_no) }
      expect(opened).to contain_exactly([ first.id, "SCR", 1 ], [ first.id, "LOG", 1 ], [ second.id, "LOG", 1 ])
      values = read_scope(study) { ItemDatum.where(study_id: study.id).pluck(:item_oid, :value, :source) }
      expect(values).to include([ "SYSBP", "120", "test_data" ], [ "WEIGHT", "65.2", "test_data" ], [ "AETERM", "頭痛", "test_data" ])
      expect(values.map(&:last).uniq).to eq(%w[test_data])

      request_id = applied.dig("structuredContent", "request_id")
      events = audit_events(study.id, request_id:)
      expect(events.map(&:action)).to include("subject.register", "event_instance.open", "form_instance.create", "item_data.create",
                                              "uat_testdata.apply")
      expect(events).to all(have_attributes(channel: "mcp", origin: "ai_assisted", mcp_plan_id: plan["plan_id"]))
      expect(events.last.new_value).to include("mode" => "append", "purged" => 0, "plan_id" => plan["plan_id"])
      expect(error_code(apply!(plan))).to eq("PLAN_ALREADY_APPLIED")

      # 入れた値は AI ビューで読める（起点は割付日）
      data = mcp_call(token, "form_data_get", { study: study.oid, subject: "TEST-001", forms: %w[VS] })["structuredContent"]
      expect(data["day_basis"]).to eq("reference")
      expect(data["items"].first["values"]).to include("VSDAT" => { "dy" => -5 }, "SYSBP" => 120)
    end

    it "append で同じ番号は plan のエラー（PLAN_NOT_APPLICABLE）。replace はテスト症例だけを消して入れ直す（本当の症例は残る）" do
      apply!(plan!["structuredContent"]["plan"])
      crc = staff!(study, "CRC", site.site_id)
      real = register!(web_ctx(crc), study, site)

      again = plan!(subjects.first(1))["structuredContent"]
      expect(again["plan"]["applicable"]).to be(false)
      expect(again["plan"]["validation"]["errors"].map { _1["path"] }).to eq([ "subjects[0].subject" ])
      expect(error_code(apply!(again["plan"]))).to eq("PLAN_NOT_APPLICABLE")

      replace = plan!(subjects.first(1), mode: "replace")["structuredContent"]
      expect(replace["summary"]).to include("subjects" => 1, "replaced_subjects" => 2)
      applied = apply!(replace["plan"])
      expect(applied["isError"]).to be_falsey, applied.inspect[0, 1500]
      expect(test_subjects.map(&:subject_no)).to eq(%w[TEST-001])
      expect(subject_of(study, real)).to have_attributes(subject_no: "11-001", is_test: false)
      purge = audit_events(study.id, request_id: applied.dig("structuredContent", "request_id")).find { _1.action == "subject.uat_purge" }
      expect(purge.new_value).to include("subjects" => 2)
    end

    it "保存できない値・構成の誤りは rejected と validation に出し、applicable false" do
      bad = [
        { "subject" => "TEST-010", "site" => "11", "system_values" => { "SYS.ENRLDT" => "2027-01-10", "SYS.RANDDT" => "2027-01-05" },
          "visits" => [] },
        { "subject" => "TEST-011", "site" => "99", "visits" => [] },
        { "subject" => "TEST-012", "site" => "11",
          "visits" => [ { "event" => "SCR", "repeat" => 2, "forms" => [] },
                        { "event" => "NOPE", "forms" => [] },
                        { "event" => "SCR", "forms" => [ { "form" => "VS", "values" => { "SYSBP" => "abc", "NOPE" => "1" } },
                                                         { "form" => "DM", "values" => { "AGE" => 50 } },
                                                         { "form" => "AE" } ] },
                        { "event" => "LOG", "forms" => [ { "form" => "AE", "values" => { "AETERM" => "頭痛" },
                                                           "rows" => { "AE_MAIN" => [ { "AETOXGR" => 9 } ] } } ] } ] }
      ]
      body = plan!(bad)["structuredContent"]
      expect(body["plan"]["applicable"]).to be(false)
      expect(body["rejected"].map { _1["at"] }).to contain_exactly(
        "TEST-012/SCR#1/VS.SYSBP", "TEST-012/SCR#1/VS.NOPE", "TEST-012/SCR#1/DM.AGE", "TEST-012/LOG#1/AE.AETERM",
        "TEST-012/LOG#1/AE.AE_MAIN[1].AETOXGR"
      )
      expect(body["rejected"].find { _1["at"].end_with?("SYSBP") }["reason"]).to eq(I18n.t("data_capture.errors.not_integer"))
      paths = body["plan"]["validation"]["errors"].map { _1["path"] }
      expect(paths).to include("subjects[0].system_values.SYS.RANDDT", "subjects[1].site", "subjects[2].visits[0].repeat",
                               "subjects[2].visits[1].event", "subjects[2].visits[2].forms[2].form")
      expect(test_subjects).to eq([])
    end

    it "ほかのフォームの値で決まる誤り（表示条件で隠れる項目の値）は apply で INVALID_INPUT。何も入れず、plan は未適用のまま" do
      ae = { "AETERM" => "頭痛", "AESTDAT" => "2027-01", "AEONGO" => "Y", "AEENDAT" => "2027-01", "AETOXGR" => 1, "AESER" => "N",
             "AEREL" => "RELATED" }
      input = [ { "subject" => "TEST-020", "site" => "11", "visits" => [ { "event" => "LOG", "forms" => [ { "form" => "AE", "rows" => { "AE_MAIN" => [ ae ] } } ] } ] } ]
      plan = plan!(input)["structuredContent"]["plan"]
      expect(plan["applicable"]).to be(true)
      result = apply!(plan)
      expect(error_code(result)).to eq("INVALID_INPUT")
      expect(result.dig("structuredContent", "error", "message")).to include("TEST-020/LOG#1/AE")
      expect(test_subjects).to eq([])
      expect(plan_row(plan["plan_id"]).applied_at).to be_nil
    end

    it "plan の後にテスト症例・施設が変われば PLAN_STALE（plan は未適用のまま）" do
      first = plan!(subjects.first(1))["structuredContent"]["plan"]
      second = plan!(subjects.first(1))["structuredContent"]["plan"]
      expect(apply!(first)["isError"]).to be_falsey
      expect(error_code(apply!(second))).to eq("PLAN_STALE")
      expect(plan_row(second["plan_id"]).applied_at).to be_nil

      third = plan!(subjects.last(1))["structuredContent"]["plan"]
      apply_bulk!(web_ctx(dm), study, [ { "site" => "11", "timezone" => "Asia/Seoul" } ]) # 施設の属性の変更（エラーにはならない）
      expect(error_code(apply!(third))).to eq("PLAN_STALE")
      expect(test_subjects.map(&:subject_no)).to eq(%w[TEST-001])
    end
  end

  describe "権限と環境", urs: %w[URS-MCP-004 URS-DAT-006] do
    it "uat.test のないロールには見えない。本番ではツールを公開せず、DB もテスト症例を作らせない" do
      crc = staff!(study, "CRC", site.site_id)
      expect(mcp_tools(issue_mcp_token!(crc, scopes: "edc.read edc.build"))).not_to include("uat_testdata_plan", "uat_testdata_apply")
      expect(mcp_tools(token)).to include("uat_testdata_plan", "uat_testdata_apply")

      with_edc_env("production") do
        expect(mcp_tools(token)).not_to include("uat_testdata_plan", "uat_testdata_apply")
        expect do
          Db::Scope.write(mcp_ctx(dm), studies: [ study.id ]) do
            ApplicationRecord.lease_connection.select_value(
              "INSERT INTO subjects (study_id, study_site_id, subject_no, is_test) VALUES ($1, $2, 'TEST-900', true) RETURNING id",
              "spec", [ study.id, site.id ]
            )
          end
        end.to raise_error(ActiveRecord::StatementInvalid, /UAT でだけ/)
      end
    end

    it "テストデータのサービスは、MCP の確かめとは別に uat.test を求める（施設の担当は登録の権限があっても入れられない）" do
      crc = staff!(study, "CRC", site.site_id)
      input = { "mode" => "append", "subjects" => [ { "subject" => "TEST-050", "site" => "11", "visits" => [] } ] }
      digest = read_scope(study) { DataCapture::TestData.plan(study_id: study.id, input:).digest }
      result = DataCapture::TestData::Apply.call(web_ctx(crc), study: study.id, input:, plan_digest: digest, plan_id: nil)
      expect(result.code).to eq(:PERMISSION_DENIED)
      expect(test_subjects).to eq([])
    end

    it "画面の保存（SaveForm）はテスト症例の値を test_data にできず、MCP の保存はテスト症例でない症例に書けない" do
      crc = staff!(study, "CRC", site.site_id)
      real = register!(web_ctx(crc), study, site)
      ei = open_event!(web_ctx(crc), study, real, "SCR")
      result = Db::Scope.write(mcp_ctx(dm), studies: [ study.id ]) do
        DataCapture::SaveForm.call_in_scope(mcp_ctx(dm), study: study.id, event_instance: ei, form_oid: "VS", lock_version: nil,
                                                         rows: { "VS_MAIN" => [ { "row_no" => 1, "values" => { "SYSBP" => { "value" => "120" } } } ] },
                                                         test_data: true)
      rescue ServiceError => e
        e.code
      end
      expect(result).to eq(:PERMISSION_DENIED)
    end
  end
end
