# frozen_string_literal: true

module Release
  # 本番の結果の知らせの送付（DS-11 9 章。2026-12-13 のユーザーの選択で決定 10 を変更: UAT の人が結果を写さず、UAT のシステムが
  # 本番の知らせを確かめて記録する）。承認・却下のコミットの後に、本文（Release::ResultNotice）を本番の鍵で署名して UAT の結果の
  # 受け取り箱（Release::ResultBox）に置き、release_result_sent で送付を記録する（本文の SHA-256・鍵 ID・置き場所。1 回だけ）。
  # 置く処理は DB のトランザクションの外。置けなければ記録せず、申請の画面の「結果の知らせを送り直す」で送り直す。
  # 同じ知らせがすでに置いてあれば（前の送付が記録の前に止まった）、置き直さず、置いてあるものの値を記録する
  #
  #   Release::SendResult.call(ctx, study:, request:)   # => Result(value: 置き場所。送付済みなら nil)
  #   Release::SendResult.import_failed(oid, package_no, message)   # 取り込めなかった（署名を確かめられたものだけ。DB には記録しない）
  module SendResult
    SENT_SQL = "SELECT 1 FROM release_result_sent($1, $2, $3, $4, $5)" # 戻り値のない関数（void）

    module_function

    def call(ctx, study:, request:)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      cr_id = Integer(request.to_s, exception: false) or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "release.approve", study: study_id) unless ctx.actor.system?
      oid, import, body = Db::Scope.read(ctx, studies: [ study_id ]) do
        cr = ChangeRequest.find_by(study_id:, id: cr_id, kind: "publish") or raise ServiceError.new(:NOT_FOUND)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("release.errors.not_decided")) unless %w[approved rejected].include?(cr.status)

        import = ReleaseImport.find_by!(study_id:, change_request_id: cr.id)
        oid = Study.find(study_id).oid
        [ oid, import, body_for(cr, import, oid) ]
      end
      return Result.success(nil) if import.result_sent_at

      files = existing(oid, import.package_no) || place(oid, import.package_no, body)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        ApplicationRecord.lease_connection.select_value(SENT_SQL, "Release", [ study_id, cr_id, Digest::SHA256.hexdigest(files[:body_text]),
                                                                               files[:key_id], files[:key] ])
      end
      Result.success(files[:key])
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    rescue ResultNotice::Invalid, Box::Error, SystemCallError, AwsCalls::Error, OpenSSL::PKey::PKeyError => e
      Rails.logger.error("[release] 申請 CR-#{cr_id} の結果の知らせを送れませんでした: #{e.class}: #{e.message}")
      Result.failure(:STATE_CONFLICT, I18n.t("release.errors.result_send_failed"), { reason_code: "RELEASE_RESULT_SEND_FAILED" })
    end

    # 承認か却下の結果。決めた人は申請の決定者（承認は署名した人）
    def body_for(cr, import, oid)
      approved = cr.status == "approved"
      { "format" => ResultNotice::FORMAT, "package" => import.package_no, "study" => { "oid" => oid },
        "result" => approved ? "published" : "rejected", "label" => (import.version_label if approved),
        "comment" => cr.decision_comment.presence, "decided_at" => cr.decided_at.utc.iso8601,
        "decided_by" => User.find(cr.decided_by).login, "source" => approved ? "approve" : "reject" }
    end

    def existing(oid, package_no)
      key = ResultBox.key_for(oid, package_no)
      return nil unless ResultBox.exist?(key)

      parsed = ResultNotice.parse(ResultBox.read(key))
      key_id = ResultNotice.verify(parsed) or raise ResultNotice::Invalid, "置いてある結果の知らせの署名を確かめられません"

      { key:, key_id:, body_text: parsed.body_text }
    end

    def place(oid, package_no, body)
      bytes, body_text, key_id = ResultNotice.build(body)
      { key: ResultBox.put(oid, package_no, bytes), key_id:, body_text: }
    end

    # 署名を確かめられたパッケージを取り込めなかった（申請を作らないため DB には記録しない。ログと全体の管理者へのメールは
    # 取り込みの処理が出す）。UAT はこれを却下として記録し、次のパッケージを作れるようになる
    def import_failed(oid, package_no, message)
      body = { "format" => ResultNotice::FORMAT, "package" => package_no, "study" => { "oid" => oid }, "result" => "rejected",
               "comment" => I18n.t("release.result_notice.import_failed", message: message.to_s[0, 900], locale: :ja),
               "decided_at" => Time.current.utc.iso8601, "source" => "import_failed" }
      key = ResultBox.key_for(oid, package_no)
      ResultBox.exist?(key) ? key : place(oid, package_no, body)[:key]
    rescue ResultNotice::Invalid, Box::Error, SystemCallError, AwsCalls::Error, OpenSSL::PKey::PKeyError => e
      Rails.logger.error("[release] #{package_no} の取り込めなかった知らせを送れませんでした: #{e.class}: #{e.message}")
      nil
    end
  end
end
