# frozen_string_literal: true

require "rails_helper"

# 保存期間の延長・廃棄・満了前の通知の部品（DS-13 6.4・11 章。段階 16 の 16-5）。確定・DB からの削除・廃棄の承認は別のトランザクションと
# 別の接続を使うため、このテスト（1 つのトランザクション）では、申請の前の確かめ（DB と同じ規則）、画面の値、廃棄のワーカーの段取り、
# 置き場所の削除、通知のメールを確かめる。通しは spec/e2e/lifecycle.spec.ts
RSpec.describe "保存期間の延長・廃棄・満了前の通知（DS-13 6.4・11 章）" do
  let(:today) { Time.current.in_time_zone("Asia/Tokyo").to_date }

  describe Archives::Requests do
    def arc(**over)
      { "id" => 3, "current_id" => 3, "pending" => 0, "study_status" => "archived", "status" => "purged",
        "retain_until" => today - 1, "closed_on" => Date.new(2026, 12, 18) }.merge(over.transform_keys(&:to_s))
    end

    def code_of(a, kind, **opts)
      described_class.check_state!(a, kind, **opts)
      nil
    rescue ServiceError => e
      e.details[:reason_code] || e.message
    end

    it "今のアーカイブ・決定を待つ申請・状態（延長は確定の後、廃棄は DB から削除した後）・満了日（DB と同じ）", urs: %w[URS-REC-002 URS-REC-003] do
      expect(code_of(arc, "dispose")).to be_nil
      expect(code_of(arc(retain_until: today), "dispose")).to be_nil # 満了日の当日から
      expect(code_of(arc(retain_until: today + 1), "dispose")).to eq("RETENTION_NOT_REACHED")
      expect(code_of(arc(current_id: 4), "dispose")).to eq("ARCHIVE_NOT_CURRENT")
      expect(code_of(arc(pending: 1), "dispose")).to eq("LIFECYCLE_PENDING")
      expect(code_of(arc(pending: 1), "dispose", pending_ok: true)).to be_nil
      expect(code_of(arc(status: "finalized"), "dispose")).to eq("LIFECYCLE_STATE")
      expect(code_of(arc(study_status: "closed", status: "verified"), "extend")).to eq("LIFECYCLE_STATE")
      expect(code_of(arc(study_status: "closed", status: "finalized", retain_until: today + 10), "extend")).to eq("LIFECYCLE_STATE") # 試験の状態も見る
      expect(code_of(arc(study_status: "disposed"), "dispose")).to eq("LIFECYCLE_STATE")
      %w[finalized purged].each { expect(code_of(arc(status: _1, retain_until: today + 10), "extend")).to be_nil }
      %w[purging disposing disposed].each { expect(code_of(arc(status: _1), "extend")).to eq("LIFECYCLE_STATE") }
      expect(described_class.allowed_status?("purged", "dispose")).to be(true)
      expect(described_class.allowed_status?("disposing", "dispose")).to be(false)
    end

    it "延長の新しい満了日: 今の満了日と今日より後で、終了の承認日から 25 年まで", urs: %w[URS-REC-002] do
      future = arc(status: "finalized", retain_until: Date.new(2041, 12, 18))
      expect(described_class.extend_limits(future)).to eq(min: "2041-12-19", max: "2051-12-18")
      expect(described_class.extend_limits(arc(retain_until: today - 3))).to include(min: (today + 1).iso8601) # 過ぎた満了日より今日
      expect(code_of(future, "extend", retain_until: Date.new(2041, 12, 18))).to eq(I18n.t("archives.errors.extend_min", min: "2041-12-19", max: "2051-12-18"))
      expect(code_of(future, "extend", retain_until: Date.new(2041, 12, 19))).to be_nil
      expect(code_of(future, "extend", retain_until: Date.new(2051, 12, 18))).to be_nil
      expect(code_of(future, "extend", retain_until: Date.new(2051, 12, 19))).to eq(I18n.t("archives.errors.extend_max", min: "2041-12-19", max: "2051-12-18"))
    end
  end

  describe Archives::GlobalView do
    let(:view) { described_class.new(ctx: RequestContext.system) }

    def row(**over)
      { "study_status" => "archived", "status" => "purged", "retain_until" => (today + 30).iso8601, "object_lock_until" => (today + 30).iso8601 }
        .merge(over.transform_keys(&:to_s))
    end

    it "申請できる種類（延長は確定の後、廃棄は満了日から）と、読み直すとき（廃棄は保持期限の後、延長は延ばし直すまで）", urs: %w[URS-REC-003] do
      expect(view.send(:requestable, row)).to eq(%w[extend])
      expect(view.send(:requestable, row(retain_until: today.iso8601))).to eq(%w[extend dispose])
      expect(view.send(:requestable, row(status: "finalized", retain_until: today.iso8601))).to eq(%w[extend])
      expect(view.send(:requestable, row(study_status: "closed", status: "verified"))).to eq([])
      expect(view.send(:requestable, row(study_status: "closed", retain_until: today.iso8601))).to eq([]) # 試験の状態も見る
      expect(view.send(:requestable, row(status: "disposing"))).to eq([])

      expect(view.send(:polling?, row(status: "disposing", retain_until: today.iso8601, object_lock_until: today.iso8601))).to be(true)
      expect(view.send(:polling?, row(status: "disposing", retain_until: today.iso8601, object_lock_until: (today + 1).iso8601))).to be(false)
      expect(view.send(:polling?, row(retain_until: (today + 400).iso8601))).to be(true) # 延長の承認の後（保持期限 < 満了日）
      expect(view.send(:polling?, row)).to be(false)
      expect(view.send(:polling?, row(status: "verified", object_lock_until: nil))).to be(false)
    end

    it "ファイルは盲検の部分・追補・非盲検の部分の順。リンクは管理の権限があり、ダウンロードできる状態のときだけ", urs: %w[URS-REC-003] do
      num = "arc_#{'E' * 26}"
      f = ->(name) { { "name" => name, "rows" => 1, "bytes" => 10, "sha256" => "a" * 64 } }
      r = { "number" => num, "status" => "purged", "files" => [ f.("manifest.json") ].to_json, "addendum_files" => [ f.("addendum/manifest.json") ].to_json }
      allow(view).to receive(:can_manage?).and_return(true)
      got = view.send(:files, r, [ f.("db_unblinded/manifest.json") ])
      expect(got.map { [ _1[:name], _1[:part], _1[:bytes] ] }).to eq([ [ "manifest.json", "archive", 10 ], [ "addendum/manifest.json", "addendum", 10 ],
                                                                     [ "db_unblinded/manifest.json", "unblinded", 10 ] ])
      expect(got.map { _1[:url] }).to eq([ "/admin/archives/#{num}/files/manifest.json", "/admin/archives/#{num}/files/addendum/manifest.json",
                                           "/admin/archives/#{num}/files/db_unblinded/manifest.json" ])
      %w[requested purging disposed].each { |status| expect(view.send(:files, r.merge("status" => status), []).map { _1[:url] }).to eq([ nil, nil ]) }
      expect(view.send(:files, r.merge("files" => nil, "addendum_files" => nil), nil)).to eq([])
      allow(view).to receive(:can_manage?).and_return(false)
      expect(view.send(:files, r, []).map { _1[:url] }).to eq([ nil, nil ])
    end
  end

  describe Archives::Dispose do
    let(:prefix) { "archive/EX-DSP/arc_#{'A' * 26}" }
    let(:due) do
      { "archive_id" => 8, "study_id" => 5, "object_prefix" => prefix, "lock_until" => today - 1, "listed" => 12, "oid" => "EX-DSP" }
    end
    let(:conn) { instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) }

    before do
      allow(Db::Scope).to receive(:write).and_yield(Db::Scope::State.new(connection: conn))
      allow(conn).to receive(:select_all).with(described_class::ONE_SQL, "Archives", [ 8 ]).and_return([ due ])
      allow(conn).to receive(:select_value).with(described_class::LOCK_SQL, "Archives", [ 8 ]).and_return(true)
      allow(conn).to receive(:select_value).with(described_class::RECORD_SQL, "Archives", anything)
      FileUtils.rm_rf(Archives::Settings.root.join(prefix))
      FileUtils.rm_rf(Archives::Settings.root.join("audit/EX-DSP"))
    end

    def place(rel)
      path = Archives::Settings.root.join(rel)
      FileUtils.mkdir_p(path.dirname)
      File.write(path, "x")
      File.chmod(0o440, path)
    end

    it "保持期限の後に、アーカイブ（追補を含む）と監査証跡の外部保管を消して数を記録する。前は待ち、ほかの処理が消していれば飛ばす",
       urs: %w[URS-REC-003] do
      %w[manifest.json db/subjects.jsonl addendum/manifest.json db_unblinded/manifest.json].each { place("#{prefix}/#{_1}") }
      %w[2026/12/18_1-5.jsonl.gz 2026/12/18_1-5.manifest.json].each { place("audit/EX-DSP/#{_1}") }
      expect(described_class.run(5, 8)).to eq(:disposed)
      expect(conn).to have_received(:select_value).with(described_class::RECORD_SQL, "Archives", [ 8, 4, 2, nil ])
      expect(Archives::Settings.root.join(prefix)).not_to exist
      expect(Archives::Settings.root.join("audit/EX-DSP")).not_to exist

      # 消した後に記録できなかった（もう一度流すと何も残っていない）: 記録のファイルの数を消した数として、注記を付けて記録する
      expect(described_class.run(5, 8)).to eq(:disposed)
      expect(conn).to have_received(:select_value).with(described_class::RECORD_SQL, "Archives", [ 8, 12, 0, described_class::AGAIN_NOTE ])

      allow(conn).to receive(:select_all).with(described_class::ONE_SQL, "Archives", [ 8 ]).and_return([ due.merge("lock_until" => today + 1) ])
      expect(described_class.run(5, 8)).to eq(:waiting)
      allow(conn).to receive(:select_all).with(described_class::ONE_SQL, "Archives", [ 8 ]).and_return([ due.merge("lock_until" => today) ])
      allow(conn).to receive(:select_value).with(described_class::LOCK_SQL, "Archives", [ 8 ]).and_return(false)
      expect(described_class.run(5, 8)).to eq(:skipped)
      allow(conn).to receive(:select_all).with(described_class::ONE_SQL, "Archives", [ 8 ]).and_return([])
      expect(described_class.run(5, 8)).to eq(:skipped)
      expect(conn).to have_received(:select_value).with(described_class::RECORD_SQL, "Archives", anything).twice
    end

    it "置き場所: 廃棄は全オブジェクトを消して数を返し、全体の監査証跡は消さない。ダウンロードのキーはアーカイブの中だけ", urs: %w[URS-REC-003] do
      expect(Archives::Store.dispose(prefix)).to eq(0)
      expect(Audit::ExternalStore.dispose("EX-DSP")).to eq(0)
      expect { Audit::ExternalStore.dispose(nil) }.to raise_error(Audit::ExternalStore::Error)
      expect(Archives::Store.path("#{prefix}/db/subjects.jsonl")).to eq(Archives::Settings.root.join(prefix, "db/subjects.jsonl"))
      expect { Archives::Store.path("#{prefix}/../x") }.to raise_error(Archives::Store::Error)
      expect { Archives::Store.path("archive/EX-DSP/../x/manifest.json") }.to raise_error(Archives::Store::Error)
      expect { Archives::Store.path(prefix) }.to raise_error(Archives::Store::Error)
    end
  end

  describe Archives::Notices do
    let(:conn) { instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter) }
    let(:due) do
      [ { "archive_id" => 8, "study_id" => 5, "number" => "arc_#{'B' * 26}", "retain_until" => Date.new(2027, 1, 10), "notice" => "30", "oid" => "EX-N1" },
        { "archive_id" => 9, "study_id" => 6, "number" => "arc_#{'C' * 26}", "retain_until" => Date.new(2027, 6, 1), "notice" => "180", "oid" => "EX-N2" } ]
    end

    it "対象のアーカイブごとに記録して、全体の権限を持つ人に知らせる（送った数を返す）", urs: %w[URS-REC-003] do
      state = Db::Scope::State.new(connection: conn)
      allow(Db::Scope).to receive(:read).and_yield(state)
      allow(Db::Scope).to receive(:write).and_yield(state)
      allow(conn).to receive(:select_all).with(described_class::DUE_SQL, "Archives").and_return(due)
      allow(conn).to receive(:select_value)
      allow(Archives::Notice).to receive(:queue_due).and_return(2)
      expect(described_class.run!).to eq(4)
      expect(conn).to have_received(:select_value).with(described_class::RECORD_SQL, "Archives", [ 8, "30" ]).ordered
      expect(conn).to have_received(:select_value).with(described_class::RECORD_SQL, "Archives", [ 9, "180" ]).ordered
      expect(Archives::Notice).to have_received(:queue_due).with(study: "EX-N1", archive: "arc_#{'B' * 26}", retain_until: "2027-01-10", days: "30")
      expect(Db::Scope).to have_received(:write).with(having_attributes(global_read: true), studies: [ 6 ])
    end
  end

  describe Archives::Notice do
    let!(:roles) { sync_global_roles! }
    let!(:mgr) { create_user!(email: "mgr@example.org").tap { grant!(_1, roles.fetch("ARCHIVE_MGR"), study: nil) } }
    let!(:apr) { create_user!(email: "apr@example.org", locale: "en").tap { grant!(_1, roles.fetch("ARCHIVE_APPROVER"), study: nil) } }
    let!(:other) { create_user!(email: "other@example.org").tap { grant!(_1, roles.fetch("AUDIT_GLOBAL"), study: nil) } }
    let(:number) { "arc_#{'D' * 26}" }

    it "満了前の通知は管理と承認の両方に、申請は承認できる人に、決定は申請した人に。本文は試験・番号・満了日・リンクだけ",
       urs: %w[URS-REC-003] do
      setup_scope([]) do
        expect(described_class.queue_due(study: "EX-N1", archive: number, retain_until: "2027-01-10", days: "30")).to eq(2)
      end
      mails = sent_mails
      expect(mails.map { _1[:to] }).to contain_exactly("mgr@example.org", "apr@example.org")
      ja = mails.find { _1[:to] == "mgr@example.org" }
      expect(ja[:subject]).to eq("[EDC] アーカイブの保存期間の満了まで 30 日です（EX-N1）")
      expect(ja[:body]).to include(number, "2027-01-10", "/admin/archives/#{number}")
      en = mails.find { _1[:to] == "apr@example.org" }
      expect(en[:subject]).to eq("[EDC] 30 days until the archive retention period ends (EX-N1)")
      ActionMailer::Base.deliveries.clear

      setup_scope([]) do
        expect(described_class.queue_requested(study: "EX-N1", archive: number, kind: "extend", by: "管理 太郎")).to eq(1)
        expect(described_class.queue_decided(requester_id: mgr.id, study: "EX-N1", archive: number, kind: "dispose", approve: false,
                                             by: "承認 花子")).to eq(1)
      end
      mails = sent_mails
      expect(mails.map { [ _1[:to], _1[:subject] ] }).to contain_exactly(
        [ "apr@example.org", "[EDC] Archive retention extension requested (EX-N1)" ],
        [ "mgr@example.org", "[EDC] アーカイブの廃棄の申請が却下されました（EX-N1）" ]
      )
      expect(mails.map { _1[:body] }.join).not_to include("理由")
      ActionMailer::Base.deliveries.clear

      # 申請の知らせは申請した本人には送らない（承認の権限も持つ人の申請）
      both = create_user!(email: "both@example.org").tap do |u|
        grant!(u, roles.fetch("ARCHIVE_MGR"), study: nil)
        grant!(u, roles.fetch("ARCHIVE_APPROVER"), study: nil)
      end
      Db::Scope.write(web_ctx(both), studies: :all, archives: true) do
        expect(described_class.queue_requested(study: "EX-N1", archive: number, kind: "dispose", by: "両方 次郎")).to eq(1)
      end
      expect(sent_mails.map { _1[:to] }).to eq([ "apr@example.org" ])
    end
  end

  describe Audit::ExternalExport do
    it "外部保管の保持期限: 満了日の前はその日、満了日を過ぎた後（通知・廃棄の記録）と終了の前は今日 + 保存期間", urs: %w[URS-REC-005] do
      conn = instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter)
      day = Date.new(2027, 3, 1)
      { Date.new(2027, 3, 2) => Date.new(2027, 3, 2), Date.new(2027, 3, 1) => Date.new(2042, 3, 1), nil => Date.new(2042, 3, 1) }.each do |retain, want|
        allow(conn).to receive(:select_rows).with(described_class::STUDY_SQL, "Audit", [ 5 ]).and_return([ [ "EX-R", retain, 15 ] ])
        expect(described_class.retention(conn, 5, day)).to eq([ "EX-R", want ])
      end
    end
  end
end
