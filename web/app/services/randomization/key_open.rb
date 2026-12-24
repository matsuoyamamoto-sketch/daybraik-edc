# frozen_string_literal: true

module Randomization
  # キーオープン（DS-09 決定 21・8.1。2026-12-14・15 のユーザーの決定）。試験単位のロックの間に、試験で rand.key_open_request を持つ人が
  # 理由を付けて電子署名で申請し、rand.key_open_approve を持つ別の人がコメントを付けて電子署名で承認する（取り消せない）。
  # 却下（コメント）と申請者の取り下げは署名なし。条件・署名・監査証跡は DB（key_open_request・key_open_decide・key_open_withdraw）。
  # 申請のときは承認できる人に、承認・却下のときは申請した人にメールで知らせる（ロックの解除と同じ。症例・群・理由は書かない）。
  # 承認の後に群を出すのはデータの出力だけ（Exports::Package。画面・MCP は盲検のまま）
  #
  #   KeyOpen.request(ctx, session:, study:, reason:, password:, login: nil)             # => Result(value: 申請の ID)
  #   KeyOpen.approve(ctx, session:, study:, key_open:, comment:, password:, login: nil)  # 再認証の誤りは REAUTH_REQUIRED（details[:locked]）
  #   KeyOpen.reject(ctx, study:, key_open:, comment:)
  #   KeyOpen.withdraw(ctx, study:, key_open:)
  #
  # 再認証と申請・承認は別のトランザクション（Release::Approve と同じ）。入力の誤りで再認証を無駄にしないよう、理由・権限・状態を
  # 先に確かめる（DB も確かめる）
  module KeyOpen
    extend Db::Connection

    TEXT = (2..1000)
    STATE_SQL = <<~SQL.squish
      SELECT (SELECT count(*) FROM allocations a WHERE a.study_id = $1) AS allocations,
             (SELECT l.id FROM data_locks l WHERE l.study_id = $1 AND l.scope = 'study' AND l.level = 'lock' AND l.released_at IS NULL) AS lock_id,
             (SELECT k.status FROM key_opens k WHERE k.study_id = $1 AND k.status IN ('pending', 'approved') ORDER BY k.id DESC LIMIT 1) AS status
    SQL
    ROW_SQL = "SELECT status, requested_by, lock_id FROM key_opens WHERE study_id = $1 AND id = $2"
    REQUEST_SQL = "SELECT key_open_request($1, $2, $3)"
    DECIDE_SQL = "SELECT key_open_decide($1, $2, $3, $4, $5)::text"
    WITHDRAW_SQL = "SELECT key_open_withdraw($1, $2)::text"

    module_function

    def request(ctx, session:, study:, reason:, password:, login: nil)
      study_id = id_of(study)
      reason = text!(reason, "reason")
      Access::Policy.authorize!(ctx, "rand.key_open_request", study: study_id)
      Db::Scope.read(ctx, studies: [ study_id ]) { check_requestable!(study_id) }
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        Db::Scope.write(ctx, studies: [ study_id ]) do
          v = conn.select_value(REQUEST_SQL, "KeyOpen", [ study_id, reason, reauth_id ]).to_i
          Randomization::Notice.queue_key_open_requested(study_id, by: ctx.actor.display_name)
          v
        end
      end
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def approve(ctx, session:, study:, key_open:, comment:, password:, login: nil)
      study_id = id_of(study)
      ko_id = key_open_id(key_open)
      comment = text!(comment, "comment")
      Access::Policy.authorize!(ctx, "rand.key_open_approve", study: study_id)
      row = Db::Scope.read(ctx, studies: [ study_id ]) { check_decidable!(ctx, study_id, ko_id, approve: true) }
      Identity::Reauthenticate.sign(ctx, session:, login:, password:) do |reauth_id|
        Db::Scope.write(ctx, studies: [ study_id ]) do
          conn.select_value(DECIDE_SQL, "KeyOpen", [ study_id, ko_id, true, comment, reauth_id ])
          Randomization::Notice.queue_key_open_decided(study_id, requester_id: row["requested_by"].to_i, approve: true, by: ctx.actor.display_name)
        end
        true
      end
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def reject(ctx, study:, key_open:, comment:)
      study_id = id_of(study)
      ko_id = key_open_id(key_open)
      comment = text!(comment, "comment")
      Access::Policy.authorize!(ctx, "rand.key_open_approve", study: study_id)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        row = check_decidable!(ctx, study_id, ko_id, approve: false)
        conn.select_value(DECIDE_SQL, "KeyOpen", [ study_id, ko_id, false, comment, nil ])
        Randomization::Notice.queue_key_open_decided(study_id, requester_id: row["requested_by"].to_i, approve: false, by: ctx.actor.display_name)
      end
      Result.success(false)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    # 承認の前に申請者本人だけ。メールは送らない
    def withdraw(ctx, study:, key_open:)
      study_id = id_of(study)
      ko_id = key_open_id(key_open)
      Access::Policy.authorize!(ctx, "rand.key_open_request", study: study_id)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        row = load_row!(study_id, ko_id)
        state!("KEY_OPEN_STATE") unless row["status"] == "pending"
        raise ServiceError.new(:SOD_VIOLATION, I18n.t("randomization.key_open.errors.not_own")) unless row["requested_by"].to_i == ctx.actor.id

        conn.select_value(WITHDRAW_SQL, "KeyOpen", [ study_id, ko_id ])
      end
      Result.success(true)
    rescue ServiceError => e
      failure(e)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    end

    def check_requestable!(study_id)
      n, lock_id, status = conn.select_rows(STATE_SQL, "KeyOpen", [ study_id ]).first
      state!("KEY_OPEN_NO_ALLOCATIONS") if n.to_i.zero?
      state!("KEY_OPEN_DONE") if status == "approved"
      state!("KEY_OPEN_PENDING") if status == "pending"
      state!("KEY_OPEN_NOT_LOCKED") unless lock_id
    end

    # 承認待ちで、申請者と別の人。承認は申請のときの試験単位のロックが今も効いていること
    def check_decidable!(ctx, study_id, ko_id, approve:)
      row = load_row!(study_id, ko_id)
      state!("KEY_OPEN_STATE") unless row["status"] == "pending"
      raise ServiceError.new(:SOD_VIOLATION, I18n.t("randomization.key_open.errors.own_request")) if row["requested_by"].to_i == ctx.actor.id

      if approve
        _, lock_id, = conn.select_rows(STATE_SQL, "KeyOpen", [ study_id ]).first
        state!("KEY_OPEN_NOT_LOCKED") unless lock_id && lock_id.to_i == row["lock_id"].to_i
      end
      row
    end

    def load_row!(study_id, ko_id)
      conn.select_all(ROW_SQL, "KeyOpen", [ study_id, ko_id ]).first || raise(ServiceError.new(:NOT_FOUND))
    end

    def text!(value, kind)
      text = value.to_s.strip
      raise ServiceError.new(:REASON_REQUIRED, I18n.t("randomization.key_open.errors.#{kind}")) unless TEXT.cover?(text.length)

      text
    end

    def state!(code) = raise(ServiceError.new(:STATE_CONFLICT, I18n.t("randomization.key_open.errors.#{code}"), { reason_code: code }))
    def id_of(study) = Integer(study.respond_to?(:id) ? study.id : study)
    def key_open_id(value) = Integer(value.to_s, exception: false) || raise(ServiceError.new(:NOT_FOUND))
    def failure(e) = Result.failure(e.code, e.message, e.details)
  end
end
