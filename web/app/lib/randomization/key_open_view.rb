# frozen_string_literal: true

module Randomization
  # キーオープンの画面（DS-09 決定 21・8.1。2026-12-15 のユーザーの選択でサイドバーの独立した画面にした）に渡す値。
  # 試験で rand.key_open_request か rand.key_open_approve を持ち、割付のある試験だけ（でなければ nil）。Db::Scope の中で呼ぶ。
  #
  #   KeyOpenView.new(ctx:, study:).props(first_reauth:)
  #   # => { state:, allocations:, current:, history:, lock_released:, can_request:, can_decide:, can_reject:, can_withdraw:, sign:, urls: }
  #
  # state: not_locked（試験単位のロックが要る）・ready（申請できる）・pending（承認待ち）・done（キーオープン済み）。群は渡さない
  class KeyOpenView
    include Db::Connection
    include RouteHelpers

    KEY_OPENS_SQL = <<~SQL.squish
      SELECT k.id, k.status, k.lock_id, k.request_reason, k.requested_by, k.requested_at, k.decided_by, k.decided_at, k.decide_comment
        FROM key_opens k WHERE k.study_id = $1 ORDER BY k.id DESC LIMIT 20
    SQL
    SIGNATURES_SQL = <<~SQL.squish
      SELECT key_open_id, meaning, signer_name, signer_login, signed_at FROM key_open_signatures WHERE study_id = $1 ORDER BY id
    SQL
    STUDY_LOCK_SQL = "SELECT id FROM data_locks WHERE study_id = $1 AND scope = 'study' AND level = 'lock' AND released_at IS NULL"
    ALLOCATIONS_SQL = "SELECT count(*) FROM allocations WHERE study_id = $1"

    def initialize(ctx:, study:)
      @ctx = ctx
      @study = study
    end

    # 権限があり割付のある試験か（サイドバー・画面を出すか）
    def available? = (can_request? || can_approve?) && randomized?

    def props(first_reauth:)
      return nil unless available?

      rows = conn.select_all(KEY_OPENS_SQL, "KeyOpen", [ @study.id ]).to_a
      sigs = conn.select_all(SIGNATURES_SQL, "KeyOpen", [ @study.id ]).to_a.group_by { _1["key_open_id"].to_i }
      names = Signatures::Display.user_names(rows.flat_map { [ _1["requested_by"], _1["decided_by"] ] })
      lock_id = conn.select_value(STUDY_LOCK_SQL, "KeyOpen", [ @study.id ])&.to_i
      allocations = conn.select_value(ALLOCATIONS_SQL, "KeyOpen", [ @study.id ]).to_i
      approved = rows.find { _1["status"] == "approved" }
      pending = rows.find { _1["status"] == "pending" }
      current = approved || pending
      state = if approved then "done" elsif pending then "pending" elsif lock_id then "ready" else "not_locked" end
      own = pending && pending["requested_by"].to_i == @ctx.actor.id
      lock_kept = pending && lock_id == pending["lock_id"].to_i
      { state:, allocations:,
        current: current && entry(current, names, sigs),
        history: rows.reject { %w[pending approved].include?(_1["status"]) }.first(10).map { entry(_1, names, sigs) },
        lock_released: pending ? !lock_kept : false,
        can_request: can_request? && state == "ready" && allocations.positive?,
        can_decide: can_approve? && pending.present? && !own && lock_kept,
        can_reject: can_approve? && pending.present? && !own,
        can_withdraw: can_request? && own.present?,
        sign: { signer_name: "#{@ctx.actor.display_name}（#{@ctx.actor.login}）", first_reauth:,
                meanings: { request: Signatures::Settings.meaning_text("key_open_request"),
                            approve: Signatures::Settings.meaning_text("key_open_approve") } },
        urls: urls(current) }
    end

    private

    def can_request? = @can_request.nil? ? (@can_request = Access::Policy.allowed?(@ctx, "rand.key_open_request", study: @study.id)) : @can_request
    def can_approve? = @can_approve.nil? ? (@can_approve = Access::Policy.allowed?(@ctx, "rand.key_open_approve", study: @study.id)) : @can_approve

    def randomized?
      version = DataCapture::Definition.current_version(@study.id)
      version.present? && Randomization::Design.any?(DataCapture::Definition.for_version(version))
    end

    def entry(r, names, sigs)
      { id: r["id"].to_i, status: r["status"], reason: r["request_reason"], requested_by: names[r["requested_by"].to_i],
        requested_at: Signatures::Display.time(r["requested_at"], nil), own: r["requested_by"].to_i == @ctx.actor.id,
        decided_by: names[r["decided_by"].to_i], decided_at: Signatures::Display.time(r["decided_at"], nil), comment: r["decide_comment"],
        signatures: Array(sigs[r["id"].to_i]).map do |g|
          { meaning: Signatures::Settings.meaning_text(g["meaning"]), signer: "#{g['signer_name']}（#{g['signer_login']}）",
            at: Signatures::Display.time(g["signed_at"], nil) }
        end }
    end

    # locks: フリーズとロックの画面（試験全体のロックをかける所。見られる人だけ）
    def urls(current)
      id = current && current["status"] == "pending" ? current["id"].to_i : nil
      can_locks = %w[form.lock form.unlock_approve].any? { Access::Policy.allowed?(@ctx, _1, study: @study.id) }
      { request: url_helpers.request_key_open_path(@study.id),
        approve: id && url_helpers.approve_key_open_path(@study.id, id),
        reject: id && url_helpers.reject_key_open_path(@study.id, id),
        withdraw: id && url_helpers.withdraw_key_open_path(@study.id, id),
        locks: can_locks ? url_helpers.locks_path(@study.id) : nil }
    end
  end
end
