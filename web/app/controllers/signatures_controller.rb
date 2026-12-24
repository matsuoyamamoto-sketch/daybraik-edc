# frozen_string_literal: true

# 責任医師の電子署名（DS-10 4 章。ユーザーの決定 2026-12-09: 症例のカード＋署名待ちの一覧、まとめての署名）。
# 一覧は form.sign を持つ施設の症例（フォーム単位の試験は forms のフォーム）。署名は JSON（再認証と一緒。1 件か 2 件以上）
class SignaturesController < InertiaController
  include ViewLog

  before_action { @nav_active = "signatures" }
  before_action(only: :index) { require_permission_or_head("form.sign") }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      cfg = Signatures::Settings.for(study_id)
      version = DataCapture::Definition.current_version(study_id)
      defn = version && DataCapture::Definition.for_version(version)
      filters = { status: params[:status].presence, site: params[:site].presence, q: params[:q].presence }
      list = cfg.sig_enabled ? Signatures::Worklist.new(ctx: request_ctx, study_id:, cfg:, defn:, filters:, page: params[:page]) : nil
      render inertia: "Signatures/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        settings: { enabled: cfg.sig_enabled, level: cfg.level, forms: cfg.forms, target_type: cfg.target_type },
        filters: filters.compact,
        sites: sign_sites(list&.site_ids),
        list: list&.call,
        meaning: Signatures::Settings.meaning_text("responsibility"),
        signer_name: Current.actor.display_name,
        reauth: { first: Identity::Reauthenticate.first_in_session?(Current.user_session) },
        max: Signatures::Sign::MAX,
        urls: { sign: signatures_path(study_id), index: signatures_path(study_id) }
      }
    end
  end

  # 署名（JSON）。target_ids が 2 件以上ならまとめての署名（1 回の再認証）
  def create
    cache_no_store
    result = Signatures::Sign.call(request_ctx, session: Current.user_session, study: study_id, target_type: params[:target_type].to_s,
                                                target_ids: Array(params[:target_ids]), login: params[:login], password: params[:password])
    return head_denied(result.code) if denied?(result)

    after_view_action # 画面を読み直す（SignDialog）
    return render(json: { ok: true, count: result.value[:count], message: t("signatures.done", n: result.value[:count]) }) if result.success?

    render json: { ok: false, code: result.code, message: error_message(result), locked: result.details[:locked] == true,
                   first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session.reload) }
  end

  private

  def error_message(result)
    code = result.details[:reason_code]
    code ? t("signatures.errors.#{code}", default: result.message) : result.message
  end

  def sign_sites(site_ids)
    rel = StudySite.where(study_id:).selectable.order(:site_code)
    rel = rel.where(site_id: site_ids) if site_ids
    rel.map { { id: _1.id, site_code: _1.site_code } }
  end
end
