# frozen_string_literal: true

module Db
  # DB の規則違反（トリガ・検査制約）を業務のエラーに変える（DDL の冒頭の SQLSTATE の約束。例: 03_study_build.sql）
  #   23514 check_violation                → INVALID_INPUT
  #   42501 insufficient_privilege         → PERMISSION_DENIED（メッセージが SOD_VIOLATION で始まれば SOD_VIOLATION）
  #   55000 object_not_in_prerequisite_state → STATE_CONFLICT
  # 一意制約（23505）は意味が表ごとに違う（改訂番号の衝突は STALE_OBJECT など）ため、各サービスで扱う。
  # 終了した試験への書き込み（STUDY_CLOSED。DS-13 4.3。前からある表ごとの拒否を含む）は、表の名前を含む DB の文の代わりに分かる文にする。
  module Errors
    CODES = { "23514" => :INVALID_INPUT, "42501" => :PERMISSION_DENIED, "55000" => :STATE_CONFLICT }.freeze
    # 13 の前からある表ごとの拒否（施設・クエリ・版の下書きなど。「<表>: 試験の状態が closed のため…」）も終了した試験への書き込み
    CLOSED_STUDY = /試験の状態が (?:closed|archived|disposed) のため/

    module_function

    # DB の規則違反を Result の失敗にする（rescue ActiveRecord::StatementInvalid の中で使う）。変えられないものは、そのまま上げる
    def failure(error)
      se = service_error(error) or raise error
      Result.failure(se.code, se.message, se.details)
    end

    # 変えられないものは nil
    def service_error(error)
      pg = error.cause
      return nil unless pg.respond_to?(:result) && pg.result

      code = CODES[pg.result.error_field(PG::Result::PG_DIAG_SQLSTATE)]
      return nil unless code

      message = pg.result.error_field(PG::Result::PG_DIAG_MESSAGE_PRIMARY).to_s
      code = :SOD_VIOLATION if code == :PERMISSION_DENIED && message.start_with?("SOD_VIOLATION")
      # メッセージの先頭のコード（PLAN_EXPIRED: …、NOT_AVAILABLE_IN_ENV: … など）は details に残す（MCP のエラーコードにする。DS-08 4 章）。
      # 文の中の権限のコード（site.manage など）は、ロールの画面と同じ権限の名前にする（Access::PermissionText）
      reason_code = message[/\A([A-Z][A-Z_]+): /, 1]
      reason_code ||= "STUDY_CLOSED" if code == :STATE_CONFLICT && message.match?(CLOSED_STUDY)
      text = reason_code == "STUDY_CLOSED" ? closed_text(message) : Access::PermissionText.humanize(message.sub(/\A[A-Z_]+: /, ""))
      ServiceError.new(code, text, reason_code ? { reason_code: } : {})
    end

    # 終了した試験への書き込み（DS-13 4.3）。DB の文は表の名前を含むため、画面には分かる文を出す（2026-12-18 のユーザーの選択「帯と
    # 分かる文」）。アーカイブの作成中・削除の途中の付与の取り消しは別の文
    def closed_text(message)
      message.include?("付与を取り消せません") ? I18n.t("lifecycle.errors.revoke_busy") : I18n.t("lifecycle.errors.STUDY_CLOSED")
    end

    def sqlstate(error)
      pg = error.cause
      pg.respond_to?(:result) && pg.result ? pg.result.error_field(PG::Result::PG_DIAG_SQLSTATE) : nil
    end
  end
end
