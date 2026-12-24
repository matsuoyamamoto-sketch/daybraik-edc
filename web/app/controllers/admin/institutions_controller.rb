# frozen_string_literal: true

module Admin
  # 医療機関の辞書（DS-04 21 章。管理者権限 institution.manage）: 今の辞書・入れ替え待ちの辞書と今の辞書との増減・取り込みの記録の
  # 画面、CSV の取り込み（入れ替え待ちにする）・入れ替え・取り消し。辞書の CSV は tools/institutions/make_institutions.py で作る
  class InstitutionsController < ApplicationController
    before_action { institution_manager? || head(:forbidden) }
    before_action { @nav_active = "institutions" }

    HISTORY = 50

    def index
      Db::Scope.read(request_ctx, studies: []) { render inertia: "Admin/Institutions", props: index_props }
    end

    def create
      file = params[:institution_file]
      return redirect_to(admin_institutions_path, alert: t("institutions.admin.no_file")) unless file.respond_to?(:read)

      result = Institutions::Stage.call(request_ctx, file_name: file.original_filename, bytes: file.read(Institutions::CsvFile::MAX_BYTES + 1))
      return redirect_to(admin_institutions_path, notice: t("institutions.admin.staged", count: result.value.row_count)) if result.success?
      return redirect_to(admin_institutions_path, alert: result.message) unless result.details[:errors]

      # 読めないファイルは誤りの一覧を同じ画面に（URL は取り込みのため、再読み込みでは画面に戻る）
      flash.now[:alert] = result.message
      Db::Scope.read(request_ctx, studies: []) do
        render inertia: "Admin/Institutions", status: :unprocessable_content, props: index_props(file_errors: result.details[:errors])
      end
    end

    def apply = decide(Institutions::Apply, "institutions.admin.applied")
    def discard = decide(Institutions::Discard, "institutions.admin.discarded")

    private

    def decide(service, notice)
      result = service.call(request_ctx, import_id: params[:id])
      return redirect_to(admin_institutions_path, alert: result.message) if result.failure?

      redirect_to admin_institutions_path, notice: t(notice, count: result.value.row_count)
    end

    def index_props(file_errors: [])
      imports = InstitutionImport.includes(:stager, :decider).order(id: :desc).limit(HISTORY).to_a
      applied = imports.find { _1.status == "applied" } || InstitutionImport.applied.first
      staged = imports.find { _1.status == "staged" }
      { current: applied && import_props(applied),
        staged: staged && import_props(staged).merge(diff: Institutions::Directory.diff(staged, applied),
                                                     urls: { apply: admin_apply_institution_path(staged), discard: admin_discard_institution_path(staged) }),
        history: imports.map { import_props(_1) }, file_errors:, columns: Institutions::CsvFile::COLUMNS,
        sources: Institutions::Directory.sources,
        urls: { upload: admin_institutions_path } }
    end

    def import_props(record)
      { id: record.id, status: record.status, status_label: t("institutions.statuses.#{record.status}"), file_name: record.file_name,
        file_sha256: record.file_sha256_hex, row_count: record.row_count, hospital_count: record.hospital_count,
        name_en_count: record.name_en_count, code_as_of: record.code_as_of.iso8601, name_en_as_of: record.name_en_as_of&.iso8601,
        staged: "#{record.stager&.display_name} #{l(record.staged_at, format: :long)}",
        decided: record.decided_at && "#{record.decider&.display_name} #{l(record.decided_at, format: :long)}",
        superseded_at: record.superseded_at && l(record.superseded_at, format: :long) }
    end
  end
end
