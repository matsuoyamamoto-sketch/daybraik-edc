# frozen_string_literal: true

require "rails_helper"

# MCP のクエリのツール（DS-07 7.1・10・12 章、MCP 設計書 4.1 G）: query_draft_plan・query_draft_apply・query_draft_list、
# query_list・query_stats、deviation_list。下書きは承認待ちに入れるだけで、施設へは出さない（URS-QRY-003）
RSpec.describe "MCP のクエリのツール", type: :request do
  # EC.VS.001 を逸脱のチェックにし、同意撤回の症例のデータを使わない試験（study.subjects.withdrawal_data: exclude）
  let!(:world) do
    uat_study! do |spec|
      spec["edit_checks"].find { _1["oid"] == "EC.VS.001" }["deviation"] = true
      (spec["study"]["subjects"] ||= {})["withdrawal_data"] = "exclude"
    end
  end
  let(:study) { world[0] }
  let(:dm) { world[1] } # spec の DM（query.draft・query.approve_draft・data.read_ai を持つ。施設を限らない）
  let!(:site_a) { enrolling_site!(study, dm, "11") }
  let!(:site_b) { enrolling_site!(study, dm, "12") }
  let(:crc) { staff!(study, "CRC", site_a.site_id) }
  let(:token) { issue_mcp_token!(dm, scopes: "edc.read edc.data edc.query") }

  before { https! }

  def vs(values) = { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }

  # 11-001: VS（収縮期血圧 120・拡張期血圧 80）。11-002: VS（収縮期血圧 230、入力完了でシステムクエリ）。12-001: 施設 12 で 11-002 と同じ
  let!(:subjects) do
    ctx = web_ctx(crc)
    s1 = register!(ctx, study, site_a)
    e1 = open_event!(ctx, study, s1, "SCR")
    save_form!(ctx, study, e1, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("120"), "DIABP" => v("80")))
    s2 = register!(ctx, study, site_a)
    e2 = open_event!(ctx, study, s2, "SCR")
    save_form!(ctx, study, e2, "VS", vs("VSDAT" => v("2026-12-01"), "SYSBP" => v("230")), complete: true)
    crc_b = staff!(study, "CRC", site_b.site_id)
    s3 = register!(web_ctx(crc_b), study, site_b)
    save_form!(web_ctx(crc_b), study, open_event!(web_ctx(crc_b), study, s3, "SCR"), "VS", vs("VSDAT" => v("2026-12-02"), "SYSBP" => v("230")),
               complete: true)
    { s1:, e1:, s2:, e2:, s3: }
  end

  def point(subject, item, form: "VS", event: "SCR") = { subject:, event:, form:, item: }

  def draft(subject, item, text, seen: { "SYSBP" => 120 }, **extra)
    { target: point(subject, item), text: { ja: text }, reason: "拡張期血圧と収縮期血圧の差が小さく、転記の誤りの可能性がある。",
      evidence: seen.map { |i, val| { point: point(subject, i), value_seen: val } }, **extra }
  end

  def plan!(drafts)
    result = mcp_call(token, "query_draft_plan", { study: study.oid, drafts: })
    expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
    result["structuredContent"]
  end

  def drafts = read_scope(study) { QueryDraft.where(study_id: study.id).order(:id).to_a }

  describe "query_draft_plan・query_draft_apply", urs: %w[URS-QRY-003 URS-QRY-004 URS-QRY-007 URS-QRY-008] do
    it "対象・根拠・未解決のクエリ・文面を確かめて除外し、受け付けたものだけを承認待ちに登録する（施設へは出さない）" do
      s2 = subject_of(study, subjects[:s2])
      call!(Subjects::ChangeStatus, web_ctx(crc), study:, subject: s2, lock_version: s2.lock_version, to: "screen_failed",
                                                  date: s2.enrolled_on.iso8601, consent_withdrawn_on: s2.enrolled_on.iso8601, reason: "同意撤回")
      # 日付は施設の今日（登録日）。Date.current（UTC）だと日本時間の 0〜9 時に登録日より前になって落ちていた（2026-12-13 に直した）
      manual = call!(Queries::Raise, web_ctx(dm), study:, form_instance: form_instance(study, subjects[:e1], "VS"), group: "VS_MAIN", row: 1,
                                                  item: "VSDAT", text: "測定日をご確認ください。")
      body = plan!([
        draft("11-001", "DIABP", "拡張期血圧の値をご確認ください。", seen: { "SYSBP" => 120, "DIABP" => 80 }, priority: "high"),
        draft("99-999", "SYSBP", "収縮期血圧をご確認ください。"),                                    # 症例がない
        draft("11-001", "SYSBP", "収縮期血圧をご確認ください。", seen: { "SYSBP" => 999 }),          # 読んだ値と今の値が違う
        draft("11-001", "VSDAT", "測定日をご確認ください。"),                                        # 未解決の手動クエリがある
        draft("11-001", "DIABP", "同じ項目をもう一度。"),                                            # 同じ plan の前の下書きと同じ項目
        draft("11-001", "SYSBP", "Day 8 の値をご確認ください。"),                                    # 相対日
        draft("11-001", "SYSBP", "2026年12月1日の値をご確認ください。"),                             # 実日付
        draft("11-001", "SYSBP", "プラセボ群として妥当ですか。"),                                    # 盲検語（二重盲検）
        draft("11-001", "WEIGHT", "体重をご確認ください。", seen: { "WEIGHT" => nil }),              # 値がない項目にも出せる
        draft("11-002", "DIABP", "拡張期血圧をご確認ください。", seen: { "SYSBP" => 230 })           # 同意撤回でデータを使わない症例
      ])
      expect(body["summary"]).to eq("accepted" => 2, "excluded" => 8, "by_form" => { "VS" => 2 })
      expect(body["excluded"].map { [ _1["index"], _1["reason"] ] }).to eq(
        [ [ 1, "target_not_found" ], [ 2, "evidence_changed" ], [ 3, "open_query_exists" ], [ 4, "open_query_exists" ],
          [ 5, "day_in_text" ], [ 6, "real_date_in_text" ], [ 7, "blinded_term" ], [ 9, "target_not_found" ] ]
      )
      expect(body["excluded"].last["detail"]).to eq(I18n.t("queries.drafts.plan.excluded_subject", locale: :ja))
      expect(body["plan"]).to include("applicable" => true, "effect" => "draft")
      expect(drafts).to be_empty # plan では何も変えない

      result = mcp_call(token, "query_draft_apply", { study: study.oid, plan_id: body["plan"]["plan_id"], plan_digest: body["plan"]["plan_digest"] })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      expect(result["structuredContent"]).to include("effect" => "draft", "ref" => body["plan"]["plan_id"],
                                                     "approval_url" => end_with(query_drafts_path(study.id)))
      first, second = drafts
      fi = form_instance(study, subjects[:e1], "VS")
      expect(first).to have_attributes(status: "pending", item_oid: "DIABP", group_oid: "VS_MAIN", row_no: 1, priority: "high",
                                       created_by: dm.id, mcp_plan_id: body["plan"]["plan_id"], text: { "ja" => "拡張期血圧の値をご確認ください。" })
      expect(first.evidence_versions).to eq([ { "fi" => fi.id, "g" => "VS_MAIN", "r" => 1, "i" => "SYSBP", "v" => 1 },
                                             { "fi" => fi.id, "g" => "VS_MAIN", "r" => 1, "i" => "DIABP", "v" => 1 } ])
      expect(second).to have_attributes(item_oid: "WEIGHT", evidence_versions: [ include("i" => "WEIGHT", "v" => 0) ])
      expect(read_scope(study) { Query.where(study_id: study.id, origin: "ai_draft").count }).to eq(0) # 施設へは出していない
      actions = audit_events(study.id).select { _1.target_type == "query_draft" }.map(&:action)
      expect(actions).to eq(%w[query_draft.create query_draft.create])
    end

    it "plan の後に根拠の値が変われば apply は PLAN_STALE で、何も登録しない。受け付けたものがなければ applicable: false" do
      body = plan!([ draft("11-001", "DIABP", "拡張期血圧の値をご確認ください。") ])
      save_form!(web_ctx(crc), study, subjects[:e1], "VS", vs("SYSBP" => v("125", reason: "転記の誤り")))
      result = mcp_call(token, "query_draft_apply", { study: study.oid, plan_id: body["plan"]["plan_id"], plan_digest: body["plan"]["plan_digest"] })
      expect(error_code(result)).to eq("PLAN_STALE")
      expect(drafts).to be_empty

      none = plan!([ draft("11-001", "SYSBP", "Day 3 の値") ])
      expect(none["plan"]["applicable"]).to be(false)
    end

    it "query.draft のないロール（モニター）は使えない（AI の下書きの権限がないため、MCP のツールがすべて見えない。DS-08 決定 12）" do
      monitor = staff!(study, "MONITOR")
      other = issue_mcp_token!(monitor, scopes: "edc.query")
      expect(mcp_tools(other)).to eq([])
    end
  end

  describe "query_draft_list", urs: %w[URS-QRY-005] do
    it "承認の状況と採用率。既定は自分が作ったものだけ。却下の理由は伏せ字をかける" do
      body = plan!([ draft("11-001", "DIABP", "拡張期血圧の値をご確認ください。"), draft("11-001", "WEIGHT", "体重をご確認ください。", seen: { "WEIGHT" => nil }) ])
      mcp_call(token, "query_draft_apply", { study: study.oid, plan_id: body["plan"]["plan_id"], plan_digest: body["plan"]["plan_digest"] })
      first, second = drafts
      call!(Queries::Drafts::Approve, web_ctx(dm), study:, draft: first)
      call!(Queries::Drafts::Reject, web_ctx(dm), study:, draft: second, reason: "2026年12月1日の記録で確認済み（カルテ 1234567）")

      result = mcp_call(token, "query_draft_list", { study: study.oid })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      list = result["structuredContent"]
      expect(list["stats"]).to include("pending" => 0, "approved" => 1, "rejected" => 1, "adoption_rate" => 0.5)
      approved, rejected = list["items"]
      query = read_scope(study) { Query.find_by!(study_id: study.id, approved_draft_id: first.id) }
      expect(approved).to include("draft_id" => first.number, "status" => "approved", "query_id" => query.number,
                                  "target" => { "subject" => "11-001", "event" => "SCR", "repeat" => 1, "form" => "VS", "item" => "DIABP", "row" => 1 })
      expect(rejected).to include("status" => "rejected", "reject_reason" => "[日付]の記録で確認済み（カルテ [番号]）")

      other = issue_mcp_token!(staff!(study, "DM"), scopes: "edc.query")
      expect(mcp_call(other, "query_draft_list", { study: study.oid })["structuredContent"]["items"]).to eq([]) # 自分が作ったものだけ
      expect(mcp_call(other, "query_draft_list", { study: study.oid, mine_only: false })["structuredContent"]["total"]).to eq(2)
    end
  end

  describe "query_list・query_stats", urs: %w[URS-QRY-006 URS-MCP-008] do
    it "対象は DataPoint、日時は経過日数。文面とやりとりは日付・番号を伏せる。施設を限った付与ではその施設だけ" do
      q = call!(Queries::Raise, web_ctx(dm), study:, form_instance: form_instance(study, subjects[:e1], "VS"), group: "VS_MAIN", row: 1,
                                             item: "SYSBP", text: "2026年12月1日の測定値をご確認ください。")
      call!(Queries::Respond, web_ctx(crc), study:, query: q, action: "answer", body: "原資料（カルテ 1234567、電話 03-1234-5678）で確認しました。")

      result = mcp_call(token, "query_list", { study: study.oid, site: "11" })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      body = result["structuredContent"]
      expect(body["total"]).to eq(2) # 手動クエリと、11-002 のシステムクエリ
      item = body["items"].find { _1["query_id"] == q.number }
      expect(item).to include("status" => "answered", "origin" => "dm", "age_days" => 0, "text" => "[日付]の測定値をご確認ください。",
                              "target" => { "subject" => "11-001", "event" => "SCR", "repeat" => 1, "form" => "VS", "item" => "SYSBP", "row" => 1 })
      expect(item["responses"]).to eq([ { "kind" => "answer", "by_role" => "site", "text" => "原資料（カルテ [番号]、電話 [電話]）で確認しました。",
                                          "age_days" => 0 } ])
      expect(body["items"].find { _1["origin"] == "system" }).to include("check" => "EC.VS.001", "status" => "open")
      expect(error_code(mcp_call(token, "query_list", { study: study.oid }))).to eq("FILTER_REQUIRED")
      log = access_logs(study_id: study.id).find { _1.tool == "query_list" }
      expect(log.event).to eq("data_read")

      site_dm = issue_mcp_token!(staff!(study, "DM", site_a.site_id), scopes: "edc.query") # 施設 11 に限った付与
      seen = mcp_call(site_dm, "query_list", { study: study.oid, status: %w[open answered] })["structuredContent"]["items"]
      expect(seen.map { _1["target"]["subject"] }).to contain_exactly("11-001", "11-002") # 施設 12 の症例は見えない

      stats = mcp_call(token, "query_stats", { study: study.oid, group_by: %w[site status] })["structuredContent"]["rows"]
      expect(stats).to eq([ { "keys" => { "site" => "11", "status" => "answered" }, "count" => 1 },
                            { "keys" => { "site" => "11", "status" => "open" }, "count" => 1 },
                            { "keys" => { "site" => "12", "status" => "open" }, "count" => 1 } ])
      expect(mcp_call(site_dm, "query_stats", { study: study.oid, group_by: %w[site] })["structuredContent"]["rows"])
        .to eq([ { "keys" => { "site" => "11" }, "count" => 2 } ])
      ages = mcp_call(token, "query_stats", { study: study.oid, group_by: %w[age_bucket origin] })["structuredContent"]["rows"]
      expect(ages.map { _1["keys"] }).to contain_exactly({ "age_bucket" => "0-7", "origin" => "dm" }, { "age_bucket" => "0-7", "origin" => "system" })
    end
  end

  describe "deviation_list", urs: %w[URS-EC-004 URS-MCP-007] do
    it "「データは正しい」で閉じた逸脱を、対象の今の値（AI ビュー）とともに返す。読み取りは数える" do
      %i[s2 s3].each do |key|
        q = read_scope(study) { Query.find_by!(study_id: study.id, origin: "system", subject_id: subjects[key].id) }
        call!(Queries::Respond, web_ctx(dm), study:, query: q, action: "data_correct", body: "原資料で 230 mmHg を確認した。")
      end

      result = mcp_call(token, "deviation_list", { study: study.oid, site: "11" })
      expect(result["isError"]).to be_falsey, result.inspect[0, 1500]
      expect(result["structuredContent"]["items"]).to eq([ { "subject" => "11-002", "site" => "11", "check" => "EC.VS.001", "event" => "SCR",
                                                             "repeat" => 1, "value" => 230 } ])
      expect(mcp_call(token, "deviation_list", { study: study.oid, site: "12" })["structuredContent"]["items"].map { _1["subject"] }).to eq([ "12-001" ])
      site_dm = issue_mcp_token!(staff!(study, "DM", site_a.site_id), scopes: "edc.data") # 施設 11 に限った付与には施設 12 の逸脱を返さない
      expect(mcp_call(site_dm, "deviation_list", { study: study.oid, site: "12" })["structuredContent"]["items"]).to eq([])
      log = access_logs(study_id: study.id).find { _1.tool == "deviation_list" }
      expect(log.returned).to include("subject_ids" => [ subjects[:s2].id ], "forms" => %w[SCR/VS], "subjects_today" => 1)
    end
  end
end
