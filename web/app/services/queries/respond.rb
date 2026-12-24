# frozen_string_literal: true

module Queries
  # クエリのやりとりの追記（DS-07 5 章。決定 5）: 回答（answer。施設の query.answer）、再質問（requery）・クローズ（resolve）・
  # 「データは正しい」（data_correct。システムクエリ）・取り消し（cancel。手動クエリ）は、その施設の query.raise。画面・人だけ。
  # 状態・回答日時・クローズの人などは DB のトリガが queries に入れ、監査証跡 query.<kind> も書く。
  # 「データは正しい」は、症例のロック（Checks::Reconcile と同じ）の中で判定の記録に今の指紋の抑止を付けてから閉じる（DS-06 6 章）。
  # deviation: true のチェックなら DB が逸脱を記録する（決定 9）
  #
  #   Queries::Respond.call(ctx, study:, query:, action: "answer", body: "原資料どおりです")   # => Result(value: Query)
  class Respond < ApplicationService
    include Db::Connection

    BODY_MIN = 2
    BODY_MAX = 2000
    KINDS = { "answer" => [ "answer", nil ], "requery" => [ "requery", nil ], "resolve" => [ "close", "resolved" ],
              "data_correct" => [ "close", "data_correct" ], "cancel" => [ "cancel", nil ] }.freeze
    INSERT_SQL = "INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES ($1, $2, $3, $4, $5) RETURNING id"
    SUPPRESS_SQL = <<~SQL.squish
      UPDATE check_results SET suppress_digest = refs_digest WHERE study_id = $1 AND id = $2 AND outcome = 'fail' RETURNING id
    SQL

    def initialize(ctx, study:, query:, action:, body:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @query_id = Integer(query.respond_to?(:id) ? query.id : query.to_s, exception: false)
      @action = action.to_s
      @body = body.to_s.strip
    end

    private

    def target_study_ids = [ @study_id ]
    def audited_by_db? = true

    def authorize!
      permission = @action == "answer" ? "query.answer" : "query.raise"
      ::Access::Policy.authorize!(ctx, permission, study: @study_id)
    end

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.unknown_action")) unless KINDS.key?(@action)
      raise ServiceError.new(:NOT_FOUND) if @query_id.nil?
      return if @body.length.between?(BODY_MIN, BODY_MAX)

      raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.body_length.#{@action}", min: BODY_MIN, max: BODY_MAX))
    end

    def perform
      query = Query.find_by(study_id: @study_id, id: @query_id) or raise ServiceError.new(:NOT_FOUND)
      site = Subject.includes(:study_site).find_by!(study_id: @study_id, id: query.subject_id).study_site
      # 施設を限った付与では、ほかの施設のクエリはないものとして扱う（一覧・パネルと同じ）
      raise ServiceError.new(:NOT_FOUND) unless ::Access::Policy.allowed?(ctx, "query.read", study: @study_id, site: site.site_id)

      Checks::Reconcile.lock!(query.subject_id) if query.system?
      outcome = query.check_result_id && conn.select_value("SELECT outcome FROM check_results WHERE study_id = $1 AND id = $2",
                                                           "Queries", [ @study_id, query.check_result_id ])
      allowed = Permissions.actions(ctx, query, site_id: site.site_id, site_status: site.status, outcome:)
      raise ServiceError.new(*refusal(query, outcome, site)) unless allowed.include?(@action)

      if @action == "data_correct" && conn.select_value(SUPPRESS_SQL, "Queries", [ @study_id, query.check_result_id ]).nil?
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("queries.errors.outcome_changed"))
      end
      kind, close_kind = KINDS.fetch(@action)
      conn.select_value(INSERT_SQL, "Queries", [ @study_id, query.id, kind, close_kind, @body ])
      query.reload
    end

    # できない理由（権限は authorize! と DB に任せ、状態の違いを分かりやすく伝える）
    def refusal(query, outcome, site)
      return [ :STATE_CONFLICT, I18n.t("queries.errors.closed") ] unless query.unresolved?
      return [ :STATE_CONFLICT, I18n.t("queries.errors.not_open") ] if @action == "answer" && query.status != "open"
      return [ :STATE_CONFLICT, I18n.t("queries.errors.not_answered") ] if @action == "requery" && query.status != "answered"
      return [ :INVALID_INPUT, I18n.t("queries.errors.system_cancel") ] if @action == "cancel" && query.system?
      return [ :INVALID_INPUT, I18n.t("queries.errors.data_correct_manual") ] if @action == "data_correct" && query.manual?
      return [ :STATE_CONFLICT, I18n.t("queries.errors.outcome_changed") ] if %w[resolve data_correct].include?(@action) && query.system?
      return [ :STATE_CONFLICT, I18n.t("queries.errors.site_closed") ] if @action == "answer" && !Permissions::ENTRY_SITE_STATUSES.include?(site.status)

      [ :PERMISSION_DENIED, I18n.t("errors.codes.PERMISSION_DENIED") ]
    end
  end
end
