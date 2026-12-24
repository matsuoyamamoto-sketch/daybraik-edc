# frozen_string_literal: true

module Archives
  # 全体のアーカイブの画面（DS-13 6.4・10・11 章。段階 16 の 16-5。2026-12-18 のユーザーの選択「共通のサイドバーに一覧と詳細」
  # 「ファイルごと」）に渡す値。全体の archive.manage か archive.approve を持つ人だけ。Db::Scope.read(…, archives: true) の中で呼ぶ。
  #
  #   GlobalView.new(ctx:).list
  #   # => [{ number:, status:, study: { oid:, name:, status: }, retain_until:, object_lock_until:, notices:, pending:, url: }]
  #   GlobalView.new(ctx:).detail(number, unblinded_files:, first_reauth:)
  #   # => { study:, archive:, files:, can_manage:, downloadable:, current:, history:, can_request:, extend_limits:, can_decide:, can_reject:,
  #   #      can_withdraw:, polling:, sign:, urls: }（ないアーカイブは nil）
  class GlobalView
    include Db::Connection
    include RouteHelpers

    COLUMNS = <<~SQL.squish
      a.id, a.study_id, a.number, a.status, a.object_prefix, a.manifest_sha256, a.requested_at, a.built_at, a.verified_at, a.finalized_at,
      a.purged_at, a.disposed_at, a.retain_until, a.object_lock_until, a.object_lock_at, a.notified_180_at, a.notified_30_at,
      a.files::text AS files, (a.addendum -> 'files')::text AS addendum_files, a.disposal::text AS disposal,
      st.oid, st.name_ja, st.name_en, st.status AS study_status, st.closed_at, (st.closed_at AT TIME ZONE 'Asia/Tokyo')::date AS closed_on,
      st.retention_years,
      (SELECT c.id FROM study_archives c WHERE c.study_id = a.study_id AND c.status NOT IN ('failed', 'void') ORDER BY c.id DESC LIMIT 1) AS current_id,
      (SELECT r.kind FROM study_lifecycle_requests r WHERE r.study_id = a.study_id AND r.status = 'pending' AND r.archive_id = a.id LIMIT 1) AS pending
    SQL
    LIST_SQL = "SELECT #{COLUMNS} FROM study_archives a JOIN studies st ON st.id = a.study_id ORDER BY st.oid, a.id DESC".freeze
    ONE_SQL = "SELECT #{COLUMNS} FROM study_archives a JOIN studies st ON st.id = a.study_id WHERE a.number = $1".freeze
    REQUESTS_SQL = <<~SQL.squish
      SELECT r.id, r.number, r.kind, r.status, r.reason, r.payload ->> 'retain_until' AS retain_from,
             r.payload ->> 'retain_until_new' AS retain_to, r.archive_id, r.requested_by, r.requested_at, r.decided_by, r.decided_at,
             r.decision_comment, s.signer_name, s.signer_login, s.signed_at
        FROM study_lifecycle_requests r LEFT JOIN study_lifecycle_approvals s ON s.lifecycle_request_id = r.id
       WHERE r.study_id = $1 ORDER BY r.id DESC LIMIT 50
    SQL
    # ダウンロードできる状態（DB の archive_download と同じ）
    DOWNLOADABLE = %w[built verified finalized purged disposing].freeze
    # 保持期限を延ばし直すのを待つ状態（延長の承認の後。DB の archive_object_lock_due と同じ）
    LOCKED = %w[finalized purging purged].freeze

    def initialize(ctx:)
      @ctx = ctx
    end

    def can_manage? = @can_manage.nil? ? (@can_manage = Access::Policy.allowed?(@ctx, "archive.manage")) : @can_manage
    def can_approve? = @can_approve.nil? ? (@can_approve = Access::Policy.allowed?(@ctx, "archive.approve")) : @can_approve
    def available? = can_manage? || can_approve?

    def list
      conn.select_all(LIST_SQL, "Archives").map do |r|
        { number: r["number"], status: r["status"], current: current?(r),
          study: { oid: r["oid"], name: study_name(r), status: r["study_status"] },
          retain_until: r["retain_until"]&.to_s, object_lock_until: r["object_lock_until"]&.to_s,
          notices: notices(r), pending: r["pending"], url: url_helpers.admin_archive_path(r["number"]) }
      end
    end

    def detail(number, unblinded_files:, first_reauth:)
      r = conn.select_all(ONE_SQL, "Archives", [ number.to_s ]).first or return nil

      rows = conn.select_all(REQUESTS_SQL, "Archives", [ r["study_id"] ]).to_a
      names = Signatures::Display.user_names(rows.flat_map { [ _1["requested_by"], _1["decided_by"] ] })
      pending = rows.find { _1["status"] == "pending" }
      ours = pending && pending["archive_id"].to_i == r["id"].to_i && Requests::KINDS.include?(pending["kind"])
      own = ours && pending["requested_by"].to_i == @ctx.actor.id
      kinds = can_manage? && pending.nil? && current?(r) ? requestable(r) : []
      { study: { oid: r["oid"], name: study_name(r), status: r["study_status"], closed_at: time(r["closed_at"]),
                 retention_years: r["retention_years"].to_i },
        archive: archive(r),
        files: files(r, unblinded_files),
        can_manage: can_manage?,
        downloadable: can_manage? && DOWNLOADABLE.include?(r["status"]),
        current: pending && entry(pending, names),
        history: rows.reject { _1["status"] == "pending" }.map { entry(_1, names) },
        can_request: kinds,
        extend_limits: kinds.include?("extend") ? Requests.extend_limits(r) : nil,
        can_decide: can_approve? && ours.present? && !own,
        can_reject: can_approve? && ours.present? && !own,
        can_withdraw: own.present?,
        polling: polling?(r),
        sign: { signer_name: "#{@ctx.actor.display_name}（#{@ctx.actor.login}）", first_reauth: },
        urls: urls(r["number"], ours ? pending["id"].to_i : nil) }
    end

    private

    def current?(r) = r["current_id"].to_i == r["id"].to_i
    def study_name(r) = I18n.locale == :en && r["name_en"].present? ? r["name_en"] : r["name_ja"]
    def today = Time.current.in_time_zone("Asia/Tokyo").to_date
    def time(value) = Signatures::Display.time(value, nil)

    # 試験の状態とアーカイブの状態ごとに申請できる種類（DB の edc_lifecycle_state_problem と同じ）。廃棄は満了日（日本時間）以後
    def requestable(r)
      return [] unless r["study_status"] == "archived"

      kinds = []
      kinds << "extend" if Requests.allowed_status?(r["status"], "extend")
      kinds << "dispose" if Requests.allowed_status?(r["status"], "dispose") && today >= r["retain_until"].to_date
      kinds
    end

    # 廃棄の承認の後に保持期限が過ぎていれば（ワーカーがすぐ消す）、延長の承認の後に保持期限を延ばし直すまで、読み直す
    def polling?(r)
      lock_until = [ r["retain_until"], r["object_lock_until"] ].compact.map(&:to_date).max
      return today >= lock_until if r["status"] == "disposing" && lock_until

      LOCKED.include?(r["status"]) && r["object_lock_until"].present? && r["object_lock_until"].to_date < r["retain_until"].to_date
    end

    def archive(r)
      disposal = r["disposal"] && JSON.parse(r["disposal"])
      { number: r["number"], status: r["status"], current: current?(r), location: r["object_prefix"], manifest_sha256: r["manifest_sha256"],
        requested_at: time(r["requested_at"]), built_at: time(r["built_at"]), verified_at: time(r["verified_at"]),
        finalized_at: time(r["finalized_at"]), purged_at: time(r["purged_at"]), disposed_at: time(r["disposed_at"]),
        retain_until: r["retain_until"]&.to_s, object_lock_until: r["object_lock_until"]&.to_s, object_lock_at: time(r["object_lock_at"]),
        notices: notices(r),
        disposal: disposal && { objects: disposal["objects"].to_i, audit_objects: disposal["audit_objects"].to_i, note: disposal["note"] } }
    end

    def notices(r) = { d180: time(r["notified_180_at"]), d30: time(r["notified_30_at"]) }

    # 盲検の部分・追補・非盲検の部分のファイル（非盲検の部分は非盲検の接続で読んだ一覧。DS-13 10 章）。ダウンロードは archive.manage で、
    # ダウンロードできる状態のときだけ
    def files(r, unblinded_files)
      parts = { "archive" => parse(r["files"]), "addendum" => parse(r["addendum_files"]), "unblinded" => Array(unblinded_files) }
      link = can_manage? && DOWNLOADABLE.include?(r["status"])
      parts.flat_map do |part, list|
        list.map do |f|
          { name: f["name"], part:, bytes: f["bytes"].to_i, sha256: f["sha256"],
            url: link ? url_helpers.admin_archive_file_path(r["number"], f["name"]) : nil }
        end
      end
    end

    def parse(text) = text ? JSON.parse(text) : []

    def entry(r, names)
      { id: r["id"].to_i, number: r["number"], kind: r["kind"], status: r["status"], reason: r["reason"],
        retain_from: r["retain_from"], retain_to: r["retain_to"],
        requested_by: names[r["requested_by"].to_i], requested_at: time(r["requested_at"]), own: r["requested_by"].to_i == @ctx.actor.id,
        decided_by: names[r["decided_by"].to_i], decided_at: time(r["decided_at"]), comment: r["decision_comment"],
        signature: r["signer_name"] && { signer: "#{r['signer_name']}（#{r['signer_login']}）", at: time(r["signed_at"]) } }
    end

    def urls(number, request_id)
      { list: url_helpers.admin_archives_path,
        request: url_helpers.admin_archive_requests_path(number),
        approve: request_id && url_helpers.admin_approve_archive_request_path(number, request_id),
        reject: request_id && url_helpers.admin_reject_archive_request_path(number, request_id),
        withdraw: request_id && url_helpers.admin_withdraw_archive_request_path(number, request_id) }
    end
  end
end
