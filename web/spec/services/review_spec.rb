# frozen_string_literal: true

require "rails_helper"

# 電子署名・SDV・フリーズとロック（DS-10）の Rails 側: 署名（再認証の後に sig_sign・sig_sign_batch。まとめての署名は決定 11）、
# 署名のカードと一覧、SDV の記録・取り消し・SDV 後の修正の表示、フリーズ・ロック（かける・フリーズの解除・ロックの解除の申請と承認、
# メール）、ロック中のフォームをエディットチェックから外すこと、署名の毎晩の検証
RSpec.describe "電子署名・SDV・フリーズとロック（DS-10）" do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:dm) { world[1] }
  let!(:site) { enrolling_site!(study, dm, "11") }
  let(:crc) { staff!(study, "CRC", site.site_id) }
  let(:pi) { staff!(study, "PI", site.site_id) }
  let(:mon) { staff!(study, "MONITOR", site.site_id) }
  let(:dm_staff) { staff!(study, "DM") }
  let(:lead) { staff!(study, "LEAD_DM") }

  def session_of(user) = UserSession.find_by(token_digest: UserSession.digest(start_session!(user)))

  def sign(user, ids, session: session_of(user), password: EdcFactory::PASSWORD, type: "subject")
    login = Identity::Reauthenticate.first_in_session?(session) ? user.login : nil
    Signatures::Sign.call(web_ctx(user), session:, study:, target_type: type, target_ids: ids, password:, login:)
  end

  # 再認証の記録は本人の行だけが見える（RLS）
  def reauths(user) = Db::Scope.read(web_ctx(user), studies: []) { SignatureReauth.where(user_id: user.id).order(:id).to_a }

  def rows(sql, *binds) = read_scope(study) { ApplicationRecord.lease_connection.select_all(sql, "spec", [ study.id, *binds ]).to_a }

  def signatures = rows("SELECT * FROM signatures WHERE study_id = $1 AND meaning = 'responsibility' ORDER BY id")

  def cfg = read_scope(study) { Signatures::Settings.for(study.id) }

  def defn = read_scope(study) { DataCapture::Definition.for_version(DataCapture::Definition.current_version(study.id)) }

  def card(subject, user)
    d = defn
    c = cfg
    read_scope(study) do
      Signatures::TargetView.new(ctx: web_ctx(user), study_id: study.id, subject: Subject.includes(:study_site).find(subject.id), defn: d, cfg: c)
                            .subject_card
    end
  end

  def worklist(user, method = :call)
    d = defn
    c = cfg
    read_scope(study) { Signatures::Worklist.new(ctx: web_ctx(user), study_id: study.id, cfg: c, defn: d).public_send(method) }
  end

  def event(subject, oid = "SCR") = read_scope(study) { EventInstance.find_by!(study_id: study.id, subject_id: subject.id, event_oid: oid) }

  # 入力完了でない症例（同意だけ入力中）
  def incomplete_subject!
    subject = register!(web_ctx(crc), study, site)
    scr = open_event!(web_ctx(crc), study, subject, "SCR")
    save_form!(web_ctx(crc), study, scr, "IC", one_row("IC_MAIN", "DSSTDAT" => v(site_today(site))))
    subject
  end

  describe "責任医師の署名", urs: %w[URS-ESG-001 URS-ESG-003 URS-ESG-004] do
    let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }
    let!(:s2) { ready_subject!(study, site, crc, rand_event: false).first }

    it "最初の署名はログイン ID とパスワード、同じセッションの 2 回目はパスワードだけ。カードに署名者・日時・意味を出す" do
      session = session_of(pi)
      expect(sign(pi, [ s1.id ], session:)).to be_success
      result = sign(pi, [ s2.id ], session: session.reload)
      expect(result).to be_success
      expect(result.value[:count]).to eq(1)
      expect(signatures.map { _1["signer_name"] }).to eq([ pi.display_name ] * 2)

      expect(reauths(pi).map { [ _1.id, _1.kind ] }).to eq(signatures.map { _1["reauth_id"] }.zip(%w[id_password password]))

      c = card(s1, pi)
      expect(c).to include(status: "signed", can_sign: false, permitted: true)
      expect(c[:current]).to include(signer_name: pi.display_name, valid: true, batch: 1)
      expect(c[:current][:signed_at]).to end_with("（Asia/Tokyo）")
      expect(c[:meaning]).to eq(Signatures::Settings.meaning_text("responsibility"))
      expect(c[:blockers]).to include("signed")
    end

    it "まとめての署名は 1 回の再認証で症例ごとに署名を残し、監査証跡に件数を書く（決定 11）", urs: %w[URS-ESG-001 URS-ESG-002 URS-ESG-003] do
      result = sign(pi, [ s2.id, s1.id ])
      expect(result).to be_success
      expect(result.value[:count]).to eq(2)
      expect(signatures.map { _1["target_id"] }).to eq([ s1.id, s2.id ].sort) # 症例の順に署名する
      expect(signatures.map { _1["reauth_id"] }.uniq.size).to eq(1)
      audit = audit_events(study.id).select { _1.action == "signature.sign" }
      expect(audit.map { _1.new_value["batch_size"] }).to eq([ 2, 2 ])
      expect(card(s1, pi)[:current][:batch]).to eq(2)
    end

    it "入力完了でない症例を含めば何も署名せず、再認証の記録は使われずに残る" do
      s3 = incomplete_subject!
      result = sign(pi, [ s1.id, s3.id ])
      expect(result.code).to eq(:STATE_CONFLICT)
      expect(result.details[:reason_code]).to eq("SIGNATURE_TARGET_INCOMPLETE")
      expect(signatures).to be_empty
      expect(reauths(pi).map(&:consumed_at)).to eq([ nil ])
      c = card(s3, pi)
      expect(c).to include(can_sign: false)
      expect(c[:blockers]).to include("incomplete")
      expect(c[:incomplete].map { _1[:label] }).to eq([ "スクリーニング / 同意取得" ])
    end

    it "form.sign のない人・入力の誤り・パスワードの誤りは署名しない。入力の誤りでは再認証もしない" do
      expect(sign(crc, [ s1.id ]).code).to eq(:PERMISSION_DENIED)
      expect(reauths(crc)).to be_empty # 権限がなければパスワードを確かめる前に断る
      expect(sign(pi, [ s1.id, s1.id ]).code).to eq(:INVALID_INPUT)
      expect(sign(pi, (1..101).to_a).code).to eq(:INVALID_INPUT)
      expect(reauths(pi)).to be_empty
      wrong = sign(pi, [ s1.id ], password: "Wrong-Pass-123")
      expect(wrong.code).to eq(:REAUTH_REQUIRED)
      expect(signatures).to be_empty
    end

    it "署名の後に値を変えると署名は無効になり、カードと一覧は要再署名を示す。一覧は form.sign を持つ施設の症例だけ", urs: %w[URS-ESG-001 URS-ESG-005] do
      site12 = enrolling_site!(study, dm, "12")
      ready_subject!(study, site12, staff!(study, "CRC", site12.site_id), rand_event: false) # 施設 12 の症例（pi は施設 11 だけ）
      sign(pi, [ s1.id ])
      fi = form_instance(study, event(s1), "IE")
      save_form!(web_ctx(crc), study, event(s1), "IE", one_row("IE_MAIN", "IEYN" => v("N", reason: "原資料の確認")), lock_version: fi.lock_version,
                                                                                                                   complete: true)
      c = card(s1, pi)
      expect(c[:status]).to eq("invalidated")
      expect(c[:history].first).to include(valid: false, invalidated_reason: a_string_including("IE"))
      expect(c[:can_sign]).to be(true)

      list = worklist(pi)
      expect(list[:rows].to_h { [ _1[:subject_no], _1[:state] ] }).to eq(s1.subject_no => "resign", s2.subject_no => "ready")
      expect(worklist(pi, :ready_count)).to eq(2)
      expect(worklist(crc)[:total]).to eq(0)
    end
  end

  describe "SDV", urs: %w[URS-DAT-004] do
    let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

    def sdv_view(user, form_oid)
      d = defn
      c = cfg
      fi = form_instance(study, event(s1), form_oid)
      read_scope(study) do
        subject = Subject.includes(:study_site).find(s1.id)
        Sdv::FormView.new(ctx: web_ctx(user), study_id: study.id, subject:, form_instance: fi, defn: d, cfg: c, lock_level: nil).props
      end
    end

    def item_id(form_oid, item_oid)
      fi = form_instance(study, event(s1), form_oid)
      read_scope(study) { ItemDatum.where(study_id: study.id, form_instance_id: fi.id, item_oid:).pick(Arel.sql("id")) }
    end

    it "モニターが選んだ項目を記録し、値が変わると SDV 後に修正として SDV した値と今の値を示す" do
      view = sdv_view(mon, "IE")
      expect(view[:marks]["IE_MAIN.1.IEYN"]).to include(status: "pending", required: true)
      fi = form_instance(study, event(s1), "IE")
      expect(call!(Sdv::Record, web_ctx(mon), study:, form_instance: fi.id, item_data_ids: [ item_id("IE", "IEYN") ])).to eq(1)
      expect(sdv_view(mon, "IE")[:marks]["IE_MAIN.1.IEYN"]).to include(status: "done", by: mon.display_name)

      save_form!(web_ctx(crc), study, event(s1), "IE", one_row("IE_MAIN", "IEYN" => v("N", reason: "原資料の確認")),
                 lock_version: form_instance(study, event(s1), "IE").lock_version, complete: true)
      mark = sdv_view(mon, "IE")[:marks]["IE_MAIN.1.IEYN"]
      expect(mark).to include(status: "modified", prev_version: 1)
      expect(mark[:previous]).to start_with("Y")

      list = read_scope(study) { Sdv::Worklist.new(ctx: web_ctx(mon), study_id: study.id, filters: { status: "modified" }).call }
      expect(list[:rows].size).to eq(1)
      row = list[:rows].first
      expect(row[:sdv_status]).to eq("modified")
      expect(row[:modified].first).to include(previous: a_string_starting_with("Y"), current: a_string_starting_with("N"))
      expect(row).to include(subject_no: s1.subject_no, required: a_value > 0, done: a_value < row[:required])
      expect(audit_events(study.id).map(&:action)).to include("sdv.record")
    end

    it "一覧は状態・施設・症例番号で絞り、件数は頁によらず、ホームの件数は未了の件数と同じ" do
      ctx = web_ctx(mon)
      worklist = ->(filters = {}, page = 1) { read_scope(study) { Sdv::Worklist.new(ctx:, study_id: study.id, filters:, page:).call } }
      all = worklist.({ status: "all" })
      form_ids = all[:rows].map { _1[:form_instance_id] }
      expect(all[:total]).to eq(form_ids.size).and be > 1
      expect(form_ids.uniq.size).to eq(form_ids.size)
      expect(all[:rows].map { [ _1[:required].positive?, _1[:sdv_status] ] }.uniq).to eq([ [ true, "pending" ] ])
      expect(worklist.({ status: "done" })).to include(total: 0, rows: [])

      ecog = form_instance(study, event(s1), "ECOG")
      call!(Sdv::Record, web_ctx(mon), study:, form_instance: ecog.id, item_data_ids: nil)
      expect(worklist.({ status: "done" })[:rows].map { _1.values_at(:form_instance_id, :sdv_status) }).to eq([ [ ecog.id, "done" ] ])
      expect(worklist.()[:rows].map { _1[:form_instance_id] }).to eq(form_ids - [ ecog.id ])
      expect(read_scope(study) { Sdv::Worklist.new(ctx:, study_id: study.id).todo_count }).to eq(form_ids.size - 1)

      expect(worklist.({ status: "all", q: s1.subject_no })[:total]).to eq(form_ids.size)
      expect(worklist.({ status: "all", q: "NONE" })[:total]).to eq(0)
      expect(worklist.({ status: "all", site: site.id.to_s })[:total]).to eq(form_ids.size)
      expect(worklist.({ status: "all", site: "0" })[:total]).to eq(0)
      expect(worklist.({ status: "all" }, 2)).to include(total: form_ids.size, page: 2, rows: [])
    end

    it "フォーム全体を記録し、誤りは理由を付けて取り消す。権限のない人・ロック中は記録できない" do
      fi = form_instance(study, event(s1), "ECOG")
      expect(call!(Sdv::Record, web_ctx(mon), study:, form_instance: fi.id, item_data_ids: nil)).to eq(2)
      record_id = sdv_view(mon, "ECOG")[:marks]["ECOG_MAIN.1.ECOG101"][:record_id]
      expect(Sdv::Revoke.call(web_ctx(mon), study:, record: record_id, reason: "x").code).to eq(:REASON_REQUIRED)
      expect(Sdv::Revoke.call(web_ctx(mon), study:, record: record_id, reason: "別の症例と取り違えた")).to be_success
      expect(sdv_view(mon, "ECOG")[:marks]["ECOG_MAIN.1.ECOG101"][:status]).to eq("pending")
      expect(audit_events(study.id).map(&:action)).to include("sdv.revoke")

      expect(Sdv::Record.call(web_ctx(crc), study:, form_instance: fi.id).code).to eq(:PERMISSION_DENIED)
      expect(sdv_view(crc, "ECOG")).to be_nil
      call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "form", target_id: fi.id, level: "lock", reason: "固定する")
      locked = Sdv::Record.call(web_ctx(mon), study:, form_instance: fi.id)
      expect(locked.details[:reason_code]).to eq("FORM_LOCKED")
    end
  end

  describe "フリーズとロック", urs: %w[URS-LCK-001 URS-LCK-002 URS-LCK-003 URS-LCK-004] do
    let!(:s1) { ready_subject!(study, site, crc, rand_event: false).first }

    def menu(user, scope, target_id) = read_scope(study) do
      Locks::View.new(ctx: web_ctx(user), study:).menu(target: Locks::Target.resolve(study.id, scope, target_id))
    end

    def apply(user, scope, target_id, level, reason: "データの固定") =
      Locks::Apply.call(web_ctx(user), study:, scope:, target_id:, level:, reason:)

    it "フリーズ中は値を変えられず、署名はできる。フリーズは理由だけで解除する", urs: %w[URS-LCK-001 URS-LCK-003] do
      lock_id = apply(dm_staff, "subject", s1.id, "freeze").value
      m = menu(dm_staff, "subject", s1.id)
      expect(m).to include(level: "freeze", can_apply: %w[lock])
      expect(m[:locks].first).to include(id: lock_id, own: true, can_release: true, can_request: false)
      expect(menu(crc, "subject", s1.id)).to include(level: "freeze", can_apply: [])

      changed = save_form(web_ctx(crc), study, event(s1), "IE", one_row("IE_MAIN", "IEYN" => v("N", reason: "確認")), complete: true)
      expect(changed.details[:reason_code]).to eq("FORM_FROZEN")
      expect(sign(pi, [ s1.id ])).to be_success

      expect(Locks::Release.call(web_ctx(dm_staff), study:, lock: lock_id, reason: "y").code).to eq(:REASON_REQUIRED)
      expect(Locks::Release.call(web_ctx(dm_staff), study:, lock: lock_id, reason: "確認が終わった")).to be_success
      expect(menu(dm_staff, "subject", s1.id)[:level]).to be_nil
      expect(audit_events(study.id).map(&:action)).to include("data.freeze", "data.unfreeze")
    end

    it "未解決のクエリがあればロックできず、ロック中は署名の理由に出る。解除は申請と別の人の承認で、メールで知らせる", urs: %w[URS-LCK-002 URS-LCK-004] do
      ie = form_instance(study, event(s1), "IE")
      call!(Queries::Raise, web_ctx(mon), study:, form_instance: ie.id, group: "IE_MAIN", row: 1, item: "IEYN", text: "原資料をご確認ください。")
      denied = apply(dm_staff, "form", ie.id, "lock")
      expect(denied.details[:reason_code]).to eq("OPEN_QUERIES")
      expect(apply(crc, "form", ie.id, "freeze").code).to eq(:PERMISSION_DENIED)

      ecog = form_instance(study, event(s1), "ECOG")
      lock_id = apply(dm_staff, "form", ecog.id, "lock").value
      expect(card(s1, pi)[:blockers]).to include("locked")
      expect(menu(dm_staff, "form", ecog.id)[:locks].first).to include(can_release: false, can_request: true)
      expect(Locks::Release.call(web_ctx(dm_staff), study:, lock: lock_id, reason: "直す", kind: :release).details[:reason_code])
        .to eq("UNLOCK_APPROVAL_REQUIRED")

      lead
      ActionMailer::Base.deliveries.clear
      request_id = call!(Locks::Release, web_ctx(dm_staff), study:, lock: lock_id, reason: "ECOG の転記の誤りを直す", kind: :request)
      mails = sent_mails
      expect(mails.map { _1[:to] }).to include(lead.email)
      expect(mails.map { _1[:to] }).not_to include(dm_staff.email)
      expect(mails.first[:body]).to include(study.oid, dm_staff.display_name)
      expect(mails.first[:body]).not_to include(s1.subject_no, "転記の誤り")
      expect(menu(dm_staff, "form", ecog.id)[:locks].first[:request]).to include(own: true)

      expect(Locks::Decide.call(web_ctx(dm_staff), study:, request: request_id, approve: true, comment: "承認").code).to eq(:PERMISSION_DENIED)
      expect(Locks::Decide.call(web_ctx(lead), study:, request: request_id, approve: true, comment: "x").code).to eq(:REASON_REQUIRED)
      ActionMailer::Base.deliveries.clear
      expect(Locks::Decide.call(web_ctx(lead), study:, request: request_id, approve: true, comment: "内容を確認した")).to be_success
      expect(menu(dm_staff, "form", ecog.id)[:level]).to be_nil
      decided = sent_mails
      expect(decided.map { _1[:to] }).to eq([ dm_staff.email ])
      expect(decided.first[:subject]).to include(I18n.t("locks.decisions.approve", locale: :ja))
      expect(audit_events(study.id).map(&:action)).to include("data.lock", "data.unlock_request", "data.unlock_approve")
    end

    it "申請者本人は承認できない（承認の権限を持っていても）", urs: %w[URS-LCK-004] do
      both = staff!(study, "DM")
      grant!(both, spec_role(study, "LEAD_DM"))
      ecog = form_instance(study, event(s1), "ECOG")
      lock_id = apply(both, "form", ecog.id, "lock").value
      lead
      ActionMailer::Base.deliveries.clear
      request_id = call!(Locks::Release, web_ctx(both), study:, lock: lock_id, reason: "直すため", kind: :request)
      expect(sent_mails.map { _1[:to] }).to eq([ lead.email ]) # 申請した本人には承認の依頼を送らない
      own = Locks::Decide.call(web_ctx(both), study:, request: request_id, approve: true, comment: "自分で承認")
      expect(own.code).to eq(:SOD_VIOLATION)
      approver = lead
      list = read_scope(study) { Locks::View.new(ctx: web_ctx(both), study:).list }
      expect(list[:locks].first).to include(can_decide: false)
      expect(read_scope(study) { Locks::View.new(ctx: web_ctx(approver), study:).list }[:locks].first).to include(can_decide: true)
    end

    it "試験全体のフリーズは全施設の form.lock を持つ人だけがかけ、症例の登録も止める", urs: %w[URS-LCK-001] do
      site_dm = staff!(study, "DM", site.site_id) # 施設 11 だけの form.lock
      expect(menu(site_dm, "study", nil)[:can_apply]).to eq([]) # 試験の画面のメニューにも出さない
      expect(menu(site_dm, "subject", s1.id)[:can_apply]).to eq(%w[freeze lock])
      expect(apply(site_dm, "study", nil, "freeze").code).to eq(:PERMISSION_DENIED)
      expect(apply(dm_staff, "study", nil, "freeze")).to be_success
      expect(menu(crc, "study", nil)[:level]).to eq("freeze")
      expect(Subjects::Register.call(web_ctx(crc), study:, study_site: site).details[:reason_code]).to eq("FORM_FROZEN")
    end
  end

  describe "ロック中のフォームとエディットチェック（DS-10 6.1、DS-06）", urs: %w[URS-LCK-002] do
    it "ロック中のフォームの評価単位は全例バッチで評価せず、外した数を実行の記録に残す" do
      subject = register!(web_ctx(crc), study, site)
      scr = open_event!(web_ctx(crc), study, subject, "SCR")
      save_form!(web_ctx(crc), study, scr, "VS", one_row("VS_MAIN", "VSDAT" => v(site_today(site)), "SYSBP" => v("230"), "DIABP" => v("80")))
      vs = form_instance(study, scr, "VS")
      call!(Locks::Apply, web_ctx(dm_staff), study:, scope: "form", target_id: vs.id, level: "lock", reason: "固定する")
      before = rows("SELECT count(*) AS n FROM check_results WHERE study_id = $1").first["n"]

      Checks::Batch.perform(study_id: study.id, run_id: Checks::Batch.request!(kind: "nightly", study_id: study.id))
      run = rows("SELECT * FROM check_runs WHERE study_id = $1 ORDER BY id DESC LIMIT 1").first
      expect(run).to include("status" => "done")
      expect(run["skipped_locked"]).to be_positive
      expect(rows("SELECT count(*) AS n FROM check_results WHERE study_id = $1").first["n"]).to eq(before)
      finish = audit_events(study.id).select { _1.action == "check_run.finish" }.last
      expect(finish.new_value["skipped_locked"]).to eq(run["skipped_locked"])
    end
  end

  describe "署名の毎晩の検証（DS-10 4.3）", urs: %w[URS-ESG-002] do
    it "有効な署名を検証して記録し、不一致があれば QA（audit.read）に件数と署名の ID だけを知らせる" do
      s1 = ready_subject!(study, site, crc, rand_event: false).first
      sign(pi, [ s1.id ])
      result = Signatures::Verify.run(study.id)
      expect(result).to include(checked: 1, mismatches: 0, ids: [])
      expect(rows("SELECT kind, result FROM sig_verifications WHERE study_id = $1")).to eq([ { "kind" => "nightly", "result" => "match" } ])
      expect { Signatures::Verify.nightly! }.to have_enqueued_job(Signatures::VerifyJob).with(study.id)

      lead
      ActionMailer::Base.deliveries.clear
      Db::Scope.write(RequestContext.system, studies: [ study.id ]) do
        Signatures::Verify.notify(ApplicationRecord.lease_connection, study.id, [ 41, 42 ])
      end
      mails = sent_mails
      expect(mails.map { _1[:to] }).to include(lead.email)
      expect(mails.first[:body]).to include(study.oid, "41, 42")
      expect(mails.first[:body]).not_to include(s1.subject_no)
    end
  end
end
