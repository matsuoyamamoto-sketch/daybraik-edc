# frozen_string_literal: true

require "rails_helper"
require "csv"
require "open3"
require "zip"

# アーカイブの作成（DS-13 7 章。段階 16 の 16-2。2026-12-18 のユーザーの選択「16-2 は簡易な形」「すべて入れる」「日本語だけ」）:
# 終了の承認のコミットの後にワーカーを積み、盲検の部分（表の行・利用者の一覧・監査証跡の連鎖・data/・CRF・症例 PDF・文書・検証ツール・
# manifest）を書き、独立した検証ツールが DB なしで確かめる。失敗は 3 回までやり直して失敗として記録し、画面から新しい番号で作り直す。
# 完了（archive_finish）は READ COMMITTED の別のトランザクションのため、このテスト（1 つのトランザクション）ではファイルと検証までを確かめ、
# 完了・非盲検の部分・検証の記録までの通しは spec/e2e/lifecycle.spec.ts（edc:jobs:archives）で確かめる
RSpec.describe "アーカイブの作成（DS-13 7 章）", type: :request do
  include_context "repeatable read" # 作成のワーカーは REPEATABLE READ で読む（DS-13 7.1）

  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let!(:site) { enrolling_site!(study, builder, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:dm) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }
  let(:sys) { RequestContext.system }
  # 割り付けた症例と、患者背景が入力中（一時保存）の症例（生年月日は identifiable）
  let!(:done) { ready_subject!(study, site, crc).first.tap { allocate!(study, _1, pi) } }
  let!(:draft) { ready_subject!(study, site, crc, rand_event: false, dm_complete: false, birth: "1971-02-03").first }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))
  def login_for(user, session) = Identity::Reauthenticate.first_in_session?(session) ? user.login : nil
  def rows(sql, *binds) = read_scope(study) { ApplicationRecord.lease_connection.select_all(sql, "spec", [ study.id, *binds ]).to_a }
  def archives = rows("SELECT id, number, status, error FROM study_archives WHERE study_id = $1 ORDER BY id")
  def archive_jobs = enqueued_jobs.select { _1["job_class"] == "Archives::BuildJob" }.map { _1["arguments"] }
  def card(user) = read_scope(study) { StudyLifecycle::View.new(ctx: web_ctx(user), study:).props(first_reauth: false) }

  def lock_study! = call!(Locks::Apply, web_ctx(dm), study:, scope: "study", target_id: nil, level: "lock", reason: "データベースの固定")

  def key_open!
    session = session_of(dm)
    id = Randomization::KeyOpen.request(web_ctx(dm), session:, study:, reason: "最終解析を始めるため", password: EdcFactory::PASSWORD,
                                                     login: login_for(dm, session)).value
    session = session_of(lead)
    Randomization::KeyOpen.approve(web_ctx(lead), session:, study:, key_open: id, comment: "内容を確かめた", password: EdcFactory::PASSWORD,
                                                  login: login_for(lead, session))
  end

  # 終了を申請・承認し、作成を依頼したアーカイブの行
  def close!
    req = StudyLifecycle::Requests.request(web_ctx(dm), study:, kind: "close", reason: "最終解析のデータを固定したため")
    expect(req).to be_success
    session = session_of(lead)
    approved = StudyLifecycle::Requests.approve(web_ctx(lead), session:, study:, request: req.value, comment: nil,
                                                               password: EdcFactory::PASSWORD, login: login_for(lead, session))
    expect(approved).to be_success
    Archives::Build.find(sys, study.id, archives.last["id"].to_i)
  end

  let(:spool_dir) { Dir.mktmpdir }
  after { FileUtils.rm_rf(spool_dir) }

  # 盲検の部分のファイル（作成のトランザクションで読み、コミットの後の描画まで）
  def blinded_files(archive, dir)
    pkg = Archives::Package.new(archive:, dir:, spool: File.join(spool_dir, "spool"))
    Db::Scope.write(sys, studies: [ study.id ], isolation: :repeatable_read) { |st| pkg.collect(st.connection) }
    pkg.finish
  end

  def verify(dir, manifest_sha256)
    Dir.mktmpdir do |tmp|
      out = File.join(tmp, "report.json")
      log, status = Open3.capture2e(Archives::Settings.python, "-I", File.join(dir, "tools/verify_archive.py"), dir.to_s, "--report", out,
                                    "--manifest-sha256", manifest_sha256)
      [ status.exitstatus, JSON.parse(File.read(out)), log ]
    end
  end

  def csv(path) = CSV.parse(File.read(path, encoding: "bom|utf-8"), headers: true, row_sep: "\r\n").map(&:to_h)

  it "終了の承認でワーカーを積み、盲検の部分を書く。独立した検証ツールが DB なしで合格とし、書き換え・一覧にないファイルを見つける",
     urs: %w[URS-EXP-007 URS-REC-002 URS-REC-006] do
    pv = read_scope(study) { StudyVersion.where(study_id: study.id).order(:id).last.spec_json.dig("study", "protocol", "version") }
    call!(ProtocolDocuments::Upload, web_ctx(dm), study:, doc_kind: "protocol", protocol_version: pv, file_name: "プロトコル 第1版.pdf",
                                                  bytes: "%PDF-1.7 原本")
    # 割付のシミュレーションの報告（DS-09 11 章。実際の割付・群を含まないため盲検の部分）
    rand_mgr = staff!(study, "RAND_MGR")
    sim = Randomization::Simulate.request(web_ctx(rand_mgr), study_id: study.id, rand_id: "R1", version_id: read_scope(study) { StudyVersion.where(study_id: study.id).maximum(:id) },
                                                             assumptions: { subjects: 20, sites: 2, reps: 100, seed: 1,
                                                                            percents: { "ECOG.ECOG101" => { "0" => "50", "1" => "50" },
                                                                                        "DM.SEX" => { "M" => "50", "F" => "50" },
                                                                                        "DM.AGE" => { "<65" => "50", ">=65" => "50" } } }).value
    Randomization::Simulate.run(study.id, sim)
    lock_study!
    archive = close!
    expect(archive_jobs).to eq([ [ study.id, archive["id"].to_i ] ])

    Dir.mktmpdir do |dir|
      dir = Pathname(dir)
      out = blinded_files(archive, dir)
      names = out[:files].map { _1["name"] }
      tables = read_scope(study) do
        ApplicationRecord.lease_connection.select_values("SELECT table_name FROM edc_archive_tables WHERE schema_name = 'public' AND class IN ('data', 'log', 'record')")
      end
      expect(tables).to include("subjects", "item_data", "audit_events", "access_logs", "role_assignments")
      expect(names).to include("manifest.json", "tools/verify_archive.py", "crf/crf_blank.pdf", "crf/acrf.pdf", "audit/audit_chain.tsv",
                               "db/users.jsonl", "casebooks/11.zip", "data/csv/wide/SUBJECTS.csv", "data/csv/wide/DM.csv", "data/README_ja.txt",
                               *tables.map { "db/#{_1}.jsonl" })
      expect(names.grep(%r{\Adata/sas/read_.*\.sas\z})).to be_present
      docs = names.grep(%r{\Adocuments/})
      expect(docs).to match([ %r{\Adocuments/[0-9]+_protocol_[A-Za-z0-9_-]+\.pdf\z} ]) # 原本の名前（日本語）は manifest に、ファイルは ASCII の名前
      expect(dir.join(docs.first).binread).to eq("%PDF-1.7 原本".b)
      sim_row = rows("SELECT report_sha256 FROM rand_simulations WHERE study_id = $1 AND id = $2", sim).sole
      expect(names.grep(%r{\Arand_simulations/})).to eq([ "rand_simulations/#{sim}_R1.html" ])
      expect(Digest::SHA256.hexdigest(dir.join("rand_simulations/#{sim}_R1.html").binread)).to eq(sim_row["report_sha256"])
      expect(names).to all(match(Archives::Store::NAME))
      expect(out[:digests].keys).to match_array(tables + %w[users audit_chain])
      expect(out[:files].find { _1["name"] == "manifest.json" }["sha256"]).to eq(out[:manifest_sha256])
      %w[crf/crf_blank.pdf crf/acrf.pdf].each { expect(dir.join(_1).binread).to start_with("%PDF-") }

      # manifest（JCS）: 形式・区切り・表の要約値・監査証跡の連鎖の最後の hash・data/ の条件・症例 PDF は簡易な形
      manifest = JSON.parse(dir.join("manifest.json").read)
      expect(manifest).to include("format" => "edc-archive/1", "archive" => archive["number"], "study" => study.oid,
                                  "data" => include("include_in_progress" => true, "include_identifiable" => true, "key_open" => false,
                                                    "label_lang" => "ja", "encoding" => "utf8"),
                                  "casebooks" => { "contents" => %w[values audit_trail queries signatures], "time_zone" => "Asia/Tokyo",
                                                   "sites" => [ "11" ] })
      expect(manifest["documents"]).to match([ include("file" => docs.first, "file_name" => "プロトコル 第1版.pdf", "doc_kind" => "protocol",
                                                       "withdrawn" => false, "sha256" => Digest::SHA256.hexdigest("%PDF-1.7 原本")) ])
      expect(manifest["rand_simulations"]).to eq([ { "file" => "rand_simulations/#{sim}_R1.html", "id" => sim, "rand_id" => "R1",
                                                     "study_version_id" => manifest["markers"]["study_version_id"], "sha256" => sim_row["report_sha256"] } ])
      expect(dir.join("db/rand_simulations.jsonl").read.lines.size).to eq(1)
      expect(manifest["markers"].keys).to match_array(%w[snapshot_at access_cutoff audit_through_seq study_version_id])
      expect(manifest["audit_chain"]["rows"]).to eq(manifest["markers"]["audit_through_seq"])
      expect(manifest["files"].map { _1["name"] }).not_to include("manifest.json")
      expect(dir.join("db/subjects.jsonl").read.lines.size).to eq(2)

      # data/: すべての症例、入力中のフォームも（FORMSTAT）、identifiable の値も伏せない。群はキーオープンの前なので出さない
      subjects = csv(dir.join("data/csv/wide/SUBJECTS.csv"))
      expect(subjects.size).to eq(2)
      expect(subjects.first.keys).not_to include("ARMCD", "ARM")
      dm_rows = csv(dir.join("data/csv/wide/DM.csv"))
      expect(dm_rows.map { _1["BRTHDAT"] }).to include("1971-02-03")
      expect(dm_rows.find { _1["BRTHDAT"] == "1971-02-03" }["FORMSTAT"]).to be_present
      expect(dir.join("data/README_ja.txt").binread.force_encoding("UTF-8")).to include("入力")

      # 症例 PDF: 施設ごとの zip に症例ごとの PDF
      pdfs = []
      Zip::File.open(dir.join("casebooks/11.zip").to_s) { |z| z.each { pdfs << [ _1.name, _1.get_input_stream.read ] } }
      subject_nos = read_scope(study) { Subject.where(study_id: study.id).pluck(:subject_no) }
      expect(pdfs.map(&:first)).to match_array(subject_nos.map { "#{_1}.pdf" })
      expect(pdfs.map(&:last)).to all(start_with("%PDF-"))

      # 独立した検証（DB なし。Python の標準ライブラリだけ）
      code, report, log = verify(dir, out[:manifest_sha256])
      expect(code).to eq(0), log
      expect(report).to include("tool" => "verify_archive.py", "tool_version" => "1.1", "chain_ok" => true, "problems" => [],
                                "manifest_sha256" => out[:manifest_sha256], "addendum_manifest_sha256" => nil)
      expect(report["files_checked"]).to be >= out[:files].size
      expect(report.keys).to match_array(%w[tool tool_version files_checked tables_checked chain_ok problems manifest_sha256
                                            addendum_manifest_sha256]) # DB の archive_record_verification の形

      # 書き換え（1 文字）・一覧にないファイル・DB の記録と違う manifest は問題になる
      path = dir.join("db/subjects.jsonl")
      File.chmod(0o644, path)
      path.write(path.read.sub("}", "} "))
      readme = dir.join("data/README_ja.txt") # バイト数が同じ書き換え（UTF-8 の 3 バイトの文字を同じ長さの文字に）
      File.chmod(0o644, readme)
      readme.binwrite(readme.binread.force_encoding("UTF-8").sub("入", "出"))
      dir.join("extra.txt").write("x")
      code, report, = verify(dir, "0" * 64)
      expect(code).to eq(1)
      expect(report["problems"].join).to include("db/subjects.jsonl", "data/README_ja.txt", "extra.txt", "manifest.json の SHA-256 が DB の記録と違う")
    end
  end

  context "署名の単位がフォーム（DM）の試験" do
    let!(:world) { uat_study! { |s| s["study"]["signatures"] = { "level" => "form", "forms" => %w[DM] } } }

    it "症例 PDF はフォームごとに値・変更の履歴・クエリ・署名（無効も）を置き、最後に症例への署名とフォームに属さない履歴。日時は日本時間",
       urs: %w[URS-REC-002 URS-REC-006] do
      scr = read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: done.id, event_oid: "SCR") }
      dm_form = form_instance(study, scr, "DM")
      session = session_of(pi)
      sign_form = lambda do
        login = Identity::Reauthenticate.first_in_session?(session) ? pi.login : nil
        call!(Signatures::Sign, web_ctx(pi), session:, study:, target_type: "form_instance", target_ids: [ dm_form.id ], password: EdcFactory::PASSWORD,
                                             login:)
      end
      sign_form.call
      q = call!(Queries::Raise, web_ctx(dm), study:, form_instance: dm_form, group: "DM_MAIN", row: 1, item: "SEX", text: "性別をご確認ください。")
      call!(Queries::Respond, web_ctx(crc), study:, query: q, action: "answer", body: "原資料では女性でした。値を直しました。")
      save_form!(web_ctx(crc), study, scr, "DM", one_row("DM_MAIN", "BRTHDAT" => v("1960-04-01"), "SEX" => v("F", reason: "原資料の確認")),
                 complete: true) # 署名の後の変更で、フォームへの署名は無効になる
      call!(Queries::Respond, web_ctx(dm), study:, query: q, action: "resolve", body: "修正を確認しました。")
      sign_form.call
      # 未実施の値と、入れた値を消す変更（一時保存）
      vs = ->(values) { save_form!(web_ctx(crc), study, scr, "VS", { "VS_MAIN" => [ { "row_no" => 1, "values" => values } ] }) }
      vs.({ "VSDAT" => v(site_today(site)), "SYSBP" => v(nil, not_done: true, reason: "測定できず"), "PULSE" => v("70") })
      vs.({ "VSDAT" => v(site_today(site)), "SYSBP" => v(nil, not_done: true, reason: "測定できず"), "PULSE" => v(nil) })
      lock_study!
      archive = close!

      Dir.mktmpdir do |dir|
        pkg = Archives::Package.new(archive:, dir:, spool: File.join(spool_dir, "spool"))
        Db::Scope.write(sys, studies: [ study.id ], isolation: :repeatable_read) { |st| pkg.collect(st.connection) }
        html = pkg.casebooks.html_for("11", done.subject_no)
        text = Nokogiri::HTML(html).text
        changed = rows("SELECT seq, occurred_at FROM audit_events WHERE study_id = $1 AND action = 'item_data.update' AND item_oid = 'SEX'").sole

        # Visit の順・Visit の中のフォームの順（spec の順）。フォームのない Visit（開いただけの割付の Visit）は症例の履歴にだけ出る
        expect(html.scan(%r{<h2>([^<]+)</h2>}).flatten).to eq(%w[スクリーニング 症例への署名 症例の履歴（フォームに属さない操作）])
        expect(html.scan(%r{<h3>[^<（]+（([A-Z]+)}).flatten).to eq(%w[IC DM IE VS ECOG])
        dm_part = text[text.index("患者背景（DM")...text.index("適格性確認（IE")]
        # 値・変更の履歴（変更前後と理由。日時は日本時間）
        expect(dm_part).to include("性別", "F", "値の変更", "item_data.update", "原資料の確認", changed["seq"].to_s,
                                   changed["occurred_at"].in_time_zone("Asia/Tokyo").strftime("%Y-%m-%d %H:%M:%S"))
        doc = Nokogiri::HTML(html)
        row_of = ->(code) { doc.css("table.log tr").map { |tr| tr.css("td").map { _1.text.strip } }.find { _1[3]&.include?(code) } }
        expect(row_of.("item_data.update").values_at(0, 5, 6, 7)).to eq([ changed["seq"].to_s, "M", "F", "原資料の確認" ]) # 番号・変更前・変更後・理由
        expect(row_of.("signature.invalidate")[3]).to include("システム") # 発生源（人の操作でないもの）
        expect(dm_part).to include("signature.invalidate", "signature.sign", "query.raise")
        expect(text).to include("［1］すべての選択基準を満たし、除外基準に該当しない") # 繰り返しのグループは行の番号を前に
        vs_rows = doc.css("table.log tr").map { |tr| tr.css("td").map { _1.text.strip } }.select { _1[4]&.include?("VS_MAIN") }
        expect(vs_rows.find { _1[4].start_with?("収縮期血圧") }.values_at(5, 6)).to eq([ "", "（未実施）" ])
        expect(vs_rows.find { _1[4].start_with?("脈拍数") && _1[3].include?("item_data.update") }.values_at(5, 6)).to eq([ "70", "（値なし）" ])
        # クエリ（閉じたもの。発行・回答・クローズのやりとり）
        expect(dm_part).to include(q.number, "閉じた・確認して閉じた")
        raised = rows("SELECT raised_at FROM queries WHERE study_id = $1").sole["raised_at"].in_time_zone("Asia/Tokyo").strftime("%Y-%m-%d %H:%M:%S")
        exchange = doc.at_css("p.query + table").css("tr").drop(1).map { |tr| tr.css("td").map { _1.text.strip } }
        expect(exchange).to eq([ [ raised, dm.login, "発行", "性別をご確認ください。" ],
                                 [ raised, crc.login, "回答", "原資料では女性でした。値を直しました。" ],
                                 [ raised, dm.login, "クローズ・確認して閉じた", "修正を確認しました。" ] ])
        # 署名（無効になったものも。署名者の氏名・日時・意味（画面と同じ DB の文言。§11.50。OQ-SIG-03）・内容の SHA-256）
        sigs = rows("SELECT encode(content_sha256, 'hex') AS sha, signed_at, invalidated_at FROM signatures WHERE study_id = $1 ORDER BY id")
        expect(sigs.map { _1["invalidated_at"].present? }).to eq([ true, false ])
        expect(dm_part).to include(*sigs.map { _1["sha"] }, "責任: 記録の内容を確認し、責任を持ちます", "無効 ")
        expect(dm_part.scan(pi.login).size).to be >= 2
        sig_rows = doc.css("table.log tr").map { |tr| tr.css("td").map { _1.text.strip } }.select { _1[3]&.match?(/\A\h{64}\z/) }
        expect(sig_rows.map { _1[0, 2] }).to eq(sigs.map { [ _1["signed_at"].in_time_zone("Asia/Tokyo").strftime("%Y-%m-%d %H:%M:%S"), "#{pi.name_ja}（#{pi.login}）" ] })
        expect(sig_rows.map { _1[2] }).to all(start_with("責任: 記録の内容を確認し、責任を持ちます"))
        expect(Nokogiri::HTML(html).css("tr.void").size).to eq(1)
        # 症例への署名はない。フォームに属さない履歴（登録・状態・割付）は最後に
        tail = text[text.index("症例への署名")..]
        expect(tail).to include("ありません", "subject.register", "症例の登録", "subject.randomize", "登録・割付（Day 1）")
        expect(tail).not_to include("item_data.create")
        expect(text).to include("日時はすべて日本時間（Asia/Tokyo）")

        # 入力中のフォームの値・identifiable の値も入れる
        draft_text = Nokogiri::HTML(pkg.casebooks.html_for("11", draft.subject_no)).text
        expect(draft_text).to include("1971-02-03", "in_progress")
      end
    end
  end

  it "キーオープンの後は data/ の症例の表に群を入れる（データの出力と同じ）", urs: %w[URS-EXP-007] do
    lock_study!
    key_open!
    archive = close!
    Dir.mktmpdir do |dir|
      files = Db::Scope.write(sys, studies: [ study.id ], isolation: :repeatable_read) do |st|
        pkg = Archives::DataPackage.new(st.connection, archive:, study_oid: study.oid, version_id: st.connection.select_value(
          "SELECT edc_study_version_id($1)", "spec", [ study.id ]), snapshot: Time.now.utc.iso8601)
        pkg.write_data(dir).tap { expect(pkg.key_open?).to be(true) }
      end
      expect(files.map { _1[:path] }).to include("csv/wide/SUBJECTS.csv")
      subjects = csv(File.join(dir, "csv/wide/SUBJECTS.csv"))
      allocated = subjects.find { _1["SUBJID"] == done.subject_no }
      expect(allocated["ARMCD"]).to be_present
      expect(allocated["RANDNO"]).to be_present
    end
  end

  it "行を読むときも、DB が要約値を計算し直す完了のときも、同じトランザクションの中で文の上限時間を延ばす（大きな試験では接続の既定の 30 秒を超える）" do
    lock_study!
    archive = close!
    sqls = []
    listener = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| sqls << payload[:sql] }
    # この例は外側のトランザクションの中なので、完了の関数は断る（完了そのものは通しのテスト lifecycle.spec.ts）。見るのは完了の文の前まで
    expect { Archives::Build.blinded(sys, archive) }.to raise_error(ActiveRecord::StatementInvalid, /ARCHIVE_SNAPSHOT/)
    ActiveSupport::Notifications.unsubscribe(listener)
    [ /DECLARE edc_cursor/, /archive_finish\(/ ].each do |sql|
      at = sqls.index { _1.match?(sql) }
      expect(at).to be_present, "#{sql.source} を流していません"
      begun = sqls[0...at].rindex { _1.match?(/\A(BEGIN|SAVEPOINT)/) }
      expect(sqls[begun...at]).to include(Archives::Build::TIMEOUT_SQL), "#{sql.source} の前に上限時間を延ばしていません"
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(listener) if listener
  end

  it "作成に失敗したら 3 回までやり直して失敗を記録し、試験全体の study.lifecycle を持つ人が新しい番号で作り直す",
     urs: %w[URS-EXP-007] do
    lock_study!
    archive = close!
    tries = 0
    allow_any_instance_of(Archives::Package).to receive(:collect) { tries += 1; raise IOError, "置き場所に書けません" } # rubocop:disable RSpec/AnyInstance
    # 失敗の後に読み直して、ほかの処理が先に進めていたら（状態が変わっていたら）失敗を記録せずにやめる
    finds = 0
    allow(Archives::Build).to receive(:find).and_wrap_original do |m, *args|
      finds += 1
      m.call(*args).then { finds == 2 ? _1.merge("status" => "built") : _1 }
    end
    expect(Archives::Build.run(study.id, archive["id"].to_i)).to eq(:skipped)
    expect(tries).to eq(1)
    expect(archives.last["status"]).to eq("requested")
    allow(Archives::Build).to receive(:find).and_call_original

    tries = 0
    expect(Archives::Build.run(study.id, archive["id"].to_i)).to eq(:failed)
    expect(tries).to eq(Archives::Settings::ATTEMPTS)
    expect(archives.last).to include("status" => "failed", "error" => "作成: IOError: 置き場所に書けません")
    expect(Archives::Build.run(study.id, archive["id"].to_i)).to eq(:skipped) # 失敗の後は進めない
    expect(audit_events(study.id).map(&:action)).to include("archive.fail")
    expect(card(dm)[:archive]).to include(status: "failed", retry_url: "/studies/#{study.id}/lifecycle/archive_retry")
    expect(card(lead)[:archive]).to include(retry_url: nil) # 承認の権限だけでは作り直せない

    # 作り直し: 承認の権限だけの人・施設の担当者は断り、DM は新しい番号で依頼してワーカーを積む
    clear_enqueued_jobs
    expect(StudyLifecycle::Requests.retry_archive(web_ctx(lead), study:).code).to eq(:PERMISSION_DENIED)
    expect(StudyLifecycle::Requests.retry_archive(web_ctx(crc), study:).code).to eq(:PERMISSION_DENIED)
    sign_in(dm)
    post retry_archive_study_lifecycle_path(study.id)
    expect(response).to redirect_to(study_lifecycle_path(study.id))
    number = flash[:notice][/arc_[0-9A-Z]{26}/]
    expect(flash[:notice]).to eq(I18n.t("lifecycle.archive.retried", number:))
    expect(archives.map { _1["status"] }).to eq(%w[failed requested])
    expect(archives.last["number"]).to eq(number)
    expect(archive_jobs).to eq([ [ study.id, archives.last["id"].to_i ] ])
    expect(audit_events(study.id).map(&:action)).to include("archive.retry")
    expect(card(dm)[:archive]).to include(number:, status: "requested", retry_url: nil)

    # 作成中は作り直せない
    post retry_archive_study_lifecycle_path(study.id)
    follow_redirect!
    expect(inertia.props[:errors]).to include(lifecycle: I18n.t("lifecycle.errors.ARCHIVE_STATE"))
    expect(archives.size).to eq(2)
  end

  it "検証ツールを実行できない・文書の原本が記録の SHA-256 と違うときは例外（ワーカーがやり直し、だめなら失敗として記録する）" do
    pv = read_scope(study) { StudyVersion.where(study_id: study.id).order(:id).last.spec_json.dig("study", "protocol", "version") }
    call!(ProtocolDocuments::Upload, web_ctx(dm), study:, doc_kind: "protocol", protocol_version: pv, file_name: "p.pdf", bytes: "%PDF-1.7 x")
    lock_study!
    archive = close!
    allow(Archives::Settings).to receive(:python).and_return("/nonexistent/python3")
    expect { Archives::Verify.run(sys, archive) }.to raise_error(Archives::Verify::Error, /検証ツールを実行できません/)
    allow(Archives::Settings).to receive(:python).and_return("true") # 動いても結果を書かない
    expect { Archives::Verify.run(sys, archive) }.to raise_error(Archives::Verify::Error, /検証ツールの結果がありません/)

    allow(FileStore).to receive(:read).and_return("%PDF-1.7 y")
    Dir.mktmpdir do |dir|
      pkg = Archives::Package.new(archive:, dir:, spool: File.join(spool_dir, "spool"))
      expect { Db::Scope.write(sys, studies: [ study.id ], isolation: :repeatable_read) { |st| pkg.collect(st.connection) } }
        .to raise_error(Archives::Package::Error, /SHA-256 が記録と違います/)
    end
  end

  it "表の要約値は 10,000 行ずつの塊の SHA-256 をつないだものの SHA-256（DB・検証ツールと同じ規則。DS-13 7.3）" do
    expect(Archives::Digest.new.result).to eq("rows" => 0, "sha256" => Digest::SHA256.hexdigest(""))
    lines = Array.new(10_001) { "行 #{_1}" }
    d = Archives::Digest.new
    lines.each { d << _1 }
    chunks = lines.each_slice(10_000).map { |c| Digest::SHA256.digest(c.map { "#{_1}\n" }.join) }
    expect(d.result).to eq("rows" => 10_001, "sha256" => Digest::SHA256.hexdigest(chunks.join))
  end
end
