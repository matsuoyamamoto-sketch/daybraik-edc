# frozen_string_literal: true

module Exports
  # 記録の表の PDF（DS-12 4.7。15-6）: A4 横、1 行 = 1 記録、人が読む列（機械のための列は CSV だけ。2026-12-16 のユーザーの決定）。
  # 1 ページ目の上に条件（試験・出力番号・抽出時点・出力者・絞り込み・施設・行数）を載せ、各ページの上に試験・出力番号・種類、
  # 下にページ番号（n / N）。HTML は ERB（app/views/exports/table_pdf.html.erb。値はすべてエスケープ）で作り、Documents::Pdf で PDF にする
  #
  #   TablePdf.html(table:, kind:, lang:, job:, requester:, tz:, count:)  # => HTML
  module TablePdf
    module_function

    def html(table:, kind:, lang:, job:, requester:, tz:, count:)
      options = job["options"].is_a?(String) ? JSON.parse(job["options"]) : (job["options"] || {})
      sites = job["sites"].is_a?(String) ? JSON.parse(job["sites"]) : job["sites"]
      I18n.with_locale(lang) do
        ActionController::Base.render(template: "exports/table_pdf", layout: false,
                                      locals: { table:, kind:, job:, options:, sites:, requester:, count:, conditions: conditions(kind, options, sites),
                                                fmt: RecordPdf::Format.new(tz), css: RecordPdf.method(:css_string) })
      end
    end

    # 表紙の条件の行（[見出し, 値]）。絞り込みは監査証跡の画面と同じ言葉。kri: KRI（15-7）の基準日と猶予日数（manifest の kri）
    def conditions(kind, options, sites, kri: nil)
      rows = []
      rows << [ I18n.t("exports.record.sites"), sites.present? ? sites.join(", ") : I18n.t("exports.sites_all") ] if Request::KINDS.dig(kind, :sites)
      Array(Request::KINDS.dig(kind, :filters)).each do |key|
        next if options[key].blank?

        rows << [ I18n.t("exports.filters.#{key}"), options[key] ]
      end
      rows << [ I18n.t("exports.table.filters"), I18n.t("exports.table.no_filters") ] if Request::KINDS.dig(kind, :filters) && rows.empty?
      rows << [ I18n.t("exports.record.kri_basis"), I18n.t("exports.record.kri_basis_value", date: kri["ref_date"], days: kri["grace_days"]) ] if kri
      rows
    end
  end
end
