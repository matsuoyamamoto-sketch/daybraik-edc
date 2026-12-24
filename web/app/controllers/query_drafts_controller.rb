# frozen_string_literal: true

# AI のクエリの下書きの承認（DS-07 7.2・11 章。画面は React・Mantine）: 一覧（既定は承認待ち。優先度・古い順）、下書きの詳細（JSON。
# 文面・判断理由・根拠と今の値）、承認（文面を直してもよい）・却下。権限は試験の query.approve_draft。
# 根拠の値が変わっていれば承認せずに期限切れにし、その旨を示す（決定 3）
class QueryDraftsController < InertiaController
  include QueryPages
  include ViewLog

  before_action { @nav_active = "queries" }
  before_action(only: %i[index show]) { require_permission_or_head("query.approve_draft") }

  STATUS_OPTIONS = %w[pending approved,edited_approved rejected expired all].freeze

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      status = params[:status].presence || "pending"
      render inertia: "QueryDrafts/Index", props: {
        study: { id: @study.id, oid: @study.oid }, tabs: query_tabs("drafts"),
        filters: { status: },
        options: { statuses: STATUS_OPTIONS.map { { value: _1, label: t("queries.drafts.filters.#{_1.tr(',', '_')}") } } },
        list: Queries::DraftView.new(request_ctx, @study).list(status:, page: params[:page]),
        open_draft: Integer(params[:draft].to_s, exception: false),
        urls: { index: query_drafts_path(study_id), check_text: query_check_text_path(study_id) }
      }
    end
  end

  def show
    draft = nil
    within_read_scope([ study_id ]) do
      draft = Queries::DraftView.new(request_ctx, Study.find(study_id)).detail(params[:id])
      draft ? render(json: { draft: }) : head(:not_found)
    end
    return unless draft

    write_view("query_draft_view", subject_ids: [ draft[:subject_id] ], forms: [ "#{draft[:event_oid]}/#{draft[:form_oid]}" ],
                                   filters: { draft: draft[:label] })
  end

  def approve
    text = { "ja" => params[:text_ja], "en" => params[:text_en] }.compact
    result = Queries::Drafts::Approve.call(request_ctx, study: study_id, draft: params[:id], text: text.presence,
                                                        confirm_warnings: params[:confirm_warnings])
    return back_with_failure(result, return_to(query_drafts_path(study_id))) if result.failure?

    value = result.value
    if value[:expired]
      redirect_to return_to(query_drafts_path(study_id)),
                  alert: t("queries.drafts.expired_on_approve.#{value[:expired]}", label: value[:draft].label)
    else
      redirect_to return_to(query_drafts_path(study_id)),
                  notice: t("queries.drafts.done.#{value[:draft].status}", label: value[:draft].label, query: value[:query].label)
    end
  end

  def reject
    result = Queries::Drafts::Reject.call(request_ctx, study: study_id, draft: params[:id], reason: params[:reason])
    return back_with_failure(result, return_to(query_drafts_path(study_id))) if result.failure?

    redirect_to return_to(query_drafts_path(study_id)), notice: t("queries.drafts.done.rejected", label: result.value.label)
  end
end
