# frozen_string_literal: true

# 試験の一覧（DS-01 4.3: 利用者がアクセスできる全試験を試験スコープに入れるのは、試験一覧と study_list だけ）
class HomeController < ApplicationController
  around_action :within_all_studies

  def index
    @nav_active = "home"
    studies = Study.order(:oid).to_a
    ctx = request_ctx
    can_create = Access::Policy.allowed?(ctx, "study.create")
    # CRF ライブラリ（DS-03 10 章）: library.manage か、いずれかの試験で spec.define・spec.review を持つ人
    library = Access::Policy.allowed?(ctx, "library.manage") ||
              studies.any? { Access::Policy.allowed?(ctx, "spec.define", study: _1.id) || Access::Policy.allowed?(ctx, "spec.review", study: _1.id) }
    render inertia: "Home/Index", props: {
      studies: studies.map do |s|
        { id: s.id, oid: s.oid, name: s.name_ja, status: t("studies.statuses.#{s.status}", default: s.status), status_code: s.status,
          url: study_path(s.id),
          members_url: (study_members_path(s.id) if Access::Policy.allowed?(ctx, "user.manage", study: s.id)),
          queries: query_counts(s), review: review_counts(s) }
      end,
      urls: { new_study: (new_study_path if can_create), library: (library_forms_path if library) }
    }
  end

  private

  # クエリの件数（DS-07 9 章の画面の側）: 施設（query.answer）は未回答、発行者側（query.raise）は確認待ち（回答済み）。一覧へのリンク
  def query_counts(study)
    return [] unless Access::Policy.allowed?(request_ctx, "query.read", study: study.id)

    counts = Queries::View.new(request_ctx, study).counts.map do |status, n|
      { status:, count: n, label: t("queries.home.#{status}", n:), url: queries_path(study.id, status:) }
    end
    # AI の下書きの承認待ち（DS-07 7.2。承認する人だけ）
    if Access::Policy.allowed?(request_ctx, "query.approve_draft", study: study.id)
      drafts = Queries::DraftView.new(request_ctx, study).pending_summary
      counts << { status: "drafts", count: drafts[:count], label: t("queries.home.drafts", n: drafts[:count]), url: query_drafts_path(study.id) }
    end
    counts
  end

  # 署名できる症例・SDV の未了・ロックの解除の承認待ち（DS-10）、公開の承認待ち（DS-11。本番の試験全体の release.approve。
  # ユーザーの決定 2026-12-11）、本人確認待ちの招待（DS-02 9.2。user.manage。施設を限った付与ではその施設の行。2026-12-19）
  def review_counts(study)
    counts = Signatures::HomeCounts.for(request_ctx, study)
    if Access::Policy.allowed?(request_ctx, "user.manage", study: study.id)
      n = Identity::PendingInvitations.visible(request_ctx, study.id).count
      counts << { key: "identity_pending", count: n, url: study_members_path(study.id) } if n.positive?
    end
    if Mcp::Settings.env == "production" && Access::Policy.allowed?(request_ctx, "release.approve", study: study.id)
      n = ChangeRequest.where(study_id: study.id, kind: "publish", status: "pending").count
      counts << { key: "publish", count: n, url: change_requests_path(study.id) }
    end
    counts.map { _1.merge(label: t("home.review.#{_1[:key]}", n: _1[:count])) }
  end

  def within_all_studies(&) = within_read_scope(:all, &)
end
