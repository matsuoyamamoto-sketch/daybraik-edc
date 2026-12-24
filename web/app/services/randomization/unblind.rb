# frozen_string_literal: true

module Randomization
  # 緊急キーオープン（DS-09 8 章、URS-RND-009。ユーザーの決定 16: 症例の詳細のボタン→ダイアログ）。症例の施設の
  # rand.emergency_unblind。理由（5〜1000 文字）と署名の再認証（DS-02 8 章）の後、非盲検の接続（edc_unblinded）で
  # rand_emergency_unblind を呼ぶ。DB が再認証の記録の消費・開示の記録・アクセスログ・監査証跡・署名を書き、その症例の群だけを返す
  # （同じ症例の再割付ではすべての段の群を段の順に。DS-09 決定 23）。
  # 群は画面のダイアログにだけ出す（記録にもメールにも書かない。再表示は実行し直す＝記録が増える）
  #
  #   Randomization::Unblind.call(ctx, session:, study:, subject:, reason:, password:, login: nil)
  #   # => Result(value: { arms: [{ stage:, code:, name:, allocation_no: }, ...], allocation_no:, subject_no: })
  #
  # 再認証と開示は別のトランザクション（再認証の記録は主の接続、開示は非盲検の接続）。開示に失敗しても再認証の記録は使われずに
  # 残り、2 分で使えなくなる（DS-10 4.5）。入力の誤りで再認証を無駄にしないよう、理由・権限・割付済みを先に確かめる
  module Unblind
    REASON = (5..1000)
    ALLOCATION_SQL = "SELECT allocation_no FROM allocations WHERE study_id = $1 AND subject_id = $2 AND stage = 1"
    CALL_SQL = "SELECT out_stage, out_allocation_no, out_arm FROM rand_emergency_unblind($1, $2, $3, $4)"

    module_function

    def call(ctx, session:, study:, subject:, reason:, password:, login: nil)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      subject_id = Integer(subject.respond_to?(:id) ? subject.id : subject, exception: false)
      reason = reason.to_s.strip
      raise ServiceError.new(:INVALID_INPUT, I18n.t("randomization.unblind.reason_length")) unless REASON.cover?(reason.length)

      target = Db::Scope.read(ctx, studies: [ study_id ]) { load_target(ctx, study_id, subject_id) }
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        rows = Db::Scope.unblinded(ctx, studies: [ study_id ]) do |scope|
          found = scope.connection.select_rows(CALL_SQL, "Randomization", [ study_id, target[:subject].id, reason, reauth_id ])
          Notice.queue(target[:recipients], :emergency_unblind, study: target[:study_oid], site: target[:subject].study_site.site_code,
                                                                at: Time.current.iso8601, by: ctx.actor.display_name, url: target[:url])
          found
        end
        arms = rows.map do |stage, no, code|
          { stage: stage.to_i, code:, name: Design.arm_name(target[:defn], code, stage: stage.to_i), allocation_no: no }
        end
        { arms:, allocation_no: target[:allocation_no], subject_no: target[:subject].subject_no }
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def load_target(ctx, study_id, subject_id)
      subject = Subject.includes(:study_site).find_by(study_id:, id: subject_id) or raise ServiceError.new(:NOT_FOUND)
      site_id = subject.study_site.site_id
      Access::Policy.authorize!(ctx, "data.view", study: study_id, site: site_id)
      Access::Policy.authorize!(ctx, "rand.emergency_unblind", study: study_id, site: site_id)
      no = ApplicationRecord.lease_connection.select_value(ALLOCATION_SQL, "Randomization", [ study_id, subject.id ])
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("randomization.errors.NOT_RANDOMIZED"), { reason_code: "NOT_RANDOMIZED" }) unless no

      version = DataCapture::Definition.current_version(study_id)
      defn = version && DataCapture::Definition.for_version(version)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("randomization.errors.RANDOMIZATION_NOT_CONFIGURED")) unless Design.any?(defn)

      # 群の名前は割付をまたいで引く（群ごとの割付。1 段目の群のコードは割付をまたいで別。DS-09 決定 22）
      { subject:, allocation_no: no, defn:, study_oid: Study.find(study_id).oid, recipients: Notice.recipients(study_id, opens: "data.view", site_id:),
        url: Notice.url(Rails.application.routes.url_helpers.subject_path(study_id, subject.id)) }
    end
  end
end
