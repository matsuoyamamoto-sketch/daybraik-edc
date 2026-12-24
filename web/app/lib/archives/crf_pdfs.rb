# frozen_string_literal: true

require "fileutils"

module Archives
  # アーカイブの crf/（DS-13 7.2）: 入力に使う版の CRF 見本（crf_blank.pdf）と aCRF（acrf.pdf。CDASH の注釈）。版の詳細の「出力」と同じ画面
  # （StudyVersions/CrfSample）をヘッドレス Chromium で PDF にする。ラベルは日本語だけ（2026-12-18 のユーザーの選択）。
  # 画面の値は作成のトランザクションの中で読み（collect）、PDF はコミットの後に描く（render）
  class CrfPdfs
    FILES = { "blank" => "crf_blank.pdf", "cdash" => "acrf.pdf" }.freeze
    LANG = "ja"

    def initialize(version_id:, study_oid:, at:)
      @version_id = version_id
      @study_oid = study_oid
      @at = at
    end

    def collect
      version = StudyVersion.find(@version_id)
      out = StudyBuild::CrfOutput.new(version, study_oid: @study_oid, at: @at)
      @props = FILES.keys.to_h { [ _1, out.sample_props(kind: _1, lang: LANG) ] }
      self
    end

    def render(dir)
      dir = Pathname(dir)
      FileUtils.mkdir_p(dir)
      htmls = FILES.keys.map { Documents::InertiaDocument.html("StudyVersions/CrfSample", @props.fetch(_1), lang: LANG) }
      names = FILES.values.each
      Documents::Pdf.render_each(htmls, assets: Documents::InertiaDocument.assets, ready: "[data-crf-ready]") do |pdf|
        File.binwrite(dir.join(names.next), pdf)
      end
    end
  end
end
