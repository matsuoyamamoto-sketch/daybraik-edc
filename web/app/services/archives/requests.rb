# frozen_string_literal: true

module Archives
  # 全体のアーカイブの画面の、保存期間の延長と廃棄の申請と承認（DS-13 6.4・11.2。段階 16 の 16-5。2026-12-18 のユーザーの選択
  # 「2 つに分ける」「承認の後にワーカーが自動で」）。全体の archive.manage を持つ人が理由（延長は新しい満了日も）を付けて申請し（署名なし）、
  # 全体の archive.approve を持つ別の人が電子署名（再認証）で承認する。却下（理由）と申請した本人の取り下げは署名なし。条件・署名・効果・
  # 監査証跡は DB（study_lifecycle_request・study_lifecycle_approve・study_lifecycle_reject・study_lifecycle_withdraw。全体の読み取りの
  # 文脈）。申請のときは承認できる人に、承認・却下のときは申請した人にメールで知らせる（Archives::Notice。理由・コメントは書かない）。
  #
  #   Requests.request(ctx, archive:, kind:, reason:, retain_until: nil)                  # => Result(value: 申請の ID)
  #   Requests.approve(ctx, session:, archive:, request:, comment:, password:, login: nil) # => Result(value: 種類)
  #   Requests.reject(ctx, archive:, request:, comment:)
  #   Requests.withdraw(ctx, archive:, request:)
  #   Requests.download_key(ctx, archive:, file:)                                        # => Result(value: 置き場所のキー)
  #
  # archive はアーカイブの番号（arc_…）。申請できるのは試験の今のアーカイブ（失敗・無効を除く）だけ。承認のコミットの後に、廃棄は
  # Archives::DisposeJob（保持期限が過ぎてから消して記録する）、延長は Archives::ObjectLockJob（保持期限を延ばし直す）を積む。
  # 再認証と承認は別のトランザクション（StudyLifecycle::Requests と同じ）。入力の誤りで再認証を無駄にしないよう、先に確かめる（DB も確かめる）
  module Requests
    extend Db::Connection

    KINDS = %w[dispose extend].freeze
    REASON = StudyLifecycle::Requests::REASON
    COMMENT_MAX = StudyLifecycle::Requests::COMMENT_MAX
    # 延長の新しい満了日の上限（終了の承認日から。URS-REC-002。DB の edc_retention_extend_problem と同じ）
    MAX_YEARS = 25
    ARCHIVE_SQL = <<~SQL.squish
      SELECT a.id, a.study_id, a.number, a.status, a.retain_until, st.oid, st.status AS study_status,
             (st.closed_at AT TIME ZONE 'Asia/Tokyo')::date AS closed_on,
             (SELECT c.id FROM study_archives c WHERE c.study_id = a.study_id AND c.status NOT IN ('failed', 'void')
               ORDER BY c.id DESC LIMIT 1) AS current_id,
             (SELECT count(*) FROM study_lifecycle_requests r WHERE r.study_id = a.study_id AND r.status = 'pending') AS pending
        FROM study_archives a JOIN studies st ON st.id = a.study_id WHERE a.number = $1
    SQL
    ROW_SQL = "SELECT id, kind, status, requested_by FROM study_lifecycle_requests WHERE study_id = $1 AND id = $2 AND archive_id = $3"
    REQUEST_SQL = "SELECT study_lifecycle_request($1, $2, $3, $4, $5::date)"
    DOWNLOAD_SQL = "SELECT archive_download($1, $2)"
    # 承認のコミットの後に積むワーカー
    AFTER_APPROVE = { "dispose" => "Archives::DisposeJob", "extend" => "Archives::ObjectLockJob" }.freeze

    module_function

    def request(ctx, archive:, kind:, reason:, retain_until: nil)
      kind = kind!(kind)
      reason = text!(reason, REASON, "reason")
      date = kind == "extend" ? date!(retain_until) : nil
      Access::Policy.authorize!(ctx, "archive.manage")
      Db::Scope.write(ctx, studies: :all, archives: true) do
        a = load!(archive)
        check_state!(a, kind, retain_until: date)
        id = conn.select_value(REQUEST_SQL, "Archives", [ a["study_id"], "lcr_#{ULID.generate}", kind, reason, date&.iso8601 ]).to_i
        Notice.queue_requested(study: a["oid"], archive: a["number"], kind:, by: ctx.actor.display_name)
        id
      end.then { Result.success(_1) }
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def approve(ctx, session:, archive:, request:, comment:, password:, login: nil)
      req_id = request_id(request)
      comment = comment.to_s.strip.presence
      raise ServiceError.new(:INVALID_INPUT, I18n.t("lifecycle.errors.comment")) if comment && comment.length > COMMENT_MAX

      Access::Policy.authorize!(ctx, "archive.approve")
      a, row = Db::Scope.read(ctx, studies: :all, archives: true) do
        a = load!(archive)
        row = decidable!(ctx, a, req_id)
        check_state!(a, row["kind"], pending_ok: true)
        [ a, row ]
      end
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        Db::Scope.write(ctx, studies: [ a["study_id"] ], archives: true) do
          conn.select_value(StudyLifecycle::Requests::APPROVE_SQL, "Archives", [ a["study_id"], req_id, reauth_id, comment ])
          Notice.queue_decided(requester_id: row["requested_by"].to_i, study: a["oid"], archive: a["number"], kind: row["kind"],
                               approve: true, by: ctx.actor.display_name)
        end
        AFTER_APPROVE.fetch(row["kind"]).constantize.perform_later(a["study_id"].to_i, a["id"].to_i)
        row["kind"]
      end
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def reject(ctx, archive:, request:, comment:)
      req_id = request_id(request)
      comment = text!(comment, REASON, "reject_reason")
      Access::Policy.authorize!(ctx, "archive.approve")
      Db::Scope.write(ctx, studies: :all, archives: true) do
        a = load!(archive)
        row = decidable!(ctx, a, req_id)
        conn.select_value(StudyLifecycle::Requests::REJECT_SQL, "Archives", [ a["study_id"], req_id, comment ])
        Notice.queue_decided(requester_id: row["requested_by"].to_i, study: a["oid"], archive: a["number"], kind: row["kind"],
                             approve: false, by: ctx.actor.display_name)
      end
      Result.success(false)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # 決定の前に申請した本人だけ（全体の権限を外された後は、この画面を開けないため取り下げられない。DB は全体の読み取りの文脈を求める）。
    # メールは送らない
    def withdraw(ctx, archive:, request:)
      req_id = request_id(request)
      Db::Scope.write(ctx, studies: :all, archives: true) do |st|
        raise ServiceError.new(:NOT_FOUND) unless st.global_read

        a = load!(archive)
        row = load_row!(a, req_id)
        state!("not_pending") unless row["status"] == "pending"
        raise ServiceError.new(:PERMISSION_DENIED, I18n.t("lifecycle.errors.not_own")) unless row["requested_by"].to_i == ctx.actor.id

        conn.select_value(StudyLifecycle::Requests::WITHDRAW_SQL, "Archives", [ a["study_id"], req_id ])
      end
      Result.success(true)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # ダウンロード（DS-13 10 章。DB の archive_download が権限・状態・ファイルを確かめ、アクセスログ（非盲検のファイルは監査証跡にも）を
    # 残してキーを返す）。全体の archive.manage
    def download_key(ctx, archive:, file:)
      Access::Policy.authorize!(ctx, "archive.manage")
      Db::Scope.write(ctx, studies: :all, archives: true) do
        a = load!(archive)
        conn.select_value(DOWNLOAD_SQL, "Archives", [ a["id"], file.to_s ])
      end.then { Result.success(_1) }
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def load!(number)
      conn.select_all(ARCHIVE_SQL, "Archives", [ number.to_s ]).first || raise(ServiceError.new(:NOT_FOUND))
    end

    # 申請のとき（pending_ok: false）は決定を待つ申請がないこと。今のアーカイブであること。廃棄は DB から削除済みで満了日（日本時間）以後、
    # 延長は確定の後（確定・DB から削除済み）で、新しい満了日が今の満了日と今日より後・終了の承認日から 25 年まで（DB と同じ）
    def check_state!(a, kind, pending_ok: false, retain_until: nil)
      state!("ARCHIVE_NOT_CURRENT") unless a["current_id"].to_i == a["id"].to_i
      state!("LIFECYCLE_PENDING") if !pending_ok && a["pending"].to_i.positive?
      state!("LIFECYCLE_STATE") unless a["study_status"] == "archived" && allowed_status?(a["status"], kind)
      state!("RETENTION_NOT_REACHED") if kind == "dispose" && today < a["retain_until"].to_date
      return unless retain_until

      problem = extend_problem(a, retain_until)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("archives.errors.#{problem}", **extend_limits(a))) if problem
    end

    def allowed_status?(status, kind) = kind == "dispose" ? status == "purged" : %w[finalized purged].include?(status)

    # 新しい満了日の誤り（なければ nil）
    def extend_problem(a, date)
      limits = extend_limits(a)
      return "extend_min" if date < Date.iso8601(limits[:min])

      "extend_max" if date > Date.iso8601(limits[:max])
    end

    # 延長で選べる満了日の範囲（今の満了日と今日より後・終了の承認日から 25 年まで）
    def extend_limits(a)
      min = [ a["retain_until"].to_date, today ].max + 1
      { min: min.iso8601, max: (a["closed_on"].to_date + MAX_YEARS.years).iso8601 }
    end

    # 決定を待つ申請（廃棄・延長）で、申請した人と別の人
    def decidable!(ctx, a, req_id)
      row = load_row!(a, req_id)
      state!("not_pending") unless row["status"] == "pending"
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("lifecycle.errors.own_request")) if row["requested_by"].to_i == ctx.actor.id

      row
    end

    def load_row!(a, req_id)
      row = conn.select_all(ROW_SQL, "Archives", [ a["study_id"], req_id, a["id"] ]).first
      raise ServiceError.new(:NOT_FOUND) unless row && KINDS.include?(row["kind"])

      row
    end

    def kind!(kind)
      return kind.to_s if KINDS.include?(kind.to_s)

      raise ServiceError.new(:INVALID_INPUT, I18n.t("lifecycle.errors.kind"))
    end

    def date!(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      raise ServiceError.new(:INVALID_INPUT, I18n.t("archives.errors.date"))
    end

    def text!(value, range, key)
      text = value.to_s.strip
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("lifecycle.errors.#{key}")) unless range.cover?(text.length)

      text
    end

    def today = Time.current.in_time_zone("Asia/Tokyo").to_date

    def state!(code)
      key = I18n.exists?("archives.errors.#{code}") ? "archives.errors.#{code}" : "lifecycle.errors.#{code}"
      raise ServiceError.new(:STATE_CONFLICT, I18n.t(key), { reason_code: code })
    end

    def request_id(value) = Integer(value.to_s, exception: false) || raise(ServiceError.new(:NOT_FOUND))
    def failure(e) = Result.failure(e.code, e.message, e.details)
  end
end
