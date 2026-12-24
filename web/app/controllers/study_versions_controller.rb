# frozen_string_literal: true

# 試験定義の版の一覧・詳細・書き出し（DS-03 11 章、URS-REL-001・006、URS-CRF-008）。試験の study.read。
# 版の詳細の「AI の変更とレビュー」のタブで、AI 支援要素を要素ごとに承認・差し戻しする（DS-03 8.3。2026-12-12 のユーザーの選択で、
# 別のレビューの画面をやめ、クエリの AI 下書きの画面と同じ形にした）。最新の下書きの改訂では、spec.define を持つ人が行の「編集」から
# 決定 3 の範囲を直せる（画面編集。決定 10。確かめと適用は SpecEditsController）。右上の「出力」から CRF 仕様書（Excel）と
# CRF 見本・aCRF（CDASH の変数。入力画面と同じ部品で描く画面と、その画面をサーバで PDF にしたもの）を出す（決定 11。
# 2026-12-13 のユーザーの選択。SDTM の aCRF は出さない）
#
# 施設に限った付与の人（PI・分担医師・CRC）は、版の一覧・詳細・書き出し・CRF 仕様書・aCRF を開けない（割付の方式と因子・SDV の対象を
# 施設に見せないため）。代わりに、今使っている版の概要（試験・Visit × フォームの表・Visit の許容範囲）と CRF 見本だけの画面
# （overview）を開く（DS-03 11 章。2026-12-14 のユーザーの決定「CRF・試験設定は施設権限の人は見れなくていい」「CRF 見本だけ見せる」
# 「概要は見れてよい」）
class StudyVersionsController < ApplicationController
  include StudyPage
  include SpecChangeRows

  before_action(only: %i[overview crf_sample]) { require_study_permission("study.read") }
  before_action(except: %i[overview crf_sample deploy_uat]) { require_study_wide("study.read") }
  before_action(only: :deploy_uat) { require_study_permission("release.request") }
  before_action { @nav_active = "versions" }

  def index
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      @versions = StudyVersion.where(study_id:).includes(:creator).order(created_at: :desc, id: :desc).to_a
      @unreviewed = SpecElementReviewStatus.where(study_id:, needs_review: true).group(:version_id).count
      respond_to do |format|
        format.html { render inertia: "StudyVersions/Index", props: index_props }
        format.csv do
          send_data CsvText.generate(csv_rows), type: "text/csv; charset=utf-8",
                                                filename: "#{@study.oid}_versions_#{Time.current.utc.strftime('%Y%m%dT%H%M%SZ')}.csv"
        end
      end
    end
  end

  def show
    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      version = find_version(params[:label]) or next head(:not_found)
      view = StudyBuild::SpecView.new(version.spec_json, base: version.based_on&.spec_json)
      elements = StudyBuild::ReviewList.new(version, actor_id: Current.actor.id, time: ->(at) { helpers.local_time(at) }).props
      render inertia: "StudyVersions/Show", props: {
        study: { id: @study.id, oid: @study.oid },
        version: version_props(version, elements[:counts][:unreviewed]),
        changes_title: t("study_build.version.changes", base: version.based_on&.label || "-"),
        has_base: version.based_on.present?,
        # ビューアー（DS-03 決定 7）: 人が読める表と、前の改訂との読める差分
        viewer: view.props,
        # AI の変更とレビュー（DS-03 8.3。AI 支援要素の一覧と状態・前と今の表、前の改訂での差し戻し、人が作った要素）
        elements:,
        # レビュー（要素ごとの承認・まとめての承認・差し戻し。最新の下書きの改訂で、spec.review を持つ人）
        review: review_props(version),
        # 開く要素（承認・差し戻しの後）
        open_element: params[:element].presence,
        deploy: deploy_props(version, elements[:counts][:unreviewed]),
        # 画面編集（DS-03 決定 3・10、11.1）。最新の下書きの改訂で spec.define を持つ人だけ
        edit: edit_props(version),
        # フォームのプレビュー（DS-03 11 章。FormPreviewsController。フォームの OID を後ろに付ける）
        urls: { export: export_study_version_path(study_id, version.label), versions: study_versions_path(study_id),
                preview: "#{study_version_path(study_id, version.label)}/preview",
                crf_spec: crf_spec_study_version_path(study_id, version.label), crf_sample: crf_sample_study_version_path(study_id, version.label) },
        # 出力の「CRF 見本・aCRF」の窓で選べるフォーム（見本は使用終了を除く。aCRF は使用終了も灰色で残す）
        crf_forms: StudyBuild::CrfOutput::KINDS.to_h { [ _1, StudyBuild::CrfOutput.new(version, study_oid: @study.oid, at: Time.current).form_choices(_1) ] }
      }
    end
  end

  # 今使っている版（UAT では UAT 版、本番では公開版）の概要と CRF 見本（施設に限った付与の人の「CRF・試験設定」）。
  # 施設に限らない付与の人は版の一覧へ
  def overview
    return redirect_to(study_versions_path(study_id)) if study_wide?

    within_read_scope([ study_id ]) do
      @study = Study.find(study_id)
      version = DataCapture::Definition.current_version(study_id)
      view = version && StudyBuild::SpecView.new(version.spec_json).props
      render inertia: "StudyVersions/Overview", props: {
        study: { id: @study.id, oid: @study.oid },
        version: version && { label: version.label, kind: t("study_build.kinds.#{version.kind}") },
        # 概要のタブと同じ表に要るものだけ（フォームの項目・SDV の印・チェック・コードリストは渡さない）
        viewer: view && { study: view[:study], events: view[:events], forms: view[:forms].map { _1.slice(:oid, :name, :retired) } },
        urls: { crf_sample: version && crf_sample_study_version_path(study_id, version.label) },
        crf_forms: { "blank" => version ? StudyBuild::CrfOutput.new(version, study_oid: @study.oid, at: Time.current).form_choices("blank") : [] }
      }
    end
  end

  # UAT 展開（DS-11 4 章）: この下書きから UAT 版を作り、UAT のフォームを付け替える。説明（5〜1000 文字）が要る
  def deploy_uat
    draft_id = within_read_scope([ study_id ]) { find_version(params[:label])&.then { _1.kind == "draft" ? _1.id : nil } }
    return head(:not_found) unless draft_id

    result = Release::DeployUat.call(request_ctx, study: study_id, draft: draft_id, note: params[:note])
    if result.success?
      redirect_to study_version_path(study_id, result.value.label), notice: t("release.deploy_uat.done", label: result.value.label)
    else
      redirect_to study_version_path(study_id, params[:label]), alert: result.message
    end
  end

  # spec YAML の書き出し（受け取った原文のまま）
  def export
    within_read_scope([ study_id ]) do
      study = Study.find(study_id)
      version = find_version(params[:label]) or next head(:not_found)
      send_data version.spec_yaml, type: "application/x-yaml; charset=utf-8",
                                   filename: "#{study.oid}_spec_#{version.label}.yaml"
    end
  end

  # CRF 仕様書（DS-03 決定 11）: spec_to_xlsx.py と同じシートから SDTM の 2 列を外し、EDC の AI の変更のレビューの結果を
  # 「レビュー結果」の列に入れ、表紙の次に改訂履歴（出す版までのすべての版）を足す（2026-12-13 のユーザーの選択）。検証結果は今の
  # spec の検査。out=pdf は提出用の PDF（仕様だけ。レビュー欄・検証結果なし）で、Excel をサーバの LibreOffice で PDF にする
  def crf_spec
    pdf = params[:out] == "pdf"
    data = within_read_scope([ study_id ]) do
      study = Study.find(study_id)
      version = find_version(params[:label]) or next
      out = StudyBuild::CrfOutput.new(version, study_oid: study.oid, at: output_time)
      history = StudyBuild::RevisionHistory.new(version, time: ->(at) { helpers.local_time(at) }, who: method(:creator_label)).rows
      review = pdf ? {} : StudyBuild::ReviewList.new(version, actor_id: Current.actor.id, time: ->(at) { helpers.local_time(at) }).props
      [ out.spec_xlsx(review: review[:rows]&.reject { _1[:history] }&.to_h { [ _1[:key], _1[:state] ] }, review_counts: review[:counts],
                      version_name: "#{version.label}（#{t("study_build.kinds.#{version.kind}")}）", history:, pdf:),
        out.spec_filename(pdf ? "pdf" : "xlsx") ]
    end
    return head(:not_found) unless data
    return send_data(data[0], type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", filename: data[1]) unless pdf

    send_data Documents::OfficePdf.convert(data[0]), type: "application/pdf", filename: data[1]
  rescue Documents::OfficePdf::Unavailable
    render plain: t("study_build.output.office_unavailable"), status: :service_unavailable
  rescue Documents::OfficePdf::Failed => e
    Rails.logger.error("CRF 仕様書の PDF を作れない: #{e.message}")
    render plain: t("study_build.output.pdf_failed"), status: :internal_server_error
  end

  # CRF 見本・aCRF（CDASH の注釈）（DS-03 決定 11、DS-12 11 章）。kind: blank / cdash、lang: ja / en、out: html / pdf、
  # forms[]: 選んだフォーム（省けばすべて）。2026-12-13 のユーザーの決定で、入力画面と同じ部品で描く画面（StudyVersions/CrfSample。
  # 新しいタブで開く）にした。PDF は、同じ画面の HTML をサーバのヘッドレス Chromium（Documents::Pdf）が描いて作る（DB の読み取りの外で）。
  # 画面の文言も選んだ言語にする（この要求の間だけ）
  def crf_sample
    job = within_read_scope([ study_id ]) do
      study = Study.find(study_id)
      version = find_version(params[:label]) or next head(:not_found)
      kind = params[:kind].to_s
      # 施設に限った付与の人は、今使っている版の CRF 見本（blank）だけ
      next head(:forbidden) unless study_wide? || (kind == "blank" && version.id == DataCapture::Definition.current_version(study_id)&.id)

      out = StudyBuild::CrfOutput.new(version, study_oid: study.oid, at: output_time)
      props = out.sample_props(kind:, lang: params[:lang].to_s, forms: params[:forms].presence && Array(params[:forms]).map(&:to_s))
      I18n.locale = params[:lang].to_s
      next render(inertia: "StudyVersions/CrfSample", props:) unless params[:out] == "pdf"

      [ inertia_document("StudyVersions/CrfSample", props), out.sample_filename(kind, "pdf") ]
    end
    return if performed?

    pdf = Documents::Pdf.render(job[0], assets: inertia_assets, ready: "[data-crf-ready]")
    send_data pdf, type: "application/pdf", filename: job[1]
  rescue StudyBuild::CrfOutput::Invalid
    render plain: t("study_build.output.invalid"), status: :unprocessable_content
  rescue Documents::Pdf::Unavailable
    render plain: t("study_build.output.pdf_unavailable"), status: :service_unavailable
  rescue Documents::Pdf::Failed => e
    Rails.logger.error("CRF 見本の PDF を作れない: #{e.message}")
    render plain: t("study_build.output.pdf_failed"), status: :internal_server_error
  end

  private

  # 出力日時（利用者のタイムゾーン）
  def output_time = Time.current.in_time_zone(Current.actor.time_zone.presence || "Asia/Tokyo")

  # Inertia の画面の最初の HTML（ブラウザが最初に受け取るものと同じ。共有の値を含む）を文字列で作る。PDF にするため
  def inertia_document(component, props)
    page = nil
    capture = ->(*args, **opts) { page = (opts.presence || args.first).dig(:locals, :page) }
    InertiaRails::Renderer.new(component, self, request, response, capture, props:).render
    render_to_string(template: "inertia", layout: "inertia", locals: { page: }, formats: :html)
  end

  # 画面の HTML が読むスクリプトと CSS（URL のパス → ビルドしたファイル）。PDF のブラウザに渡す
  def inertia_assets
    %w[inertia.js inertia.css].to_h do |name|
      asset = Rails.application.assets.load_path.find(name) or raise Documents::Pdf::Failed, "#{name} がありません（npm run build）"
      [ helpers.asset_path(name), asset.path.to_s ]
    end
  end

  def index_props
    { study: { id: @study.id, oid: @study.oid },
      versions: @versions.map do |v|
        { id: v.id, label: v.label, url: study_version_path(study_id, v.label), kind: t("study_build.kinds.#{v.kind}"),
          created_at: helpers.local_time(v.created_at), created_by: creator_label(v.creator),
          channel: t("study_build.channels.#{v.channel}"), change_reason: v.change_reason, unreviewed: @unreviewed[v.id] || 0 }
      end,
      urls: { csv: study_versions_path(study_id, format: :csv) } }
  end

  def version_props(version, unreviewed)
    { label: version.label, kind: t("study_build.kinds.#{version.kind}"), created_at: helpers.local_time(version.created_at),
      created_by: creator_label(version.creator), channel: t("study_build.channels.#{version.channel}"),
      change_reason: version.change_reason, source_documents: version.source_documents.join(" / "),
      based_on: version.based_on&.label || "-", json_sha256: version.json_sha256_hex,
      warnings: shown_warnings(version, unreviewed) }
  end

  # 適用時の警告（下書きの改訂を作ったときの写し。UAT 版・公開版はもとの下書きの警告を引き継ぐ）。情報（EC テストの「OK」など）は出さない。
  # AI 生成要素のレビューの警告（位置 origin）は、写しでなく今のレビューの状態で決め、未レビューの AI 支援要素が残る下書きだけに出す
  # （UAT 版・公開版は展開できた時点でレビューが済んでいる。DS-03 決定 14。2026-12-12 のユーザーの選択）
  def shown_warnings(version, unreviewed)
    hide_ai = version.kind != "draft" || unreviewed.to_i.zero?
    version.warnings.reject { _1["severity"] == "info" || (hide_ai && _1["path"] == "origin") }
                    .map { { path: _1["path"], message: _1["message"] } }
  end

  # UAT 展開の欄（下書きで、本番でなく、release.request を持つとき）。未レビューの AI 支援要素があれば展開できない（DS-03 決定 14）
  def deploy_props(version, unreviewed)
    return nil unless version.kind == "draft" && Mcp::Settings.env != "production" && can?("release.request")

    latest_uat = StudyVersion.where(study_id:, kind: "uat").order(seq: :desc).first
    { hint: t("release.deploy_uat.hint", latest: latest_uat&.label || t("release.deploy_uat.none")),
      submit: t("release.deploy_uat.submit", label: version.label), url: deploy_uat_study_version_path(study_id, version.label),
      blocked: (t("release.deploy_uat.unreviewed", count: unreviewed) if unreviewed.positive?) }
  end

  # 画面編集の欄の今の値と送り先。「編集中」はその PC のブラウザに、利用者と試験ごとに残す（storage_key。改訂の番号も持つ）。
  # applied_from: 直前に適用した画面編集の基準の改訂（画面がブラウザの「編集中」を消す）
  def edit_props(version)
    return nil unless version.kind == "draft" && can?("spec.define") && StudyVersion.latest_draft(study_id)&.id == version.id

    { revision: version.seq, storage_key: "edc.spec_edits.#{Current.actor.id}.#{study_id}",
      values: StudyBuild::SpecEdits.new(version.spec_json).values, applied_from: flash[:spec_edit_applied],
      urls: { plan: plan_spec_edit_path(study_id, version.label), apply: spec_edit_path(study_id, version.label) } }
  end

  # 下書きの改訂だけ。レビューの操作は最新の改訂で行う（古い改訂では、最新の改訂へのリンクを出す）
  def review_props(version)
    return nil unless version.kind == "draft"

    latest = StudyVersion.latest_draft(study_id)
    { can_review: can?("spec.review"), latest: latest&.id == version.id, latest_label: latest&.label,
      latest_url: latest && study_version_path(study_id, latest.label, anchor: "elements"),
      urls: { approve: spec_review_path(study_id, version.label), reject: reject_spec_review_path(study_id, version.label) } }
  end

  def csv_rows
    header = %w[version kind created_at_utc created_by channel origin change_reason source_documents json_sha256 unreviewed]
    rows = @versions.map do |v|
      [ v.label, v.kind, v.created_at.utc.iso8601, v.creator&.login, v.channel, v.origin, v.change_reason,
        v.source_documents.join(" / "), v.json_sha256_hex, @unreviewed[v.id] || 0 ]
    end
    [ header ] + rows
  end
end
