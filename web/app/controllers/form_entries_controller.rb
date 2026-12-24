# frozen_string_literal: true

# フォーム入力（DS-05 6 章、13 章。画面は React・Mantine）: 定義の版で描画し、show_if・derivation はサーバで評価する（入力のたびに
# evaluate を呼ぶ。保存時にも再評価）。閲覧は data.view、入力・入力完了・取り消しはその症例の今の施設の data.entry。
# 値の履歴（history）は監査証跡から（data.view）。エディットチェックの fail の判定を項目の横に警告として出す（DS-06 9 章）。
# フリーズ・ロックのメニュー、SDV の印、フォーム単位の署名のカード（DS-10）。同じ Visit の次のフォームへのリンク（2026-12-13）
class FormEntriesController < InertiaController
  include ViewLog

  before_action { @nav_active = "subjects" }
  before_action { require_permission_or_head("data.view") }

  def show
    viewed = nil
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      state = load_state or next head(:not_found)

      result, = DataCapture::Draft.evaluate(state, {})
      review = review_props(state)
      render inertia: "Forms/Entry", props: {
        study: { id: @study.id, oid: @study.oid },
        subject: { id: state.subject.id, subject_no: state.subject.subject_no, status: state.subject.status,
                   site_code: state.subject.study_site.site_code, href: subject_path(study_id, state.subject.id) },
        event: { id: state.event.id, oid: state.event.event_oid, repeat_no: state.event.repeat_no,
                 name: DataCapture::Presenter.text(state.defn.event(state.event.event_oid)&.dig("name")) || state.event.event_oid },
        form: DataCapture::Presenter.form_definition(state.defn, state.form_oid),
        form_instance: DataCapture::Presenter.form_instance(state.form_instance),
        row_level: state.row_level?,
        next_form: next_form_props(state),
        rows: DataCapture::Presenter.rows(state),
        logic: DataCapture::Presenter.logic(result),
        can_edit: editable?(state) && review[:lock_level].nil?,
        checks: { warnings: check_warnings(state) },
        queries: query_props(state, review[:lock_level]),
        review:,
        urls: { save: form_entry_path(study_id, state.subject.id, state.event.id, state.form_oid),
                 evaluate: evaluate_form_entry_path(study_id, state.subject.id, state.event.id, state.form_oid),
                 reopen: reopen_form_entry_path(study_id, state.subject.id, state.event.id, state.form_oid),
                 history: form_entry_history_path(study_id, state.subject.id, state.event.id, state.form_oid) }
      }
      viewed = state
    end
    log_form_view("form_view", viewed) if viewed
  end

  # 画面の入力（未保存）での表示条件・自動計算（JSON。読み取りだけ）
  def evaluate
    within_read_scope([ study_id ]) do
      state = load_state or next head(:not_found)

      result, ids = DataCapture::Draft.evaluate(state, params[:rows])
      render json: DataCapture::Presenter.logic(result, ids)
    end
  end

  def update
    result = DataCapture::SaveForm.call(request_ctx, study: study_id, event_instance: params[:event_id], form_oid: params[:form_oid],
                                                     lock_version: params[:lock_version], rows: params[:rows] || {},
                                                     removals: params[:removals] || [], complete: params[:complete],
                                                     confirm_reopen: params[:confirm_reopen], row: params[:row])
    return head(:not_found) if result.code == :NOT_FOUND

    if result.success?
      notice = save_notice(result.value)
      issued = result.value[:checks]&.issued.to_i
      notice = "#{notice} #{t('data_capture.queries_issued', n: issued)}" if issued.positive?
      open_manual = result.value[:changed].positive? ? open_manual_queries(result.value[:form_instance]) : 0
      notice = "#{notice} #{t('queries.answer_reminder', n: open_manual)}" if open_manual.positive?
      return redirect_to(form_entry_path(study_id, params[:subject_id], params[:event_id], params[:form_oid]), notice:)
    end

    errors = (result.details[:errors] || {}).dup
    errors["form"] ||= result.message
    errors["confirm_reopen"] = "true" if result.details[:confirm_reopen]
    errors["stale"] = "true" if result.code == :STALE_OBJECT
    redirect_to form_entry_path(study_id, params[:subject_id], params[:event_id], params[:form_oid]), inertia: { errors: }
  end

  def reopen
    within_read_scope([ study_id ]) { @form_instance_id = FormInstance.find_by(study_id:, event_instance_id: params[:event_id], form_oid: params[:form_oid])&.id }
    return head(:not_found) unless @form_instance_id

    result = DataCapture::ReopenForm.call(request_ctx, study: study_id, form_instance: @form_instance_id,
                                                       lock_version: params[:lock_version], reason: params[:reason], row: params[:row])
    return head(:not_found) if result.code == :NOT_FOUND

    path = form_entry_path(study_id, params[:subject_id], params[:event_id], params[:form_oid])
    if result.success?
      notice = params[:row].present? ? t("data_capture.row_reopened", n: params.dig(:row, :row_no)) : t("data_capture.reopened")
      return redirect_to(path, notice:)
    end

    redirect_to path, inertia: { errors: { form: result.message, stale: result.code == :STALE_OBJECT ? "true" : nil }.compact }
  end

  # 値の履歴（項目ごと。監査証跡の item_data.create・update）
  def history
    viewed = nil
    within_read_scope([ study_id ]) do
      state = load_state or next head(:not_found)
      next render(json: { events: [] }) unless state.form_instance

      id = DataCapture::ValueHistory.item_data_id(study_id, state.form_instance.id, params[:group].to_s, params[:row].to_i, params[:item].to_s)
      next render(json: { events: [] }) unless id

      rows = DataCapture::ValueHistory.events(study_id, id)
      render json: { events: rows.map { |at, login, action, old, new, reason, origin, channel|
        { at: Time.zone.parse(at.to_s).iso8601, login:, action:, old_value: json(old), new_value: json(new), reason:, origin:, channel: }
      } }
      viewed = state
    end
    log_form_view("form_history", viewed, item: "#{params[:group]}.#{params[:row]}.#{params[:item]}") if viewed
  end

  private

  # 閲覧の記録（ViewLog）。値の履歴は画面の一部を開くだけなので、開いているフォームの記録（log_view の key）は変えない
  def log_form_view(tool, state, item: nil)
    event = state.event
    forms = [ "#{event.event_oid}/#{state.form_oid}" ]
    filters = { event: event.event_oid, repeat_no: event.repeat_no, form: state.form_oid, item: }
    return write_view(tool, subject_ids: [ state.subject.id ], forms:, filters:) if item

    log_view(tool, key: "#{event.id}/#{state.form_oid}", subject_ids: [ state.subject.id ], forms:, filters:)
  end

  # 保存の知らせ。行ごとの保存（DS-05 決定 12）は行の番号を出す。入力完了のフォーム・行の修正は「入力完了のまま」と出す
  # （2026-12-15 のユーザーの決定。前は入力完了の行の修正も「一時保存しました」と出ていた）
  def save_notice(value)
    return t("data_capture.saved_unchanged") if value[:changed].zero? && !value[:completed_now]

    if params[:row].present?
      key = if value[:completed_now] then "data_capture.row_completed"
      elsif value[:row_status] == "complete" then "data_capture.row_saved_complete"
      else "data_capture.row_saved"
      end
      return t(key, n: value[:row_no])
    end
    !value[:completed_now] && value[:form_instance]&.complete? ? t("data_capture.saved_complete") : t("data_capture.saved")
  end

  # 値を直したフォームの未回答の手動クエリ（手動クエリは値を直しても自動では閉じないため、回答を促す。DS-07 決定 2・5 章）
  def open_manual_queries(form_instance)
    return 0 unless form_instance && can?("query.answer")

    within_read_scope([ study_id ]) do
      DataCapture::EntryView.open_manual_queries(study_id, form_instance.id)
    end
  end

  # クエリの印とやりとりのパネル（DS-07 11 章、決定 13）。その施設の query.read がなければ出さない
  def query_props(state, lock_level)
    site = state.subject.study_site
    return nil unless Access::Policy.allowed?(request_ctx, "query.read", study: study_id, site: site.site_id)

    fi = state.form_instance
    { markers: fi ? Queries::View.new(request_ctx, @study).markers(fi.id) : {},
      form_instance_id: fi&.id,
      can_raise: fi.present? && lock_level != "lock" && Queries::Permissions::ENTRY_SITE_STATUSES.include?(site.status) &&
                 Access::Policy.allowed?(request_ctx, "query.raise", study: study_id, site: site.site_id),
      open_query: Integer(params[:query].to_s, exception: false),
      open_query_cell: open_query_cell(fi),
      urls: { threads: query_threads_path(study_id), raise: queries_path(study_id), check_text: query_check_text_path(study_id) } }
  end

  # 一覧の「フォームを開く」で来たクエリ（?query=）の項目。このフォームのクエリのときだけ "グループ.行番号.項目"（DS-05 13 章）
  def open_query_cell(form_instance)
    id = Integer(params[:query].to_s, exception: false)
    return nil unless id && form_instance

    row = DataCapture::EntryView.query_cell(study_id, id, form_instance.id)
    row&.join(".")
  end

  def json(v) = v.is_a?(String) ? JSON.parse(v) : v

  # フリーズ・ロック（メニューと表示）、SDV の印、フォーム単位の署名のカード（DS-10。ユーザーの決定 2026-12-09）。
  # フリーズ・ロック中は値を変えられない（can_edit を false にする。DB のトリガも拒む）
  def review_props(state)
    fi = state.form_instance
    cfg = Signatures::Settings.for(study_id)
    level = DataCapture::EntryView.lock_level(study_id, state.subject.id, fi&.id)
    target = fi ? Locks::Target.resolve(study_id, "form", fi.id) : Locks::Target.resolve(study_id, "subject", state.subject.id)
    { lock_level: level,
      locks: Locks::View.new(ctx: request_ctx, study: @study).menu(target:),
      signature: Signatures::TargetView.new(ctx: request_ctx, study_id:, subject: state.subject, defn: state.defn, cfg:).form_card(fi),
      sdv: sdv_props(state, cfg, level),
      reauth: { first: Identity::Reauthenticate.first_in_session?(Current.user_session) },
      urls: { sign: signatures_path(study_id) } }
  end

  # SDV の印と帯。SDV の一覧から開いたとき（return_to）は、戻り先の一覧の道を付ける（ユーザーの決定 2026-12-09）
  def sdv_props(state, cfg, level)
    props = Sdv::FormView.new(ctx: request_ctx, study_id:, subject: state.subject, form_instance: state.form_instance, defn: state.defn, cfg:,
                              lock_level: level).props
    props&.merge(return_to: Sdv::ReturnTo.safe(study_id, params[:return_to]))
  end

  # エディットチェックの fail の判定（項目の横の警告。DS-06 5 章・9 章）。キーは「グループ.行.項目」
  def check_warnings(state)
    return [] unless state.form_instance

    Checks::Engine.warnings(study_id:, form_instance_id: state.form_instance.id).map do |w|
      { key: "#{w[:group]}.#{w[:row_no]}.#{w[:item]}", check: w[:check], message: DataCapture::Presenter.text(w[:message]) || w[:check],
        query: w[:query] }
    end
  end

  # 同じ Visit の次のフォーム（症例の画面の並びと同じ: spec の順で、使用終了で記録のないフォームは飛ばす）。Visit の最後のフォームでは
  # nil（次の Visit へは行かない。前のフォームへのリンクも置かない。2026-12-13 のユーザーの選択）
  def next_form_props(state)
    recorded = FormInstance.where(study_id:, event_instance_id: state.event.id).pluck(:form_oid)
    forms = state.defn.event_forms(state.event.event_oid).reject { |f, retired| retired && !recorded.include?(f) }.map(&:first)
    index = forms.index(state.form_oid) or return nil
    oid = forms[index + 1] or return nil
    { oid:, name: DataCapture::Presenter.text(state.defn.form(oid)&.dig("name")) || oid,
      href: form_entry_path(study_id, state.subject.id, state.event.id, oid) }
  end

  def load_state
    state = DataCapture::FormState.load(study_id:, event_instance_id: Integer(params[:event_id], exception: false), form_oid: params[:form_oid].to_s)
    return nil unless state && state.subject.id == params[:subject_id].to_i

    ids = Sites::Visibility.site_ids(request_ctx, study_id, "data.view")
    return nil unless ids.nil? || ids.include?(state.subject.study_site.site_id)

    state
  end

  def editable?(state)
    Access::Policy.allowed?(request_ctx, "data.entry", study: study_id, site: state.subject.study_site.site_id) &&
      %w[enrolling enrollment_closed].include?(state.subject.study_site.status)
  end
end
