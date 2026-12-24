# frozen_string_literal: true

module Mcp
  # ツールのハンドラ（DS-08 3 章）。DS-03〜DS-07 のサービスを channel: mcp・origin: ai_assisted の文脈で呼ぶだけ（URS-MCP-002）。
  # ハンドラは call(Dispatcher::Call) で [structuredContent（request_id を除く）, 日本語の短い要約] を返し、失敗は ToolError を上げる。
  # ここにないツールは tools/list に出さない（作ったものから順に足す）
  module Tools
    REGISTRY = {
      "whoami" => Whoami, "study_list" => StudyList, "study_get" => StudyGet, "role_list" => RoleList,
      "spec_get" => SpecGet, "spec_validate" => SpecValidate, "spec_plan" => SpecPlan, "spec_apply" => SpecApply,
      "spec_review_list" => SpecReviewList,
      "library_list" => LibraryList, "library_get" => LibraryGet, "protocol_get" => ProtocolGet,
      "site_list" => SiteList, "site_plan" => SitePlan, "site_apply" => SiteApply,
      "user_list" => UserList, "user_plan" => UserPlan, "user_apply" => UserApply,
      "subject_list" => SubjectList, "form_data_get" => FormDataGet, "data_listing" => DataListing,
      "uat_testdata_plan" => UatTestdataPlan, "uat_testdata_apply" => UatTestdataApply,
      "uat_check_run" => UatCheckRun,
      "query_list" => QueryList, "query_stats" => QueryStats, "deviation_list" => DeviationList, "kri_get" => KriGet,
      "query_draft_plan" => QueryDraftPlan, "query_draft_apply" => QueryDraftApply, "query_draft_list" => QueryDraftList,
      "release_status" => ReleaseStatus, "release_plan" => ReleasePlan, "release_apply" => ReleaseApply
    }.freeze

    BLINDING = StudyBuild::Engine::BLINDING.invert.freeze # DB の値 => MCP の値（open / single_blind / double_blind）

    module_function

    def name_of(record) = { "ja" => record.name_ja, "en" => record.name_en.presence }.compact
    def read(call, &) = Db::Scope.read(call.ctx, studies: [ call.study.id ], &)

    # 試験の症例のうち、その権限の付与の施設のもの（施設を限った付与ではその施設だけ。今の施設で決める）。Db::Scope の中で呼ぶ
    def visible_subjects(call, permission)
      study_id = call.study.id
      rel = Subject.where(study_id:)
      site_ids = Sites::Visibility.site_ids(call.ctx, study_id, permission)
      site_ids ? rel.where(study_site_id: StudySite.where(study_id:, site_id: site_ids).select(:id)) : rel
    end
  end
end
