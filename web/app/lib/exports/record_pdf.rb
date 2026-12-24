# frozen_string_literal: true

module Exports
  # 出力の記録（DS-12 4.8。2026-12-14 のユーザーの決定）: manifest.json を人が読める形にした PDF。
  # - manifest.json を書いた後に作るので、manifest のファイルの一覧には入らない。代わりに manifest.json の SHA-256 と確かめ方を載せて結び付ける。
  # - 置き場所は zip の中と、置き場所（自分の依頼の一覧からダウンロードできる）の両方。言語は依頼のラベルの言語。受け渡しの記入欄は付けない。
  # - 中身は manifest のすべて（概要・条件・ファイルごとの行数とバイト数と SHA-256・警告の意味と件数・値を空にした項目・カットオフの件数）。
  # - HTML は ERB（app/views/exports/record_pdf.html.erb。値はすべてエスケープ）で作り、Documents::Pdf（ヘッドレス Chromium）で PDF にする。
  #
  #   RecordPdf.file_name("ja")                                    # => "EXPORT_RECORD_ja.pdf"
  #   RecordPdf.render(manifest:, manifest_sha256:, lang:, spec:)  # => PDF のバイト列（ブラウザがなければ Documents::Pdf::Unavailable）
  module RecordPdf
    module_function

    def file_name(lang) = "EXPORT_RECORD_#{locale(lang)}.pdf"

    def render(**) = Documents::Pdf.render(html(**))

    def html(manifest:, manifest_sha256:, lang:, spec:)
      I18n.with_locale(locale(lang)) do
        ActionController::Base.render(template: "exports/record_pdf", layout: false,
                                      locals: { m: manifest, manifest_sha256:, labels: item_labels(spec, locale(lang)),
                                                fmt: Format.new(manifest["time_zone"]), css: method(:css_string) })
      end
    end

    def locale(lang) = lang.to_s == "en" ? :en : :ja

    # CSS の文字列（@page の上の欄の content）に入れる文字: 英数字・空白・日本語の字のほかは \16進 にする（<style> の中は HTML のエスケープが効かない）
    def css_string(text)
      text.to_s.gsub(/[^\p{Alnum}\p{Han}\p{Hiragana}\p{Katakana} ・\/_.-]/) { format("\\%X ", _1.ord) }.html_safe # rubocop:disable Rails/OutputSafety
    end

    # 値を空にした項目（FORM.ITEM）のラベル
    def item_labels(spec, lang)
      Array(spec["forms"]).each_with_object({}) do |f, out|
        Array(f["item_groups"]).each do |g|
          Array(g["items"]).each do |i|
            ja, en = i.dig("label", "ja"), i.dig("label", "en")
            out["#{f['oid']}.#{i['oid']}"] = Localized.label(ja, en, lang)
          end
        end
      end
    end

    # 記録の日時の表示: 出力者のタイムゾーンの日時と UTC を並べる
    class Format
      def initialize(tz)
        @tz = tz.presence || "Asia/Tokyo"
      end

      attr_reader :tz

      def time(iso)
        return "" if iso.blank?

        t = Time.iso8601(iso)
        I18n.t("exports.record.time_with_utc", local: t.in_time_zone(@tz).strftime("%Y-%m-%d %H:%M:%S"), tz: @tz, utc: iso) # UTC は manifest のとおり
      end
    end
  end
end
