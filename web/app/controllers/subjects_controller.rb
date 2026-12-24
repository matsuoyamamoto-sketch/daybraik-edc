# frozen_string_literal: true

# 症例（DS-05 13 章。画面は React・Mantine）: 症例 × Visit の一覧（data.view。施設を限った付与ではその施設の症例だけ）、
# 症例の登録（その施設の data.entry）、症例の詳細（状態の変更・Visit を開く・施設の移動の申請）、
# 割付（割付の Visit のカード。DS-09 12 章）と緊急キーオープン（ダイアログ。群は JSON の応答にだけ入れる）、
# 責任医師の署名のカードとフリーズ・ロックのメニュー（DS-10）
class SubjectsController < InertiaController
  include ViewLog

  before_action { @nav_active = "subjects" }
  before_action(only: %i[index show]) { require_permission_or_head("data.view") }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      version = DataCapture::Definition.current_version(study_id)
      defn = version && DataCapture::Definition.for_version(version)
      view_sites = Sites::Visibility.site_ids(request_ctx, study_id, "data.view")
      filters = { site: params[:site].presence&.to_i, status: params[:status].presence, q: params[:q].presence }
      signatures = Signatures::Settings.for(study_id).subject_level?
      grid = defn ? Subjects::Grid.new(study_id:, defn:, site_ids: view_sites, filters:, page: params[:page], signatures:).call : nil
      render inertia: "Subjects/Index", props: {
        study: study_props,
        version: version&.label,
        filters: filters.compact,
        statuses: Subject::STATUSES.map { { value: _1, label: t("subjects.statuses.#{_1}") } },
        sites: visible_sites(view_sites).map { site_props(_1) },
        register_sites: register_sites.map { site_props(_1) },
        events: defn ? defn.events.reject { _1.key?("retired") }.map { { oid: _1["oid"], name: DataCapture::Presenter.text(_1["name"]), type: _1["type"] } } : [],
        grid:
      }
    end
  end

  def create
    result = Subjects::Register.call(request_ctx, study: study_id, study_site: params[:study_site_id])
    return redirect_to(subjects_path(study_id), alert: result.message) unless result.success?

    redirect_to subject_path(study_id, result.value.id), notice: t("subjects.register.done", subject_no: result.value.subject_no)
  end

  def show
    viewed = nil
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      subject = Subject.includes(:study_site, :registered_study_site).find_by(study_id:, id: params[:id]) or next head(:not_found)
      next head(:not_found) unless visible_site?(subject.study_site, "data.view")

      version = DataCapture::Definition.current_version(study_id)
      defn = version && DataCapture::Definition.for_version(version)
      review = review_props(subject, defn)
      render inertia: "Subjects/Show", props: {
        study: study_props,
        subject: subject_props(subject, defn),
        dates: defn ? dates_props(subject, defn) : { consent: nil, treatment_form: nil, observation_form: nil },
        events: defn ? event_props(subject, defn) : [],
        # フリーズ・ロック中は Visit を開く・状態を変えることができない（DB のトリガも拒む。DS-10 6.1）
        can: { entry: entry_allowed?(subject) && review[:locks][:level].nil?, transfer: can?("site.manage") },
        reauth: { first: Identity::Reauthenticate.first_in_session?(Current.user_session) },
        transfer: transfer_props(subject),
        registration: defn&.registration,
        randomizations: defn ? Randomization::SubjectView.new(ctx: request_ctx, study: @study, subject:, defn:).call : [],
        review:
      }
      viewed = subject.id
    end
    log_view("subject_view", key: viewed, subject_ids: [ viewed ]) if viewed
  end

  def status
    p = params.permit(:lock_version, :to, :date, :consent_withdrawn_on, :reason)
    result = Subjects::ChangeStatus.call(request_ctx, study: study_id, subject: params[:id], lock_version: p[:lock_version], to: p[:to],
                                                      date: p[:date], consent_withdrawn_on: p[:consent_withdrawn_on], reason: p[:reason])
    finish(result, t("subjects.status.done", status: t("subjects.statuses.#{p[:to]}", default: p[:to].to_s)))
  end

  def open_event
    result = Subjects::OpenEvent.call(request_ctx, study: study_id, subject: params[:id], event_oid: params[:event_oid],
                                                   confirm_after_end: params[:confirm_after_end])
    finish(result, t("subjects.events.opened"))
  end

  # Visit を閉じて戻す（DS-05 7.1）。フォームのない Visit だけ。理由は求めない
  def close_event
    result = Subjects::CloseEvent.call(request_ctx, study: study_id, subject: params[:id], event_instance: params[:event_id])
    finish(result, result.success? ? t("subjects.events.closed", event: event_label(result.value)) : nil)
  end

  def transfer
    result = Subjects::Transfer.call(request_ctx, study: study_id, subject: params[:id], from_study_site: params[:from_study_site_id],
                                                  to_study_site: params[:to_study_site_id], reason: params[:reason])
    finish(result, result.success? ? t("subjects.transfer.done", subject_no: result.value.subject_no, site: result.value.study_site.site_code) : nil)
  end

  def randomize
    result = Randomization::Allocate.call(request_ctx, study: study_id, subject: params[:id])
    return head(:not_found) if result.code == :NOT_FOUND
    if result.success?
      v = result.value
      return redirect_to(subject_path(study_id, params[:id]),
                         notice: t("randomization.allocate.done", subject_no: v[:subject_no], allocation_no: v[:allocation_no], date: v[:randomized_on]))
    end

    redirect_to subject_path(study_id, params[:id]), inertia: { errors: { randomize: randomization_error(result) } }
  end

  # 緊急キーオープン（JSON）。群は応答にだけ入れ、ページの値・履歴・ログには残さない（no-store）
  def emergency_unblind
    cache_no_store
    result = Randomization::Unblind.call(request_ctx, session: Current.user_session, study: study_id, subject: params[:id],
                                                      reason: params[:reason], login: params[:login], password: params[:password])
    return head_denied(result.code) if denied?(result)

    after_view_action # 窓を閉じると画面を読み直す
    return render(json: { ok: true, **result.value }) if result.success?

    render json: { ok: false, code: result.code, message: randomization_error(result), locked: result.details[:locked] == true,
                   first_reauth: Identity::Reauthenticate.first_in_session?(Current.user_session.reload) }
  end

  private

  # 責任医師の署名のカード（症例単位の試験）又はフォームの署名の一覧（フォーム単位の試験）、フリーズ・ロックのメニュー（DS-10）
  def review_props(subject, defn)
    cfg = Signatures::Settings.for(study_id)
    view = Signatures::TargetView.new(ctx: request_ctx, study_id:, subject:, defn:, cfg:)
    { signature: view.subject_card, signature_forms: view.form_list,
      locks: Locks::View.new(ctx: request_ctx, study: @study).menu(target: Locks::Target.resolve(study_id, "subject", subject.id)),
      urls: { sign: signatures_path(study_id) } }
  end

  # DB のエラー（DS-09 14 章のコード）を画面の文言にする。知らないコードは DB の文言のまま
  def randomization_error(result)
    code = result.details[:reason_code]
    code ? t("randomization.errors.#{code}", default: result.message) : result.message
  end

  def finish(result, notice)
    return head(:not_found) if result.code == :NOT_FOUND
    return redirect_to(subject_path(study_id, params[:id]), notice:) if result.success?

    errors = { base: result.message }
    errors[:confirm_after_end] = "true" if result.details[:confirm_after_end]
    redirect_to subject_path(study_id, params[:id]), inertia: { errors: }
  end

  def study_props
    { id: @study.id, oid: @study.oid, name: Localized.pick(@study.name_ja, @study.name_en) }
  end

  def site_props(ss) = { id: ss.id, site_code: ss.site_code, name: ss.name_ja, status: ss.status }

  # 閉じた Visit の名前（繰り返し・予定外は回も）
  def event_label(v) = v[:repeating] ? t("subjects.events.repeat_label", name: v[:name], n: v[:repeat_no]) : v[:name]

  def visible_sites(view_sites)
    rel = StudySite.where(study_id:).selectable.order(:site_code)
    view_sites ? rel.where(site_id: view_sites) : rel
  end

  # 登録できる施設: data.entry を持ち、登録中
  def register_sites
    entry = Sites::Visibility.site_ids(request_ctx, study_id, "data.entry")
    return [] if entry&.empty? || !can_any?("data.entry")

    rel = StudySite.where(study_id:, status: "enrolling").order(:site_code)
    entry ? rel.where(site_id: entry) : rel
  end

  def can_any?(permission) = Sites::Visibility.site_ids(request_ctx, study_id, permission).then { _1.nil? || _1.any? }

  def visible_site?(study_site, permission)
    ids = Sites::Visibility.site_ids(request_ctx, study_id, permission)
    ids.nil? || ids.include?(study_site.site_id)
  end

  def entry_allowed?(subject) = Access::Policy.allowed?(request_ctx, "data.entry", study: study_id, site: subject.study_site.site_id)

  def subject_props(s, defn = nil)
    { id: s.id, subject_no: s.subject_no, status: s.status, is_test: s.is_test, lock_version: s.lock_version,
      site: site_props(s.study_site), registered_site: s.registered_study_site_id == s.study_site_id ? nil : site_props(s.registered_study_site),
      enrolled_on: s.enrolled_on&.iso8601, eligibility_confirmed_on: s.eligibility_confirmed_on&.iso8601,
      randomized_on: s.randomized_on&.iso8601, treatment_ended_on: s.treatment_ended_on&.iso8601, ended_on: s.ended_on&.iso8601,
      consent_withdrawn_on: s.consent_withdrawn_on&.iso8601, withdrawal_data_use: s.withdrawal_data_use, ended: s.ended?,
      transitions: s.transitions(by_form: defn&.observation_end_by_form? || false), status_changed_at: s.status_changed_at&.iso8601 }
  end

  # 症例の日付の項目（DS-05 4.2）: 同意取得日は CRF の値（入力中も出し、入力中と分かるようにする）、治療終了・観察終了はどのフォームで変わるか
  def dates_props(subject, defn)
    consent = defn.consent_date_ref.presence&.then do |ref|
      value, status = Subjects::DetailView.consent(study_id, subject.id, ref)
      { ref:, form: form_label(defn, ref), value:, complete: status == "complete" }
    end
    { consent:, treatment_form: defn.treatment_end_ref.presence&.then { form_label(defn, _1) },
      observation_form: defn.observation_end&.dig("date")&.then { form_label(defn, _1) } }
  end

  def form_label(defn, ref)
    oid = ref.split(".").first
    name = DataCapture::Presenter.text(defn.form(oid)&.dig("name"))
    name.present? ? I18n.t("subjects.form_label", name:, oid:) : oid
  end

  def event_props(subject, defn)
    instances = EventInstance.where(study_id:, subject_id: subject.id).order(:event_oid, :repeat_no).group_by(&:event_oid)
    states = Subjects::DetailView.form_states(study_id, subject.id)
                                 .group_by { _1[0].to_i }.transform_values { |rows| rows.to_h { [ _1[1], _1[2] ] } }
    counts = Subjects::DetailView.row_counts(study_id, subject.id)
                                 .to_h { |ei, f, done, open| [ [ ei.to_i, f ], { complete: done.to_i, in_progress: open.to_i } ] }
    used = Subjects::CloseEvent.used_ids(study_id, instances.values.flatten.map(&:id))
    # Visit の予定（DS-05 7.2）: 開いた回と、まだ開いていない次の 1 回
    schedule = Subjects::Schedule.new(study_id:, defn:)
    slots = schedule.call([ subject ]).fetch(subject.id).group_by(&:event_oid)
    defn.events.filter_map do |e|
      list = instances[e["oid"]] || []
      next if e.key?("retired") && list.empty?

      { oid: e["oid"], name: DataCapture::Presenter.text(e["name"]), type: e["type"], repeating: e["repeating"] == true,
        max_repeats: e["max_repeats"], retired: e.key?("retired"),
        schedule: (slots[e["oid"]] || []).map { schedule.props(_1) },
        after_end: subject.ended? && !defn.allow_after_end?(e["oid"]),
        can_open: !e.key?("retired") && (list.empty? || e["repeating"] == true || e["type"] == "unscheduled") &&
                  (e["max_repeats"].nil? || list.size < e["max_repeats"]) && !(subject.withdrawn? && e["type"] == "follow_up"),
        instances: list.map do |ei|
          recorded = states[ei.id] || {}
          forms = defn.event_forms(e["oid"]).filter_map do |f, retired|
            next if retired && !recorded.key?(f)

            { oid: f, name: DataCapture::Presenter.text(defn.form(f)&.dig("name")) || f, status: recorded[f] || "missing", retired:,
              href: form_entry_path(study_id, subject.id, ei.id, f),
              row_counts: defn.row_level?(e["oid"], f) ? counts.fetch([ ei.id, f ], { complete: 0, in_progress: 0 }) : nil }
          end
          { id: ei.id, repeat_no: ei.repeat_no, opened_at: ei.opened_at.iso8601, after_end_confirmed: ei.opened_after_end_confirmed, forms:,
            can_close: Subjects::CloseEvent.closable?(e, ei, last_repeat_no: list.last.repeat_no, used: used.include?(ei.id)) }
        end }
    end
  end

  # 施設の移動（DS-05 4.1）: 今の施設（確認の窓に出し、送り返して移動の間に変わっていないかを DB が確かめる）と移動先の候補
  def transfer_props(subject)
    targets = StudySite.where(study_id:, status: %w[enrolling enrollment_closed]).where.not(id: subject.study_site_id)
                       .order(:site_code).map { site_props(_1) }
    { from: site_props(StudySite.find_by!(study_id:, id: subject.study_site_id)), targets: }
  end
end
