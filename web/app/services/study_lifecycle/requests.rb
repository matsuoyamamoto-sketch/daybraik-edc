# frozen_string_literal: true

module StudyLifecycle
  # 試験の終了・再開の申請と承認（DS-13 6 章。段階 16 の 16-1。2026-12-18 のユーザーの決定）。試験全体の study.lifecycle を持つ人が
  # 理由を付けて申請し（署名なし）、試験全体の study.lifecycle_approve を持つ別の人が電子署名（再認証）で承認する。却下（理由）と
  # 申請した本人の取り下げは署名なし。条件・署名・効果・監査証跡は DB（study_lifecycle_request・study_lifecycle_approve・
  # study_lifecycle_reject・study_lifecycle_withdraw）。申請のときは承認できる人に、承認・却下のときは申請した人にメールで知らせる
  # （キーオープンと同じ形。理由は書かない。2026-12-18 のユーザーの選択）。
  #
  #   Requests.request(ctx, study:, kind:, reason:)                                   # => Result(value: 申請の ID)
  #   Requests.approve(ctx, session:, study:, request:, comment:, password:, login: nil) # 再認証の誤りは REAUTH_REQUIRED（details[:locked]）
  #   Requests.reject(ctx, study:, request:, comment:)
  #   Requests.withdraw(ctx, study:, request:)
  #   Requests.retry_archive(ctx, study:)                                             # => Result(value: アーカイブの番号)
  #
  # 終了の承認（DB がアーカイブの行を作る）と作り直しのコミットの後に、アーカイブのワーカー（Archives::BuildJob）を積む（16-2。DS-13 7.1）。
  # 種類は終了（close）・再開（reopen）・確定（finalize。16-4。終了した試験で、今のアーカイブが検証済みのとき）。廃棄・延長は 16-5（全体の
  # 権限）で足す。確定の承認のコミットの後に、保持期限（Object Lock）を延ばして記録するワーカー（Archives::ObjectLockJob）を積む（DS-13 7.5）。
  # 再認証と承認は別のトランザクション（Release::Approve・キーオープンと同じ）。入力の誤りで再認証を無駄にしないよう、理由・権限・状態を
  # 先に確かめる（DB も確かめる）
  module Requests
    extend Db::Connection

    KINDS = %w[close reopen finalize].freeze
    REASON = (5..1000)
    COMMENT_MAX = 1000
    STATE_SQL = <<~SQL.squish
      SELECT st.status, (SELECT count(*) FROM study_lifecycle_requests r WHERE r.study_id = st.id AND r.status = 'pending') AS pending,
             (SELECT count(*) FROM study_close_preconditions(st.id) c WHERE NOT c.ok) AS failed,
             (SELECT a.status FROM study_archives a WHERE a.study_id = st.id AND a.status NOT IN ('failed', 'void') ORDER BY a.id DESC LIMIT 1) AS archive
        FROM studies st WHERE st.id = $1
    SQL
    ROW_SQL = "SELECT id, kind, status, requested_by FROM study_lifecycle_requests WHERE study_id = $1 AND id = $2"
    REQUEST_SQL = "SELECT study_lifecycle_request($1, $2, $3, $4)"
    APPROVE_SQL = "SELECT study_lifecycle_approve($1, $2, $3, $4)"
    REJECT_SQL = "SELECT study_lifecycle_reject($1, $2, $3)::text"
    WITHDRAW_SQL = "SELECT study_lifecycle_withdraw($1, $2)::text"
    NEW_ARCHIVE_SQL = "SELECT id FROM study_archives WHERE study_id = $1 AND status = 'requested' ORDER BY id DESC LIMIT 1"
    FINALIZED_SQL = "SELECT id FROM study_archives WHERE study_id = $1 AND status = 'finalized' ORDER BY id DESC LIMIT 1"
    # 承認のコミットの後に積むワーカー（種類ごと）と、そのアーカイブを探す文
    AFTER_APPROVE = { "close" => [ NEW_ARCHIVE_SQL, "Archives::BuildJob" ], "finalize" => [ FINALIZED_SQL, "Archives::ObjectLockJob" ] }.freeze
    RETRY_SQL = "SELECT archive_retry($1, $2)"
    # 今のアーカイブ（失敗・無効を除く。DB の edc_archive_current と同じ）があれば作り直さない
    RETRY_STATE_SQL = <<~SQL.squish
      SELECT st.status, (SELECT count(*) FROM study_archives a WHERE a.study_id = st.id AND a.status NOT IN ('failed', 'void')) AS current
        FROM studies st WHERE st.id = $1
    SQL

    module_function

    def request(ctx, study:, kind:, reason:)
      study_id = id_of(study)
      kind = kind!(kind)
      reason = text!(reason, REASON, "reason")
      authorize!(ctx, study_id, "study.lifecycle")
      Db::Scope.write(ctx, studies: [ study_id ]) do
        check_state!(study_id, kind)
        id = conn.select_value(REQUEST_SQL, "StudyLifecycle", [ study_id, "lcr_#{ULID.generate}", kind, reason ]).to_i
        Notice.queue_requested(study_id, kind:, by: ctx.actor.display_name)
        id
      end.then { Result.success(_1) }
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def approve(ctx, session:, study:, request:, comment:, password:, login: nil)
      study_id = id_of(study)
      req_id = request_id(request)
      comment = comment.to_s.strip.presence
      raise ServiceError.new(:INVALID_INPUT, I18n.t("lifecycle.errors.comment")) if comment && comment.length > COMMENT_MAX

      authorize!(ctx, study_id, "study.lifecycle_approve")
      row = Db::Scope.read(ctx, studies: [ study_id ]) do
        decidable!(ctx, study_id, req_id).tap { check_state!(study_id, _1["kind"], pending_ok: true) }
      end
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        sql, job = AFTER_APPROVE[row["kind"]]
        archive_id = Db::Scope.write(ctx, studies: [ study_id ]) do
          conn.select_value(APPROVE_SQL, "StudyLifecycle", [ study_id, req_id, reauth_id, comment ])
          Notice.queue_decided(study_id, kind: row["kind"], requester_id: row["requested_by"].to_i, approve: true, by: ctx.actor.display_name)
          conn.select_value(sql, "StudyLifecycle", [ study_id ]) if sql
        end
        job.constantize.perform_later(study_id, archive_id.to_i) if archive_id
        row["kind"]
      end
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def reject(ctx, study:, request:, comment:)
      study_id = id_of(study)
      req_id = request_id(request)
      comment = text!(comment, REASON, "reject_reason")
      authorize!(ctx, study_id, "study.lifecycle_approve")
      Db::Scope.write(ctx, studies: [ study_id ]) do
        row = decidable!(ctx, study_id, req_id)
        conn.select_value(REJECT_SQL, "StudyLifecycle", [ study_id, req_id, comment ])
        Notice.queue_decided(study_id, kind: row["kind"], requester_id: row["requested_by"].to_i, approve: false, by: ctx.actor.display_name)
      end
      Result.success(false)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # 決定の前に申請した本人だけ（権限を外された後でも、自分の申請は取り下げられる。DB と同じ）。メールは送らない
    def withdraw(ctx, study:, request:)
      study_id = id_of(study)
      req_id = request_id(request)
      Access::Policy.authorize!(ctx, "study.read", study: study_id)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        row = load_row!(study_id, req_id)
        state!("not_pending") unless row["status"] == "pending"
        raise ServiceError.new(:PERMISSION_DENIED, I18n.t("lifecycle.errors.not_own")) unless row["requested_by"].to_i == ctx.actor.id

        conn.select_value(WITHDRAW_SQL, "StudyLifecycle", [ study_id, req_id ])
      end
      Result.success(true)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # アーカイブの作り直し（DS-13 7.1 の 5。失敗した後に新しい番号で。DB の archive_retry）。試験全体の study.lifecycle。署名なし
    def retry_archive(ctx, study:)
      study_id = id_of(study)
      authorize!(ctx, study_id, "study.lifecycle")
      number = "arc_#{ULID.generate}"
      archive_id = Db::Scope.write(ctx, studies: [ study_id ]) do
        status, current = conn.select_rows(RETRY_STATE_SQL, "StudyLifecycle", [ study_id ]).first
        raise ServiceError.new(:NOT_FOUND) unless status
        state!("ARCHIVE_STATE") unless status == "closed" && current.to_i.zero?

        conn.select_value(RETRY_SQL, "StudyLifecycle", [ study_id, number ])
      end
      Archives::BuildJob.perform_later(study_id, archive_id.to_i)
      Result.success(number)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # 試験全体の付与（施設を限らない）。DB の edc_lifecycle_permission と同じ
    def authorize!(ctx, study_id, permission)
      Access::Policy.authorize!(ctx, permission, study: study_id)
      ok = Db::Scope.read(ctx, studies: [ study_id ]) { Sites::Visibility.all_sites?(ctx, study_id, permission) }
      raise ServiceError.new(:PERMISSION_DENIED) unless ok
    end

    # 申請のとき（pending_ok: false）は決定を待つ申請がないこと。終了は実施中で条件をすべて満たすこと、再開は終了していること、
    # 確定は終了していて今のアーカイブが検証済みであること（DB の edc_lifecycle_state_problem と同じ）
    def check_state!(study_id, kind, pending_ok: false)
      status, pending, failed, archive = conn.select_rows(STATE_SQL, "StudyLifecycle", [ study_id ]).first
      raise ServiceError.new(:NOT_FOUND) unless status

      state!("LIFECYCLE_PENDING") if !pending_ok && pending.to_i.positive?
      case kind
      when "close"
        state!("LIFECYCLE_STATE") unless status == "active"
        state!("LIFECYCLE_PRECONDITION") if failed.to_i.positive?
      when "reopen"
        state!("LIFECYCLE_STATE") unless status == "closed"
      when "finalize"
        state!("FINALIZE_STATE") unless status == "closed" && archive == "verified"
      end
    end

    # 決定を待つ申請で、申請した人と別の人
    def decidable!(ctx, study_id, req_id)
      row = load_row!(study_id, req_id)
      state!("not_pending") unless row["status"] == "pending"
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("lifecycle.errors.own_request")) if row["requested_by"].to_i == ctx.actor.id

      row
    end

    def load_row!(study_id, req_id)
      conn.select_all(ROW_SQL, "StudyLifecycle", [ study_id, req_id ]).first || raise(ServiceError.new(:NOT_FOUND))
    end

    def kind!(kind)
      return kind.to_s if KINDS.include?(kind.to_s)

      raise ServiceError.new(:INVALID_INPUT, I18n.t("lifecycle.errors.kind"))
    end

    def text!(value, range, key)
      text = value.to_s.strip
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("lifecycle.errors.#{key}")) unless range.cover?(text.length)

      text
    end

    def state!(code) = raise(ServiceError.new(:STATE_CONFLICT, I18n.t("lifecycle.errors.#{code}"), { reason_code: code }))
    def id_of(study) = Integer(study.respond_to?(:id) ? study.id : study)
    def request_id(value) = Integer(value.to_s, exception: false) || raise(ServiceError.new(:NOT_FOUND))
    def failure(e) = Result.failure(e.code, e.message, e.details)
  end
end
