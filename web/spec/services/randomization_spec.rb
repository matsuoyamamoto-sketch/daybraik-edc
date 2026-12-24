# frozen_string_literal: true

require "rails_helper"

# 割付（DS-09）: 割付の前提の表示と割付、緊急キーオープン（再認証・記録・通知）、割付表（確認・登録・使用中止）、リプレイ検証（R）
RSpec.describe "割付" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:rand_mgr) { staff!(study, "RAND_MGR") }

  def defn = read_scope(study) { DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id)) }
  def design = Randomization::Design.for(defn)

  def view(subject, user)
    definition = defn
    ctx = web_ctx(user)
    Db::Scope.read(ctx, studies: [ study.id ]) do
      s = Subject.includes(:study_site).find_by!(study_id: study.id, id: subject.id)
      Randomization::SubjectView.new(ctx:, study:, subject: s, defn: definition).call.first # 1 段目の欄（再割付のない試験は 1 つ）
    end
  end

  def unblinding_count = read_scope(study) { sql_value("SELECT count(*) FROM unblinding_events WHERE study_id = $1", study.id) }

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))

  describe "割付の前提と割付" do
    it "前提を満たす症例だけを責任医師が割り付け、群は返さない。2 回目は ALREADY_RANDOMIZED", urs: %w[URS-RND-001 URS-RND-002] do
      subject, = ready_subject!(study, site, crc, ecog: "2", sex: "F", birth: "1950-01-01")
      info = view(subject, pi)
      expect(info[:readiness][:ready]).to be(true)
      expect(info[:readiness][:checks].map { _1[:key] }).to include("status", "eligibility", "trigger", "factor")
      factors = info[:readiness][:factors]
      expect(factors.map { _1.slice(:item, :level) }).to eq([ { item: "ECOG.ECOG101", level: "1" }, { item: "DM.SEX", level: "F" },
                                                              { item: "DM.AGE", level: ">=65" } ])
      expect(factors.map { _1[:value] }).to match([ start_with("2（"), "F（女性）", "76" ]) # コードリストは「コード（表示名）」
      expect(info[:can]).to eq(allocate: true, unblind: false) # 割付前はキーオープンを出さない
      expect(view(subject, crc)[:can][:allocate]).to be(false)

      expect(Randomization::Allocate.call(web_ctx(crc), study:, subject:).code).to eq(:PERMISSION_DENIED)
      value = allocate!(study, subject, pi)
      expect(value).to include(seq: 1, subject_no: subject.subject_no)
      expect(value.keys).not_to include(:arm)
      expect(subject_of(study, subject)).to have_attributes(status: "randomized", randomized_on: Date.parse(value[:randomized_on]))

      info = view(subject, pi)
      expect(info[:allocation]).to include(allocation_no: value[:allocation_no], seq: 1)
      expect(info[:arm]).to be_nil # 二重盲検では群を出さない
      expect(info[:can]).to eq(allocate: false, unblind: true)
      expect(view(subject, crc)[:can]).to eq(allocate: false, unblind: false) # CRC にはキーオープンを出さない

      again = Randomization::Allocate.call(web_ctx(pi), study:, subject:)
      expect(again.details[:reason_code]).to eq("ALREADY_RANDOMIZED")
      # 割付の Visit はフォームがなくても割付の記録が指すため、閉じて戻せない（DS-05 7.1）
      rand_ei = read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: subject.id, event_oid: "RAND") }
      expect(read_scope(study) { FormInstance.where(study_id: study.id, event_instance_id: rand_ei.id).count }).to eq(0)
      expect(read_scope(study) { Subjects::CloseEvent.used_ids(study.id, [ rand_ei.id ]) }).to eq(Set[rand_ei.id])
      closing = Subjects::CloseEvent.call(web_ctx(crc), study:, subject:, event_instance: rand_ei)
      expect([ closing.code, closing.message ]).to eq([ :STATE_CONFLICT, I18n.t("subjects.errors.close_allocated") ])
      expect(arm_of(study, subject)).to be_in(%w[A B])
    end

    it "入力完了でない因子・開始していない割付の Visit は前提を満たさず、DB も拒む", urs: %w[URS-RND-001] do
      subject, = ready_subject!(study, site, crc, rand_event: false)
      info = view(subject, pi)
      expect(info[:readiness][:ready]).to be(false)
      expect(info[:readiness][:checks].find { _1[:key] == "trigger" }[:ok]).to be(false)
      result = Randomization::Allocate.call(web_ctx(pi), study:, subject:)
      expect(result).not_to be_success
      expect(result.details[:reason_code]).to be_present
    end
  end

  describe "緊急キーオープン" do
    let!(:allocated) do
      subject, = ready_subject!(study, site, crc)
      allocate!(study, subject, pi)
      subject
    end
    let!(:watcher) { staff!(study, "LEAD_DM").tap { _1.update!(email: "lead@example.test") } }

    def unblind(user, password: EdcFactory::PASSWORD, reason: "重篤な有害事象の治療方針を決めるため", login: nil)
      session = session_of(user)
      Randomization::Unblind.call(web_ctx(user), session:, study:, subject: allocated, reason:, password:, login: login || user.login)
    end

    it "再認証できれば群を返し、記録・アクセスログを残し、群・症例番号・理由を書かないメールを送る",
       urs: %w[URS-RND-009 URS-ESG-003] do
      ActionMailer::Base.deliveries.clear
      wrong = unblind(pi, password: "Wrong-Pass-123")
      expect(wrong).not_to be_success
      expect(unblinding_count).to eq(0)

      result = unblind(pi)
      expect(result).to be_success
      expect(result.value[:arms].map { _1.slice(:stage, :code) }).to eq([ { stage: 1, code: arm_of(study, allocated) } ])
      expect(unblinding_count).to eq(1)
      expect(access_logs(study_id: study.id).map(&:event)).to include("emergency_unblind")

      mails = sent_mails.select { _1[:to] == "lead@example.test" }
      expect(mails.size).to eq(1)
      body = mails.first[:body]
      expect(body).to include(study.oid, "11")
      expect(body).not_to include(allocated.subject_no, "重篤な有害事象", design.arm_name("A"), design.arm_name("B"))

      info = view(allocated, pi)
      expect(info[:unblindings].size).to eq(1)
    end

    it "メールの症例の画面へのリンクは開ける人にだけ付け、開けない割付責任者には聞く相手を案内する", urs: %w[URS-RND-009] do
      rand_mgr.update!(email: "rand@example.test")
      staff!(study, "RAND_MGR").update!(email: "rand-en@example.test", locale: "en")
      ActionMailer::Base.deliveries.clear
      expect(unblind(pi)).to be_success

      bodies = sent_mails.to_h { [ _1[:to], _1[:body] ] }
      path = Rails.application.routes.url_helpers.subject_path(study.id, allocated.id)
      expect(bodies.fetch("lead@example.test")).to include("症例と理由は EDC で確かめてください", path)
      expect(bodies.fetch("lead@example.test")).not_to include("試験の管理者など")
      expect(bodies.fetch("rand@example.test")).to include(study.oid, "試験の管理者など", "群は伝えないでください")
      expect(bodies.fetch("rand-en@example.test")).to include(study.oid, "such as the study administrator")
      bodies.values_at("rand@example.test", "rand-en@example.test").each do |body|
        expect(body).not_to include("http", allocated.subject_no, "重篤な有害事象", design.arm_name("A"), design.arm_name("B"))
      end
    end

    it "施設を限った付与の人には、その施設の症例のときだけリンクを付ける", urs: %w[URS-RND-009] do
      role = create_role!(study, code: "SITE_ALERT", permissions: %w[study.read data.view alert.receive], site_scoped: true)
      other = enrolling_site!(study, dm, "12")
      { "site11@example.test" => site, "site12@example.test" => other }.each do |email, study_site|
        user = create_user!
        user.update!(email:)
        grant!(user, role, site_id: study_site.site_id)
      end
      to = Db::Scope.read(web_ctx(pi), studies: [ study.id ]) do
        Randomization::Notice.recipients(study.id, opens: "data.view", site_id: site.site_id)
      end
      expect(to.to_h { [ _1[:to], _1[:opens] ] }).to include("lead@example.test" => true, "site11@example.test" => true, "site12@example.test" => false)
    end

    it "rand.emergency_unblind のない人・理由の短いものは拒む", urs: %w[URS-RND-004] do
      expect(unblind(crc).code).to eq(:PERMISSION_DENIED)
      expect(unblind(pi, reason: "短い").code).to eq(:INVALID_INPUT)
    end
  end

  describe "割付表（list）" do
    let!(:world) do
      uat_study! do |spec|
        spec["randomization"] = { "method" => "list", "trigger_event" => "RAND", "eligibility_form" => "IE",
                                  "arms" => [ { "code" => "A", "name" => { "ja" => "A 群", "en" => "A" }, "ratio" => 1 },
                                              { "code" => "B", "name" => { "ja" => "B 群", "en" => "B" }, "ratio" => 1 } ],
                                  "factors" => [ { "item" => "DM.SEX" } ] }
      end
    end

    def csv(rows) = ([ "stratum,seq,arm" ] + rows).join("\n")

    def preview(bytes, user: rand_mgr, reason: "初版の割付表の登録")
      Randomization::Lists.preview(web_ctx(user), study_id: study.id, design:, file_name: "list.csv", bytes:, reason:)
    end

    def upload(bytes, sha: Digest::SHA256.hexdigest(bytes), reason: "初版の割付表の登録")
      Randomization::Lists.upload(web_ctx(rand_mgr), study_id: study.id, design:, file_name: "list.csv", bytes:, reason:, expected_sha256: sha)
    end

    # 非盲検の接続（edc_unblinded）は users の一部の列しか読めないため、設計は先に読む
    def lists
      d = design
      Db::Scope.unblinded(web_ctx(rand_mgr), studies: [ study.id ], read_only: true) do |s|
        Randomization::UnblindedView.new(s.connection, study_id: study.id, design: d).lists
      end
    end

    it "確認は DB の確かめを通して層ごとの行数を返し、何も残さない。登録は確認と同じファイルだけ", urs: %w[URS-RND-003] do
      bytes = csv(%w[DM.SEX=M,1,B DM.SEX=M,2,A DM.SEX=F,1,A DM.SEX=F,2,B])
      result = preview(bytes)
      expect(result).to be_success
      expect(result.value).to include(rows: 4, sha256: Digest::SHA256.hexdigest(bytes))
      expect(result.value[:strata]).to contain_exactly(include(stratum: "DM.SEX=F", rows: 2, counts: { "A" => 1, "B" => 1 }),
                                                       include(stratum: "DM.SEX=M", rows: 2, counts: { "A" => 1, "B" => 1 }))
      expect(lists[:lists]).to be_empty

      bad = preview(csv(%w[DM.SEX=M,1,C]))
      expect(bad).not_to be_success
      expect(bad.message).to include("群 C")
      expect(preview(csv(%w[DM.SEX=M,x,A])).details[:errors].first[:message]).to eq(I18n.t("randomization.lists.import.seq_format"))
      unknown = preview(csv(%w[DM.SEX=X,1,A])) # 選択肢にない水準（levels のない因子は DB が確かめない）
      expect(unknown.details[:errors]).to eq([ { path: "DM.SEX=X", message: I18n.t("randomization.lists.unknown_level", item: "DM.SEX", level: "X") } ])
      expect(Randomization::Lists.preview(web_ctx(pi), study_id: study.id, design:, file_name: "l.csv", bytes:, reason: "理由です。")
                                 .code).to eq(:PERMISSION_DENIED)

      expect(upload(bytes, sha: "0" * 64).code).to eq(:STALE_OBJECT)
      created = upload(bytes)
      expect(created).to be_success
      data = lists
      expect(data[:lists].map { _1.slice(:rows, :used) }).to eq([ { rows: 4, used: 0 } ])
      expect(data[:remaining]).to contain_exactly({ stratum: "DM.SEX=F", total: 2, remaining: 2 }, { stratum: "DM.SEX=M", total: 2, remaining: 2 })

      subject, = ready_subject!(study, site, crc, sex: "M")
      allocate!(study, subject, pi)
      expect(arm_of(study, subject)).to eq("B") # 層 M の 1 番目
      expect(lists[:lists].first[:used]).to eq(1)
      expect(Randomization::Lists.retire(web_ctx(rand_mgr), study_id: study.id, list_id: created.value[:id], reason: "誤りのため").code)
        .to eq(:STATE_CONFLICT)
    end

    it "まだ使っていない表は使用中止にでき、監査証跡には群を書かない", urs: %w[URS-RND-003 URS-AUD-001] do
      id = upload(csv(%w[DM.SEX=M,1,A DM.SEX=F,1,B])).value[:id]
      result = Randomization::Lists.retire(web_ctx(rand_mgr), study_id: study.id, list_id: id, reason: "差し替えのため")
      expect(result).to be_success
      expect(lists[:lists].first[:retired_at]).to be_present
      expect(lists[:remaining]).to be_empty
      audits = audit_events(study.id).select { _1.action.start_with?("rand.list") }
      expect(audits.map(&:action)).to eq(%w[rand.list_upload rand.list_retire])
      expect(audits.map { _1.new_value.to_json }.join).not_to match(/"arm"/)
    end

    it "Excel（.xlsx）の割付表も読む", urs: %w[URS-RND-003] do
      # seq は数値のセル（整数）、層・群は文字列のセル
      package = Axlsx::Package.new
      package.workbook.add_worksheet(name: "list") do |ws|
        ws.add_row(%w[stratum seq arm], types: %i[string string string])
        ws.add_row([ "DM.SEX=M", 1, "A" ], types: %i[string integer string])
        ws.add_row([ "DM.SEX=F", 2, "B" ], types: %i[string integer string])
      end
      bytes = package.to_stream.read
      result = Randomization::Lists.preview(web_ctx(rand_mgr), study_id: study.id, design:, file_name: "list.xlsx", bytes:,
                                                               reason: "Excel の割付表")
      expect(result).to be_success
      expect(result.value).to include(rows: 2, format: "xlsx")
    end
  end

  describe "リプレイ検証" do
    before do
      2.times { |i| allocate!(study, ready_subject!(study, site, crc, ecog: i.to_s, sex: %w[M F][i]).first, pi) }
    end

    it "R で再計算して一致を記録し、報告を残す（群は記録に書かない）", urs: %w[URS-RND-005] do
      r = Randomization::Verify.run(web_ctx(rand_mgr), study_id: study.id, kind: "manual", rand_id: "R1")
      expect(r).to include(result: "match", allocations: 2, first_mismatch_seq: nil)
      d = design
      rows = Db::Scope.unblinded(web_ctx(rand_mgr), studies: [ study.id ], read_only: true) do |s|
        Randomization::UnblindedView.new(s.connection, study_id: study.id, design: d).verification(r[:id])
      end
      expect(rows).to include(kind: "manual", allocations: 2, through_seq: 2, result: "match")
      expect(rows[:report]).to include("OK", "レビュー済みの 0.2")
    end

    # OQ-RND-06（DS-14。段階 21 の 21-4）: 毎晩の入口（edc:jobs:rand_verify が呼ぶ nightly!）が積んだジョブを、本物の R で流す
    def verification_rows(user)
      d = design
      Db::Scope.unblinded(web_ctx(user), studies: [ study.id ], read_only: true) do |s|
        view = Randomization::UnblindedView.new(s.connection, study_id: study.id, design: d)
        view.verifications.map { view.verification(_1[:id]) }
      end
    end

    it "毎晩: 毎晩の処理が積んだジョブが R で再計算し、システムの名前で毎晩の一致を記録する。一致では知らせない", urs: %w[URS-RND-007] do
      staff!(study, "LEAD_DM")
      ActionMailer::Base.deliveries.clear
      jobs = nil
      perform_enqueued_jobs(only: Randomization::VerifyJob) { jobs = Randomization::Verify.nightly! }
      expect(jobs).to eq(1)
      rows = verification_rows(rand_mgr)
      expect(rows.size).to eq(1)
      expect(rows.first).to include(rand_id: "R1", kind: "nightly", run_by: "システム", through_seq: 2, allocations: 2, result: "match",
                                    first_mismatch_seq: nil)
      expect(rows.first[:report]).to include("種類: nightly", "（system）", "記録: 割付 2 件（試験の割付順 2 まで）", "レビュー済みの 0.2", "終了コード: 0")
      expect(sent_mails).to be_empty
    end

    # DB の書き換え（トリガを止めて群を変える）は 1 つのトランザクションのテストでは別の接続が使えないため、通しのテスト
    # （spec/e2e/oq_rnd06.spec.ts）で行う。ここでは R に渡す記録の 2 件目の群を書き換える（2026-12-20 のユーザーの選択）
    it "毎晩: 記録の群を書き換えると、不一致と最初に違った割付順を記録し、試験の管理者と割付責任者に知らせる（群・症例番号・割付番号は書かない）",
       urs: %w[URS-RND-007] do
      lead = staff!(study, "LEAD_DM")
      unblinded = rand_mgr
      allocs = read_scope(study) do
        ApplicationRecord.lease_connection.select_rows(<<~SQL.squish, "spec", [ study.id ])
          SELECT a.seq, a.allocation_no, s.subject_no FROM allocations a JOIN subjects s ON s.study_id = a.study_id AND s.id = a.subject_id
           WHERE a.study_id = $1 ORDER BY a.seq
        SQL
      end
      expect(allocs.map(&:first)).to eq([ 1, 2 ])
      tampered = nil
      allow(Randomization::Verify).to receive(:execute).and_wrap_original do |m, lines, n|
        m.call(lines.map do |l|
          r = JSON.parse(l)
          next l unless r["type"] == "allocation" && r["seq"] == 2

          tampered = r["arm"]
          JSON.generate(r.merge("arm" => r["arm"] == "A" ? "B" : "A"))
        end, n)
      end
      ActionMailer::Base.deliveries.clear
      perform_enqueued_jobs(only: Randomization::VerifyJob) { Randomization::Verify.nightly! }
      expect(tampered).to be_in(%w[A B])

      row = verification_rows(unblinded).first
      expect(row).to include(kind: "nightly", run_by: "システム", through_seq: 2, allocations: 2, result: "mismatch", first_mismatch_seq: 2)
      other = tampered == "A" ? "B" : "A"
      expect(row[:report]).to include("NG  [R] 試験 #{study.id} 割付順 2（#{allocs[1][1]}）: arm が違います（記録 \"#{other}\"、再計算 \"#{tampered}\"）",
                                      "NG  [R] 1 件の違い（割付 2 件）", "終了コード: 1")

      mails = sent_mails
      expect(mails.map { _1[:to] }).to contain_exactly(lead.email, unblinded.email) # alert.receive と rand.unblinded_view を持つ人だけ
      path = Rails.application.routes.url_helpers.randomization_verification_path(study.id, row[:id])
      mails.each do |mail|
        expect(mail[:subject]).to eq("[EDC] #{study.oid} の割付のリプレイ検証: 確認が要ります")
        expect(mail[:body]).to include("試験 #{study.oid} の割付のリプレイ検証（毎晩）の結果は「不一致」でした。", "（群はこのメールに書きません）")
        expect(mail[:body]).not_to match(/XY-123|プラセボ|群: |"arm"/)
        allocs.each { |_, no, subject_no| expect(mail[:body]).not_to include(no, subject_no) }
      end
      # 非盲検の画面へのリンクは開ける人だけ。開けない試験の管理者には聞く相手を案内する
      bodies = mails.to_h { [ _1[:to], _1[:body] ] }
      expect(bodies.fetch(unblinded.email)).to include("画面で確かめてください", path)
      expect(bodies.fetch(lead.email)).to include("割付責任者（非盲検）に確かめてもらってください", "受け取らないでください")
      expect(bodies.fetch(lead.email)).not_to include("http")
    end

    it "R を動かせなければ失敗を記録し、管理者に知らせる。毎晩はシステムが試験ごとに流す", urs: %w[URS-RND-005] do
      staff!(study, "LEAD_DM").update!(email: "lead2@example.test")
      ActionMailer::Base.deliveries.clear
      allow(Rails.configuration.x).to receive(:rscript).and_return("/nonexistent/Rscript")
      r = Randomization::Verify.run(RequestContext.system, study_id: study.id, kind: "nightly", rand_id: "R1")
      expect(r[:result]).to eq("error")
      mail = sent_mails.find { _1[:to] == "lead2@example.test" }
      expect(mail[:body]).to include(study.oid)
      expect(mail[:body]).not_to match(/XY-123|プラセボ/)
    end

    it "rand.unblinded_view のない人は検証を流せず、毎晩の検証は経路 system だけ" do
      expect { Randomization::Verify.run(web_ctx(pi), study_id: study.id, kind: "manual", rand_id: "R1") }
        .to raise_error(ServiceError) { expect(_1.code).to eq(:PERMISSION_DENIED) }
      expect { Randomization::Verify.run(web_ctx(rand_mgr), study_id: study.id, kind: "nightly", rand_id: "R1") }.to raise_error(ArgumentError)
    end

    it "判定: 終了コード 0 は一致、割付順の NG は不一致（最初の割付順）、それ以外は失敗" do
      expect(Randomization::Verify.judge("OK\n", 0)).to eq([ "match", nil ])
      out = "NG  [R] 試験 1 割付順 5（R0003）: 群\nNG  [R] 試験 1 割付順 3（R0003）: 群\n"
      expect(Randomization::Verify.judge(out, 1)).to eq([ "mismatch", 3 ])
      expect(Randomization::Verify.judge("NG  [R] 件数が違います\n", 1)).to eq([ "error", nil ])
      expect(Randomization::Verify.judge("", nil)).to eq([ "error", nil ])
    end

    it "毎晩は割付のある試験ごとにジョブを積む" do
      expect { Randomization::Verify.nightly! }.to have_enqueued_job(Randomization::VerifyJob).with(study.id, "R1")
    end
  end

  it "レビュー済みの r_verify.R（0.2）を使い、設計書の版と同じ" do
    expect(Digest::SHA256.file(Randomization::Verify::SCRIPT).hexdigest).to eq(Randomization::Verify::REVIEWED_SHA256)
    expect(File.binread(Randomization::Verify::SCRIPT)).to eq(File.binread(Rails.root.join("../design/detailed/ddl/tests/r_verify.R")))
  end
end
