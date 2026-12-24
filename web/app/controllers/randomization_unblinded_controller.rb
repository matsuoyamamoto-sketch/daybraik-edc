# frozen_string_literal: true

# 割付（非盲検）の画面（DS-09 12 章）: 割付の一覧（群・層・割付数）・割付表（登録・使用中止・残りの行数）・リプレイ検証（結果・実行・報告）。
# 見るのは試験で rand.unblinded_view を持つ人（割付責任者）。値は非盲検の接続（edc_unblinded。Db::Scope.unblinded）で読み、
# 画面を開いたことをアクセスログ（unblinded_view）に残す。画面は帯の色を変えて「非盲検」を常に出す（ユーザーの決定 18、props の unblinded）。
# 描画は非盲検の接続の外で行う（サイドバーなどは主の接続で読む）。ブラウザの履歴の値は暗号化される（inertia_rails の encrypt_history）
# 出力（15-8。DS-12 7.5・決定 9）: 割付群の CSV・SAS の依頼・自分の割付群の出力の一覧・ダウンロード。export.blinded も持つ人だけ
# （タブもその人だけに出す）。依頼とダウンロードは非盲検の接続（DB の unblinded.export_request_assignments・export_download_assignments）。
# 一覧は群を含まないので主の接続で読み、開いてもアクセスログ unblinded_view は残さない（作成中は 5 秒ごとに読み直すため）。
# ダウンロードはアクセスログ export_download と監査証跡 export.download_unblinded に残る（DB）
# 群ごとの割付（DS-09 決定 22）: 割付が 2 つ以上なら画面の上で割付を選ぶ（パラメータ rand。省けば最初の割付）。割付の一覧・割付表・
# リプレイ検証・シミュレーションは割付ごと、出力は 1 つの表（割付を選ばない）
# シミュレーション（DS-09 11 章。段階 22）: 版と想定を入れて依頼し、ジョブが R で妥当性レポートを作る。実際の割付・群を読まないため、
# 一覧・依頼・報告は主の接続で読み、アクセスログ unblinded_view は残さない（作成中は 5 秒ごとに読み直す）。依頼は監査証跡に残る（DB）。
# 報告は R が作る HTML をそのまま返す（スクリプトのない文書。CSP で読み込み・スクリプトを止める）
class RandomizationUnblindedController < InertiaController
  include ExportJobPages

  before_action { @nav_active = "rand_unblinded" }
  before_action { require_permission_or_head("rand.unblinded_view") }
  before_action(only: %i[exports request_export export_file export_password]) { require_permission_or_head("export.blinded") }
  before_action :load_design

  def allocations
    data = unblinded_view("allocations") { |v| v.allocations.tap { |d| @logged = { count: d[:rows].size } } }
    render inertia: "Randomization/Allocations", props: page_props("allocations").merge(data)
  end

  def lists
    data = unblinded_view("lists", &:lists)
    data[:lists].each { _1[:retire_url] = retire_randomization_list_path(study_id, _1[:id], **rand_param) }
    render inertia: "Randomization/Lists", props: page_props("lists").merge(
      data, list_method: @design.list?, can_upload: can?("rand.list_upload"),
            urls: { preview: preview_randomization_list_path(study_id, **rand_param), create: randomization_lists_path(study_id, **rand_param) }
    )
  end

  # 割付表の確認（JSON。保存しない）
  def preview_list
    cache_no_store
    file = params[:file]
    return render(json: { ok: false, message: t("randomization.lists.no_file") }) unless file.respond_to?(:read)

    result = Randomization::Lists.preview(request_ctx, study_id:, design: @design, file_name: file.original_filename,
                                                       bytes: file.read(TabularFile::MAX_BYTES + 1), reason: params[:reason])
    return head(:forbidden) if result.code == :PERMISSION_DENIED
    return render(json: { ok: true, preview: result.value }) if result.success?

    render json: { ok: false, message: list_error(result), errors: result.details[:errors] || [] }
  end

  def create_list
    file = params[:file]
    return redirect_to(randomization_lists_path(study_id, **rand_param), alert: t("randomization.lists.no_file")) unless file.respond_to?(:read)

    result = Randomization::Lists.upload(request_ctx, study_id:, design: @design, file_name: file.original_filename,
                                                      bytes: file.read(TabularFile::MAX_BYTES + 1),
                                                      reason: params[:reason], expected_sha256: params[:expected_sha256])
    return head(:forbidden) if result.code == :PERMISSION_DENIED
    return redirect_to(randomization_lists_path(study_id, **rand_param), notice: t("randomization.lists.uploaded", id: result.value[:id], rows: result.value[:rows])) if result.success?

    redirect_to randomization_lists_path(study_id, **rand_param), alert: list_error(result)
  end

  def retire_list
    result = Randomization::Lists.retire(request_ctx, study_id:, list_id: params[:id], reason: params[:reason])
    return head(:forbidden) if result.code == :PERMISSION_DENIED
    return redirect_to(randomization_lists_path(study_id, **rand_param), notice: t("randomization.lists.retired", id: result.value)) if result.success?

    redirect_to randomization_lists_path(study_id, **rand_param), alert: list_error(result)
  end

  def verifications
    data = unblinded_view("verifications") { |v| { verifications: v.verifications } }
    render inertia: "Randomization/Verifications", props: page_props("verifications").merge(data, urls: { run: randomization_verifications_path(study_id, **rand_param) })
  end

  def verification
    id = Integer(params[:id], exception: false) or return head(:not_found)
    data = unblinded_view("verification_report", id:) { |v| v.verification(id) }
    return head(:not_found) unless data

    render inertia: "Randomization/Verification", props: page_props("verifications", select: false).merge(verification: data)
  end

  # 求めたときの検証（DS-09 10.3。中間・最終解析の前など）。結果は記録に残し、一覧に戻る
  def verify
    r = Randomization::Verify.run(request_ctx, study_id:, kind: "manual", rand_id: @design.id)
    message = t("randomization.verify.done.#{r[:result]}", allocations: r[:allocations], seq: r[:first_mismatch_seq])
    redirect_to randomization_verifications_path(study_id, **rand_param), (r[:result] == "match" ? :notice : :alert) => message
  end

  def simulations
    data = Randomization::Simulate.page(request_ctx, study_id:, design: @design)
    data[:simulations].each { _1[:report_url] = randomization_simulation_path(study_id, _1[:id], **rand_param) if _1[:report] }
    render inertia: "Randomization/Simulations", props: page_props("simulations").merge(
      data, urls: { create: randomization_simulations_path(study_id, **rand_param) }
    )
  end

  def simulate
    result = Randomization::Simulate.request(request_ctx, study_id:, rand_id: @design.id, version_id: params[:version_id],
                                                          assumptions: params[:assumptions]&.to_unsafe_h || {})
    return redirect_failure(result, randomization_simulations_path(study_id, **rand_param)) if result.failure?

    redirect_to randomization_simulations_path(study_id, **rand_param), notice: t("randomization.simulations.requested", id: result.value)
  end

  # 報告（R の HTML。スクリプト・外部の読み込みなし）。新しいタブで開く
  def simulation
    html = Randomization::Simulate.report(request_ctx, study_id:, id: params[:id]) or return head(:not_found)

    cache_no_store
    response.headers["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data html, type: "text/html; charset=utf-8", disposition: "inline"
  end

  def exports
    jobs = Db::Scope.read(request_ctx, studies: [ study_id ]) do
      export_jobs(study_id, ->(id, name) { randomization_export_file_path(study_id, id, name) },
                  ->(id) { randomization_export_password_path(study_id, id) }, unblinded: true)
    end
    render inertia: "Randomization/Exports", props: page_props("exports").merge(
      formats: Exports::RequestAssignments::FORMATS.map { { value: _1, label: t("exports.formats.#{_1}") } },
      encodings: Exports::Settings::ENCODINGS.map { { value: _1, label: t("exports.encodings.#{_1}") } },
      jobs:, poll: jobs.any? { %w[queued recording].include?(_1[:status]) },
      urls: { create: randomization_exports_path(study_id) }
    )
  end

  def request_export
    result = Exports::RequestAssignments.call(request_ctx, study_id:, formats: params[:formats], encoding: params[:encoding])
    return redirect_failure(result, randomization_exports_path(study_id)) if result.failure?

    redirect_to randomization_exports_path(study_id), notice: t("exports.requested", number: result.value[:number])
  end

  # ダウンロード（DB が本人・期限・権限・割付群の出力かを確かめ、アクセスログと監査証跡を残してキーを返す）
  def export_file = send_export_file([ study_id ], randomization_exports_path(study_id), unblinded: true)
  def export_password = render_export_password([ study_id ], unblinded: true)

  private

  def load_design
    @designs = Db::Scope.read(request_ctx, studies: [ study_id ]) do
      @study = Study.find_by(id: study_id)
      version = DataCapture::Definition.current_version(study_id)
      Randomization::Design.all(version && DataCapture::Definition.for_version(version))
    end
    @design = params[:rand].present? ? @designs.find { _1.id == params[:rand] } : @designs.first
    head(:not_found) unless @design && @study
  end

  # 割付が 2 つ以上のときだけ、画面の URL に割付を付ける
  def rand_param = @designs.size > 1 ? { rand: @design.id } : {}

  # 非盲検の接続で読み、開いたことをアクセスログに残す（同じトランザクション。記録が書けなければ見せない）
  def unblinded_view(view, **filters)
    @logged = nil
    Db::Scope.unblinded(request_ctx, studies: [ study_id ]) do |scope|
      data = yield Randomization::UnblindedView.new(scope.connection, study_id:, design: @design)
      AccessLog.write(request_ctx, event: "unblinded_view", study_id:, filters: { view:, **filters, **rand_param }, returned: @logged) if data
      data
    end
  end

  # select: 割付を選ぶ欄を出すか（割付が 2 つ以上で、割付ごとの画面のとき。出力・検証の 1 件では出さない）
  def page_props(active, select: active != "exports")
    keys = %w[allocations lists verifications simulations] + (can?("export.blinded") ? %w[exports] : [])
    tabs = keys.map do |key|
      { key:, label: t("randomization.unblinded.tabs.#{key}"), url: send("randomization_#{key}_path", study_id, **(key == "exports" ? {} : rand_param)) }
    end
    rands = if select && @designs.size > 1
              { active: @design.id,
                items: @designs.map { |d| { id: d.id, label: d.label, url: send("randomization_#{active}_path", study_id, rand: d.id) } } }
    end
    { unblinded: true, study: { id: @study.id, oid: @study.oid }, method: @design.method_label, tabs: { active:, items: tabs, rands: } }
  end

  def list_error(result)
    code = result.details[:reason_code]
    code ? t("randomization.errors.#{code}", default: result.message) : result.message
  end
end
