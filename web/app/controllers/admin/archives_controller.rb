# frozen_string_literal: true

module Admin
  # 全体のアーカイブの画面（DS-13 6.4・10・11 章。段階 16 の 16-5。2026-12-18 のユーザーの選択「共通のサイドバーに一覧と詳細」
  # 「ファイルごと」）。全体の archive.manage（ダウンロード・廃棄と保存期間の延長の申請・自分の申請の取り下げ）か archive.approve
  # （承認・却下）を持つ人だけ。DB から削除した後は試験のロールと付与が残らないため、試験スコープはアーカイブの記録から求める
  # （Db::Scope の archives: true）。承認は電子署名（再認証。JSON・no-store。SignDialog）、申請・却下・取り下げは Inertia の POST
  # （詳細の画面に戻る）。ダウンロードはファイルごと（DB の archive_download がアクセスログ（非盲検のファイルは監査証跡にも）を残す）
  class ArchivesController < ApplicationController
    include StoredFiles

    before_action { archive_user? || head(:forbidden) }
    before_action { @nav_active = "archives" }

    NUMBER = /\Aarc_[0-9A-Z]{26}\z/

    def index
      Db::Scope.read(request_ctx, studies: :all, archives: true) do
        view = Archives::GlobalView.new(ctx: request_ctx)
        render inertia: "Admin/Archives/Index", props: { archives: view.list, can_manage: view.can_manage?, can_approve: view.can_approve? }
      end
    end

    def show
      return head(:not_found) unless NUMBER.match?(params[:number].to_s)

      id = Db::Scope.read(request_ctx, studies: :all, archives: true) do
        ApplicationRecord.lease_connection.select_value("SELECT id FROM study_archives WHERE number = $1", "Archives", [ params[:number] ])
      end
      return head(:not_found) unless id

      unblinded = unblinded_files(id.to_i)
      Db::Scope.read(request_ctx, studies: :all, archives: true) do
        props = Archives::GlobalView.new(ctx: request_ctx).detail(params[:number], unblinded_files: unblinded,
                                                                  first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session))
        return head(:not_found) unless props

        render inertia: "Admin/Archives/Show", props: { detail: props }
      end
    end

    # ファイルごとのダウンロード（S3 なら 5 分の署名付き URL に移す。手元ではファイルを返す）
    def download
      back = admin_archive_path(params[:number])
      result = Archives::Requests.download_key(request_ctx, archive: params[:number], file: params[:name])
      return head_denied(result.code) if denied?(result)
      return redirect_to(back, alert: result.message) if result.failure?

      filename = File.basename(params[:name].to_s)
      type = file_type(filename)
      stored = Archives::Store.download(result.value, filename:, type:) or return redirect_to(back, alert: t("archives.file_missing"))

      send_stored(stored, filename:, type:)
    end

    def create_request
      result = Archives::Requests.request(request_ctx, archive: params[:number], kind: params[:kind], reason: params[:reason],
                                                       retain_until: params[:retain_until])
      finish(result, t("archives.requested"))
    end

    def approve
      cache_no_store
      result = Archives::Requests.approve(request_ctx, session: Current.user_session, archive: params[:number], request: params[:id],
                                                       comment: params[:comment], login: params[:login], password: params[:password])
      return head_denied(result.code) if denied?(result)
      return render(json: { ok: true, message: t("archives.approved_#{result.value}") }) if result.success?

      render json: { ok: false, code: result.code, message: error_text(result), locked: result.details[:locked] == true,
                     first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session.reload) }
    end

    def reject
      result = Archives::Requests.reject(request_ctx, archive: params[:number], request: params[:id], comment: params[:comment])
      finish(result, t("lifecycle.rejected"))
    end

    def withdraw
      result = Archives::Requests.withdraw(request_ctx, archive: params[:number], request: params[:id])
      finish(result, t("lifecycle.withdrawn"))
    end

    private

    # 非盲検の部分のファイルの一覧（非盲検の接続。edc_app からは見えず、edc_unblinded はアーカイブの表を読めないため ID で引く。DS-13 7.6）
    def unblinded_files(archive_id)
      Db::Scope.unblinded(request_ctx, studies: :all, read_only: true, archives: true) do |st|
        text = st.connection.select_value("SELECT files::text FROM unblinded.archive_parts WHERE archive_id = $1", "Archives", [ archive_id ])
        text ? JSON.parse(text) : []
      end
    end

    def finish(result, notice) = redirect_with_errors(result, notice, back: admin_archive_path(params[:number]), key: :archive) { error_text(_1) }

    def error_text(result)
      code = result.details[:reason_code]
      return result.message unless code

      t("archives.errors.#{code}", default: t("lifecycle.errors.#{code}", default: result.message))
    end

    def file_type(name)
      { ".pdf" => "application/pdf", ".json" => "application/json", ".jsonl" => "application/x-ndjson", ".tsv" => "text/tab-separated-values",
        ".csv" => "text/csv" }.fetch(File.extname(name), "application/octet-stream")
    end
  end
end
