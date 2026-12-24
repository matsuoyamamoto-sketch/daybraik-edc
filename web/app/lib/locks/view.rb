# frozen_string_literal: true

module Locks
  # フリーズとロックの表示（DS-10 6 章。ユーザーの決定 2026-12-09: 各画面のメニュー＋一覧）。Db::Scope の中で呼ぶ
  #
  #   view = Locks::View.new(ctx:, study:)
  #   view.menu(scope: "form", target: target_info)   # フォーム・症例・試験の画面のメニューと表示（target は Locks::Target::Info）
  #   view.list(filters:)                             # フリーズとロックの画面: 有効なフリーズ・ロックと解除の申請
  #
  # 出す操作は画面の補助で、決めるのは DB（lock_apply・lock_release・lock_release_request・lock_release_decide）
  class View
    include Db::Connection
    include RouteHelpers

    LOCK_COLS = <<~SQL.squish
      l.id, l.scope, l.level, l.subject_id, l.form_instance_id, l.reason, l.applied_by, l.applied_at,
      s.subject_no, ss.site_id, ss.site_code, ss.timezone, ei.event_oid, ei.repeat_no, ei.id AS event_id, fi.form_oid, fi.study_version_id,
      r.id AS request_id, r.requested_by, r.requested_at, r.request_reason
    SQL
    LOCK_JOINS = <<~SQL.squish
      LEFT JOIN form_instances fi ON fi.study_id = l.study_id AND fi.id = l.form_instance_id
      LEFT JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
      LEFT JOIN subjects s ON s.study_id = l.study_id AND s.id = l.subject_id
      LEFT JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
      LEFT JOIN data_lock_releases r ON r.study_id = l.study_id AND r.lock_id = l.id AND r.decided_at IS NULL
    SQL
    # その対象にかかる有効なフリーズ・ロック（試験・その症例・そのフォーム）
    COVERING_SQL = <<~SQL.squish
      SELECT #{LOCK_COLS} FROM data_locks l #{LOCK_JOINS}
       WHERE l.study_id = $1 AND l.released_at IS NULL
         AND (l.scope = 'study' OR (l.scope = 'subject' AND l.subject_id = $2) OR (l.scope = 'form' AND l.form_instance_id = $3))
       ORDER BY l.applied_at, l.id
    SQL
    FORM_LOCKS_SQL = <<~SQL.squish
      SELECT count(*) FILTER (WHERE l.level = 'freeze'), count(*) FILTER (WHERE l.level = 'lock') FROM data_locks l
        JOIN form_instances fi ON fi.study_id = l.study_id AND fi.id = l.form_instance_id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE l.study_id = $1 AND l.scope = 'form' AND l.released_at IS NULL AND ei.subject_id = $2
    SQL
    ACTIVE_SQL = <<~SQL.squish
      SELECT #{LOCK_COLS} FROM data_locks l #{LOCK_JOINS}
       WHERE l.study_id = $1 AND l.released_at IS NULL AND ($2::bigint[] IS NULL OR l.scope = 'study' OR ss.site_id = ANY ($2::bigint[]))
       ORDER BY l.applied_at DESC, l.id DESC LIMIT 500
    SQL
    DECIDED_SQL = <<~SQL.squish
      SELECT r.id, r.decision, r.decided_by, r.decided_at, r.decide_comment, r.requested_by, r.requested_at, r.request_reason,
             l.scope, l.subject_id, s.subject_no, ss.site_code
        FROM data_lock_releases r JOIN data_locks l ON l.study_id = r.study_id AND l.id = r.lock_id
        LEFT JOIN subjects s ON s.study_id = l.study_id AND s.id = l.subject_id
        LEFT JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE r.study_id = $1 AND r.decided_at IS NOT NULL AND ($2::bigint[] IS NULL OR l.scope = 'study' OR ss.site_id = ANY ($2::bigint[]))
       ORDER BY r.decided_at DESC LIMIT 50
    SQL

    KEY_OPEN_DONE_SQL = "SELECT edc_key_open_approved($1)"

    def initialize(ctx:, study:)
      @ctx = ctx
      @study = study
      @defns = {}
    end

    # 画面のメニュー。level は対象の実効の状態（強いほう）、locks はかかっているフリーズ・ロック（上の単位のものを含む）
    def menu(target:)
      rows = conn.select_all(COVERING_SQL, "Locks", [ @study.id, target.subject_id, target.form_instance_id ]).to_a
      can_lock = Target.allowed?(@ctx, @study.id, target)
      names = Signatures::Display.user_names(rows.flat_map { [ _1["applied_by"], _1["requested_by"] ] })
      locks = rows.map { lock_hash(_1, names, own: own?(_1, target), can_lock:) }
      exact = locks.select { _1[:own] }
      { scope: target.scope, target_id: target.target_id, level: strongest(locks), locks:,
        form_locks: target.scope == "subject" ? form_lock_counts(target.subject_id) : nil,
        can_apply: can_lock ? Target::LEVELS.reject { |lv| exact.any? { _1[:level] == lv } } : [],
        key_open_done: target.scope == "study" && key_open_done?,
        urls: urls }
    end

    # フリーズとロックの画面
    def list
      sites = visible_site_ids
      return { locks: [], decided: [], can_decide: false } if sites&.empty?

      binds = [ @study.id, sites && "{#{sites.join(',')}}" ]
      rows = conn.select_all(ACTIVE_SQL, "Locks", binds).to_a
      decided = conn.select_all(DECIDED_SQL, "Locks", binds).to_a
      names = Signatures::Display.user_names(rows.flat_map { [ _1["applied_by"], _1["requested_by"] ] } +
                                             decided.flat_map { [ _1["decided_by"], _1["requested_by"] ] })
      can_decide = approver?
      locks = rows.map do |r|
        can_lock = Target.allowed?(@ctx, @study.id, Target::Info.new(scope: r["scope"], target_id: nil, subject_id: nil, form_instance_id: nil,
                                                                      site_id: r["site_id"]&.to_i, study_site_id: nil))
        lock_hash(r, names, own: true, can_lock:).merge(can_decide: can_decide && r["request_id"] && r["requested_by"].to_i != @ctx.actor.id)
      end
      { locks:, decided: decided.map { decided_hash(_1, names) }, can_decide: }
    end

    def approver? = Sites::Visibility.all_sites?(@ctx, @study.id, "form.unlock_approve")

    # キーオープンが承認済みか（試験単位のロックの解除の申請の窓に「キーオープンの後」と出す。DS-09 8.1）
    def key_open_done? = !conn.select_value(KEY_OPEN_DONE_SQL, "Locks", [ @study.id ]).nil?

    # 一覧に出す施設: form.lock（施設を限る付与はその施設）。form.unlock_approve（試験全体）は全施設
    def visible_site_ids
      return nil if approver?

      Sites::Visibility.site_ids(@ctx, @study.id, "form.lock")
    end

    private

    def own?(r, target)
      r["scope"] == target.scope && (target.scope == "study" ||
        (target.scope == "subject" && r["subject_id"].to_i == target.subject_id) ||
        (target.scope == "form" && r["form_instance_id"].to_i == target.form_instance_id))
    end

    def strongest(locks)
      return "lock" if locks.any? { _1[:level] == "lock" }

      locks.any? ? "freeze" : nil
    end

    def form_lock_counts(subject_id)
      freeze, lock = conn.select_rows(FORM_LOCKS_SQL, "Locks", [ @study.id, subject_id ]).first
      { freeze: freeze.to_i, lock: lock.to_i }
    end

    def lock_hash(r, names, own:, can_lock:)
      zone = r["timezone"]
      request = r["request_id"] && { id: r["request_id"].to_i, by: names[r["requested_by"].to_i], reason: r["request_reason"],
                                     at: Signatures::Display.time(r["requested_at"], zone), own: r["requested_by"].to_i == @ctx.actor.id }
      { id: r["id"].to_i, scope: r["scope"], level: r["level"], reason: r["reason"], by: names[r["applied_by"].to_i],
        at: Signatures::Display.time(r["applied_at"], zone), own:, target: target_label(r), href: target_href(r), site_code: r["site_code"],
        request:, can_release: own && can_lock && r["level"] == "freeze",
        can_request: own && can_lock && r["level"] == "lock" && request.nil? }
    end

    def decided_hash(r, names)
      { id: r["id"].to_i, decision: r["decision"], scope: r["scope"], subject_no: r["subject_no"], site_code: r["site_code"],
        requested_by: names[r["requested_by"].to_i], request_reason: r["request_reason"],
        decided_by: names[r["decided_by"].to_i], comment: r["decide_comment"], decided_at: Signatures::Display.time(r["decided_at"], nil) }
    end

    def target_label(r)
      case r["scope"]
      when "study" then @study.oid
      when "subject" then r["subject_no"]
      else "#{r['subject_no']} ・ #{Signatures::Display.form_label(defn_for(r['study_version_id']), r['event_oid'], r['repeat_no'], r['form_oid'])}"
      end
    end

    def target_href(r)
      case r["scope"]
      when "study" then nil
      when "subject" then url_helpers.subject_path(@study.id, r["subject_id"])
      else url_helpers.form_entry_path(@study.id, r["subject_id"], r["event_id"], r["form_oid"])
      end
    end

    def defn_for(version_id)
      @defns[version_id.to_i] ||= (v = StudyVersion.find_by(id: version_id)) && DataCapture::Definition.for_version(v)
    end

    def urls
      { apply: url_helpers.locks_path(@study.id), release: url_helpers.release_locks_path(@study.id),
        request: url_helpers.request_release_locks_path(@study.id), list: url_helpers.locks_path(@study.id) }
    end
  end
end
