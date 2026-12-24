# frozen_string_literal: true

module Release
  # 公開の承認（DS-11 7.1、決定 11）。本番の画面・人だけ。試験全体の release.approve。承認者が申請者・作成者でないこと（職務分離。
  # manifest のログイン ID で照合する）・再認証（DS-02 8 章。そのセッションで最初の署名はログイン ID とパスワード）を確かめ、
  # release_approve が公開版・承認の署名・申請の決定・移行の記録（pending）・監査証跡 release.approve を作る。
  # コミットの後に Release::MigrateJob がフォーム（OID）ごとに付け替える（その間、付け替えていないフォームは入力できない）。
  # あわせて UAT に結果の知らせを送る（Release::SendResult。送れなくても承認はそのまま。申請の画面から送り直す）
  #
  #   Release::Approve.call(ctx, session:, study:, request:, password:, login: nil, comment: nil)
  #   # => Result(value: 公開版（StudyVersion）)。再認証の誤りは REAUTH_REQUIRED（details[:locked]）
  #
  # 再認証と承認は別のトランザクション（Signatures::Sign と同じ）。承認が失敗しても再認証の記録は使われずに 2 分で使えなくなる
  module Approve
    SQL = "SELECT release_approve($1, $2, $3, $4)"

    module_function

    def call(ctx, session:, study:, request:, password:, login: nil, comment: nil)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      cr_id = Integer(request.to_s, exception: false) or raise ServiceError.new(:NOT_FOUND)
      comment = comment.to_s.strip.presence
      raise ServiceError.new(:INVALID_INPUT, I18n.t("release.errors.comment_long")) if comment && comment.length > 1000

      Access::Policy.authorize!(ctx, "release.approve", study: study_id)
      Db::Scope.read(ctx, studies: [ study_id ]) { check_request!(ctx, study_id, cr_id) }
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        version = Db::Scope.write(ctx, studies: [ study_id ]) do
          id = ApplicationRecord.lease_connection.select_value(SQL, "Release", [ study_id, cr_id, reauth_id, comment ])
          StudyVersion.find_by!(study_id:, id:)
        end
        MigrateJob.perform_later(study_id, version.id)
        notice = SendResult.call(ctx, study: study_id, request: cr_id)
        Rails.logger.error("[release] CR-#{cr_id} の承認の結果の知らせを送れませんでした: #{notice.message}") unless notice.success?
        version
      end
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # 再認証を無駄にしないよう、申請と職務分離を先に確かめる（DB も確かめる）
    def check_request!(ctx, study_id, cr_id)
      request = ChangeRequest.find_by(study_id:, id: cr_id, kind: "publish") or raise ServiceError.new(:NOT_FOUND)
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("release.errors.decided")) unless request.pending?

      manifest = request.payload.is_a?(Hash) ? request.payload : {}
      logins = [ manifest["requested_by"], *Array(manifest["authors"]) ].compact.map(&:downcase)
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("release.errors.sod")) if logins.include?(ctx.actor.login.downcase)
    end
  end
end
