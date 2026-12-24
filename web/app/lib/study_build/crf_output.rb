# frozen_string_literal: true

module StudyBuild
  # 版の画面の「出力」（DS-03 決定 11、DS-12 11 章）: CRF 見本・aCRF（CDASH）の画面の値と、CRF 仕様書（Excel）。
  #
  #   out = StudyBuild::CrfOutput.new(version, study_oid:, at: Time.current)
  #   out.sample_props(kind: "blank", lang: "ja", forms: nil)   # 見本の画面（StudyVersions/CrfSample）の値。kind: blank（CRF 見本）・cdash（aCRF）
  #   out.form_choices(kind)                                    # 窓で選べるフォーム（見本は使用終了を除く）
  #   out.spec_xlsx(review:, review_counts:, version_name:, history:)  # SDTM の列なし・EDC のレビューの結果をレビュー結果の列に・改訂履歴
  #   out.spec_xlsx(..., pdf: true) → Documents::OfficePdf.convert     # 提出用の PDF の元（仕様だけ。レビュー欄・検証結果なし）
  #
  # 2026-12-13 のユーザーの決定: CRF 見本・aCRF は入力画面と同じ部品で描く（CrfSample。PDF はその画面をサーバのヘッドレス Chromium が
  # 開いて作る）。紙の CRF の形は EDC では出さない（運用リポジトリの spec/tools/crf_render.py で作れる）。aCRF は CDASH の変数の注釈だけ
  # （SDTM の注釈の aCRF は出さない。SDTM は別のシステムで扱う）。Excel も SDTM 注釈・提出値の列を外す。
  class CrfOutput
    KINDS = %w[blank cdash].freeze
    LANGS = %w[ja en].freeze

    class Invalid < StandardError; end

    def initialize(version, study_oid:, at:)
      @version = version
      @spec = version.spec_json
      @study_oid = study_oid
      @at = at
    end

    def form_choices(kind)
      selectable(kind).map { { oid: _1["oid"], name: DataCapture::Presenter.text(_1["name"]) } }
    end

    # forms: 選んだフォームの OID（nil はすべて）。知らない種類・言語、選べないフォームがあれば Invalid。文言は選んだ言語
    def sample_props(kind:, lang:, forms: nil)
      raise Invalid, "kind" unless KINDS.include?(kind)
      raise Invalid, "lang" unless LANGS.include?(lang)

      chosen = selectable(kind)
      if forms
        raise Invalid, "forms" if forms.empty? || (forms - chosen.map { _1["oid"] }).any?

        chosen = chosen.select { forms.include?(_1["oid"]) }
      end
      I18n.with_locale(lang) { CrfSample.new(@version, kind:, at: @at).props(chosen) }
    end

    def sample_filename(kind, ext) = "#{@study_oid}_#{kind == 'cdash' ? 'aCRF-CDASH' : 'CRF見本'}_#{@version.label}.#{ext}"

    def spec_xlsx(review:, review_counts:, version_name:, history:, pdf: false)
      report = pdf ? Data.define(:errors, :warnings).new([], []) : Engine.lint.run(@spec, @version.spec_yaml) # 提出用は検証結果を出さない
      EdcSpec::CrfSpecSheet.new(@spec, report: { errors: report.errors, warnings: report.warnings }, generated_at: @at,
                                       review:, review_counts:, version_label: version_name, sdtm: false, history:, pdf:).to_xlsx
    end

    def spec_filename(ext = "xlsx") = "#{@study_oid}_CRF仕様書_#{@version.label}.#{ext}"

    private

    # 見本は使用終了のフォームを省き、aCRF は使用終了のフォームも灰色で出す
    def selectable(kind) = @spec["forms"].select { kind == "cdash" || !CrfSample.on?(_1["retired"]) }
  end
end
