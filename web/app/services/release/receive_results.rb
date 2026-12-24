# frozen_string_literal: true

module Release
  # 本番の結果の知らせを受け取り、UAT 側の結果を記録する（DS-11 9 章。2026-12-13 のユーザーの選択で決定 10 を変更: 「申請して
  # 送付する」の後に UAT の人が結果を写さない。最終の確認は本番の承認で行う）。システム（経路 system）が結果の受け取り箱
  # （Release::ResultBox）の知らせを古い順に:
  #   1. processed/ へ移す（2 つのワーカーが同じものを使わない）
  #   2. 形を確かめ（Release::ResultNotice）、本文の署名を本番の公開鍵で確かめる（鍵 ID と本文の SHA-256 を記録する）
  #   3. 置き場所の試験 OID・パッケージ ID が本文と同じで、UAT にそのパッケージがあることを確かめる
  #   4. release_package_receive_result（published なら UAT 側の公開版を作る。番号・基準は DB が照合する）
  #   5. パッケージを送った人に「本番の結果」をメールで知らせる
  # すでに同じ結果を記録していれば（届かないときに画面で記録した）何もしない。違う結果を記録していれば、使えなかったものとする。
  # 使えなかったものは failed/ へ移して理由を書き、ログと全体の管理者（user.admin）へのメールに出す。
  # 動かすのは結果の受け取り箱に置かれたときと数分ごと、手元では bin/rails edc:jobs:release_results と、
  # リリースの画面を開いたとき（その試験の知らせだけ）
  #
  #   Release::ReceiveResults.run!                 # => [Outcome, ...]
  #   Release::ReceiveResults.run!(study_id: 3)    # その試験の知らせだけ
  module ReceiveResults
    Outcome = Data.define(:key, :status, :study_id, :package_no, :result, :message)
    RECEIVE_SQL = "SELECT release_package_receive_result($1, $2, $3, $4, $5, $6, $7, $8, $9)"

    class Rejected < StandardError; end

    module_function

    def run!(study_id: nil)
      raise ServiceError.new(:PERMISSION_DENIED, I18n.t("release.receive.production")) if Mcp::Settings.env == "production"

      oid = study_id && Db::Scope.read(RequestContext.system, studies: [ Integer(study_id) ]) { Study.find(study_id).oid }
      ResultBox.pending(oid:).filter_map { receive(_1) }
    end

    def receive(key)
      study_id = nil
      claimed = ResultBox.claim(key) or return nil
      parsed = ResultNotice.parse(ResultBox.read(claimed))
      key_id = ResultNotice.verify(parsed) or raise Rejected, I18n.t("release.receive.bad_signature")
      body = parsed.body
      oid = body.dig("study", "oid")
      _box, folder, file = claimed.split("/")
      raise Rejected, I18n.t("release.receive.folder_mismatch", oid:) unless folder == oid && file == "#{body['package']}#{ResultBox::EXT}"

      study_id = ImportPackage.study_id_for(oid) or raise Rejected, I18n.t("release.receive.no_study", oid:)
      pkg = Db::Scope.read(RequestContext.system, studies: [ study_id ]) do
        ReleasePackage.find_by(study_id:, package_no: body["package"])
      end
      raise Rejected, I18n.t("release.receive.no_package", package: body["package"]) unless pkg
      return already(claimed, study_id, pkg, body) if pkg.result

      Db::Scope.write(RequestContext.system, studies: [ study_id ]) do
        ApplicationRecord.lease_connection.select_value(RECEIVE_SQL, "Release", [
          study_id, pkg.package_no, body["result"], body["label"], body["comment"], Digest::SHA256.hexdigest(parsed.body_text), key_id,
          body["decided_by"], body["decided_at"]
        ])
        queue_notice(study_id, pkg, body, oid)
      end
      Rails.logger.info("[release] #{claimed}: 試験 #{oid} のパッケージ #{pkg.package_no} の本番の結果（#{body['result']}）を記録しました")
      Outcome.new(key: claimed, status: :recorded, study_id:, package_no: pkg.package_no, result: body["result"], message: nil)
    rescue ActiveRecord::StatementInvalid => e
      se = Db::Errors.service_error(e) or raise
      failed(claimed, study_id, [ se.details[:reason_code], se.message ].compact.join(": "))
    rescue Rejected, ResultNotice::Invalid => e
      failed(claimed, study_id, e.message)
    end

    # 記録済み（届かないときに画面で記録した）。同じ結果なら何もしない。違えば知らせる
    def already(key, study_id, pkg, body)
      same = pkg.result == body["result"] && (pkg.result != "published" || pkg.result_label == body["label"])
      unless same
        raise Rejected, I18n.t("release.receive.conflict", package: pkg.package_no, recorded: I18n.t("release.results.#{pkg.result}"),
                                                           notice: I18n.t("release.results.#{body['result']}"))
      end

      Rails.logger.info("[release] #{key}: パッケージ #{pkg.package_no} は同じ結果を記録済みのため何もしません")
      Outcome.new(key:, status: :already, study_id:, package_no: pkg.package_no, result: body["result"], message: nil)
    end

    # パッケージを送った人（いなければ作った人）に本番の結果を知らせる
    def queue_notice(study_id, pkg, body, oid)
      user = User.find_by(id: pkg.sent_by || pkg.created_by)
      return unless user&.email

      Notify.mail(ReleaseMailer, :result_received, to: user.email, locale: user.locale, time_zone: user.time_zone, study: oid,
                                                   label: pkg.expected_label, package: pkg.package_no, result: body["result"],
                                                   decided_by: body["decided_by"] || "-", comment: body["comment"].to_s[0, 300],
                                                   at: body["decided_at"],
                                                   url: "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.release_path(study_id)}")
    end

    def failed(key, study_id, message)
      to = ResultBox.fail!(key, message) || key
      Rails.logger.error("[release] 本番の結果の知らせ #{key} を記録できませんでした: #{message}")
      Notify.deliver([ [ :admins, ReleaseMailer, :result_failed, { key: to, message: message.to_s[0, 500], at: Time.current.iso8601 } ] ])
      Outcome.new(key: to, status: :failed, study_id:, package_no: nil, result: nil, message:)
    end
  end
end
