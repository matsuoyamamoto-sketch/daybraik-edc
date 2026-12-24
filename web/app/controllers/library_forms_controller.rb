# frozen_string_literal: true

require "yaml"

# CRF ライブラリ（DS-03 10 章）。閲覧は library.manage か、いずれかの試験で spec.define・spec.review を持つ人。
# 登録・承認・却下・使用終了は全体の library.manage
class LibraryFormsController < ApplicationController
  before_action :require_viewer
  before_action :require_manager, only: %i[new create decide retire]
  before_action { @nav_active = "home" } # 入口は試験の一覧

  def index
    scope = manager? ? LibraryForm.all : LibraryForm.approved
    status = params[:status].presence_in(LibraryForm::STATUSES)
    scope = scope.where(status:) if status
    forms = scope.order(:form_oid, version: :desc).limit(500).map do |lf|
      { id: lf.id, form_oid: lf.form_oid, version: lf.version, name: localized_name(lf), status: t("library.statuses.#{lf.status}"),
        status_code: lf.status, registered_at: helpers.local_time(lf.registered_at), url: library_form_path(lf.id) }
    end
    render inertia: "LibraryForms/Index", props: {
      forms:, status:, manager: manager?,
      statuses: (LibraryForm::STATUSES.map { { value: _1, label: t("library.statuses.#{_1}") } } if manager?),
      urls: { index: library_forms_path, new: (new_library_form_path if manager?) }
    }
  end

  def show
    form = LibraryForm.find_by(id: params[:id]) or return head(:not_found)
    return head(:not_found) unless manager? || form.status == "approved"

    users = User.where(id: [ form.registered_by, form.decided_by, form.retired_by ].compact).pluck(:id, :login).to_h
    when_by = ->(at, by, note = nil) { at && [ "#{helpers.local_time(at)}（#{users[by]}）", note.presence ].compact.join(" ") }
    render inertia: "LibraryForms/Show", props: {
      form: { label: form.label, name: [ form.name_ja, form.name_en.presence ].compact.join(" / "),
              status: t("library.statuses.#{form.status}"), status_code: form.status, description: form.description,
              registered: when_by.call(form.registered_at, form.registered_by),
              decided: when_by.call(form.decided_at, form.decided_by, form.decision_comment),
              retired: when_by.call(form.retired_at, form.retired_by, form.retire_reason), sha256: form.content_sha256_hex },
      yaml: YAML.dump(StudyBuild::LibraryContent.to_fragment(form.content_json)),
      urls: { index: library_forms_path,
              decide: (decide_library_form_path(form.id) if manager? && form.status == "draft"),
              retire: (retire_library_form_path(form.id) if manager? && form.status == "approved") }
    }
  end

  def new
    render inertia: "LibraryForms/New", props: new_props
  end

  # 検査のエラーは一覧を示す（URL は /library のため、再読み込みでは一覧に戻る）
  def create
    input = params.permit(:fragment_yaml, :description).to_h.symbolize_keys
    file = params[:fragment_file]
    input[:fragment_yaml] = file.read(EdcSpec::Loader::MAX_BYTES + 1).force_encoding(Encoding::UTF_8) if file.respond_to?(:read)
    result = Library::Register.call(request_ctx, fragment_yaml: input[:fragment_yaml], description: input[:description])
    if result.success?
      excluded = result.value[:excluded_checks]
      notice = t("library.register.done", label: result.value[:form].label)
      notice += " #{t('library.register.excluded', checks: ListText.join(excluded, :comma))}" if excluded.any?
      return redirect_to(library_form_path(result.value[:form].id), notice:)
    end

    flash.now[:alert] = result.message
    render inertia: "LibraryForms/New", status: :unprocessable_content,
           props: new_props(Array(result.details[:errors]).map { { path: _1["path"], message: _1["message"] } })
  end

  def decide
    result = Library::Decide.call(request_ctx, form: params[:id], decision: params[:decision], comment: params[:comment])
    finish(result, "library.decide.#{params[:decision] == 'approve' ? 'approved' : 'rejected'}")
  end

  def retire
    finish(Library::Retire.call(request_ctx, form: params[:id], reason: params[:reason]), "library.retire.done")
  end

  private

  def new_props(spec_errors = []) = { spec_errors:, urls: { create: library_forms_path, index: library_forms_path } }

  def localized_name(form) = Localized.pick(form.name_ja, form.name_en)

  def finish(result, key) = redirect_result(result, library_form_path(params[:id])) { t(key) }

  def manager?
    @manager_flag = Access::Policy.allowed?(request_ctx, "library.manage") if @manager_flag.nil?
    @manager_flag
  end

  # いずれかの試験で spec.define 又は spec.review を持つか
  def builder?
    within_read_scope(:all) do
      Access::Scope.study_ids(Current.actor).any? do |sid|
        Access::Policy.allowed?(request_ctx, "spec.define", study: sid) || Access::Policy.allowed?(request_ctx, "spec.review", study: sid)
      end
    end
  end

  def require_viewer
    head(:forbidden) unless manager? || builder?
  end

  def require_manager
    head(:forbidden) unless manager?
  end
end
