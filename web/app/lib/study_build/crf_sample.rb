# frozen_string_literal: true

module StudyBuild
  # CRF 見本・aCRF（CDASH）の画面（StudyVersions/CrfSample）の値（DS-03 決定 11。2026-12-13 のユーザーの選択）。
  # 入力画面と同じフォームの定義（DataCapture::Presenter.form_definition）に、見本の注記と、表紙・Visit × フォーム表を足す。
  # 文言は I18n.locale（CrfOutput#sample_props が選んだ言語にする）
  #
  # - 表示条件のある項目も出し、条件を読める式で添える。自動計算の項目には計算の式を添える（読める形は SpecView#expression）
  # - aCRF（kind: cdash）は、項目に CDASH の変数（spec の cdash、なければ項目の OID）、選択肢に入力されるコード、項目グループに
  #   値が出るデータセット（EDC の出力の名前。DS-12 6.1）を添え、使用終了の要素（フォーム・項目・選択肢・Visit）も灰色と注記で残す。
  #   見本（blank）は使用終了の要素を省く。spec の domains（SDTM のドメイン）は出さない（2026-12-13 のユーザーの指示。SDTM は EDC の外）
  class CrfSample
    # ページの左下のロゴ（2026-12-13 のユーザーの決定。いつも入れる）。元は logo/make_web_assets.py が作る印刷用の小さな画像
    LOGO = Rails.root.join("public/brand/daybraik-logo-print.png")
    LOGO_HEIGHT_MM = 5.5

    def self.on?(v) = !(v.nil? || v == false || v == "" || v == [] || v == {})

    # ロゴを高さ 5.5mm の SVG に包んだ data URI（ページの下の欄の content: url() は画像の大きさを変えられないため、大きさは SVG で決める）
    def self.footer_logo
      @footer_logo ||= begin
        png = File.binread(LOGO)
        w, h = png.byteslice(16, 8).unpack("NN") # PNG の IHDR
        svg = %(<svg xmlns="http://www.w3.org/2000/svg" width="#{(LOGO_HEIGHT_MM * w / h).round(2)}mm" height="#{LOGO_HEIGHT_MM}mm" ) +
              %(viewBox="0 0 #{w} #{h}"><image href="data:image/png;base64,#{Base64.strict_encode64(png)}" width="#{w}" height="#{h}"/></svg>)
        "data:image/svg+xml;base64,#{Base64.strict_encode64(svg)}".freeze
      end
    end

    def initialize(version, kind:, at:)
      @version = version
      @spec = version.spec_json
      @kind = kind
      @cdash = kind == "cdash"
      @at = at
      @defn = DataCapture::Definition.for_version(version)
      @view = SpecView.new(@spec, lang: I18n.locale.to_s)
      @datasets = @cdash ? EdcSpec::Util.export_datasets(@spec).each_with_object({}) { |(name, fo, gs), h| gs.each { h["#{fo}.#{_1}"] = name } } : {}
    end

    def props(forms)
      study = @spec["study"] || {}
      title = t("titles.#{@kind}")
      { kind: @kind, title:, study_name: text(study["name"]), cover: cover_rows(study),
        footer: { left: "#{study['oid']} | #{t('cover.protocol')} #{protocol_name(study)}", right: title, logo: self.class.footer_logo },
        soa: soa(forms), forms: forms.map { form_props(_1) } }
    end

    private

    def t(key, **) = I18n.t("study_build.crf_sample.#{key}", **)
    def text(v) = DataCapture::Presenter.text(v)
    def on?(v) = self.class.on?(v)
    def shown?(x) = @cdash || !on?(x["retired"])

    def protocol_name(study)
      p = study["protocol"] || {}
      "#{p['number']} v#{Ecdsl.py_str(p['version'])}"
    end

    def cover_rows(study)
      date = study.dig("protocol", "date")
      [ [ t("cover.protocol"), "#{protocol_name(study)}#{" (#{date})" if on?(date)}" ], [ "Study OID", study["oid"].to_s ],
        [ t("cover.spec_version"), @spec["spec_version"].to_s ], [ t("cover.edc_version"), @version.label ],
        [ t("cover.generated"), @at.strftime("%Y-%m-%d %H:%M") ] ].map { |label, value| { label:, value: } }
    end

    # ------------------------------------------------------------ Visit
    def event_refs(e) = Array(e["forms"]).map { |x| x.is_a?(Hash) ? [ x["form"], x["retired"] ] : [ x, nil ] }

    def events = @events ||= Array(@spec["events"]).select { shown?(_1) }

    # この Visit でのフォームの印: "on"・"retired"（aCRF だけ）・nil（使わない）
    def mark(event, form_oid)
      ref = event_refs(event).find { _1[0] == form_oid } or return nil
      return "on" unless on?(ref[1]) || on?(event["retired"])

      @cdash ? "retired" : nil
    end

    def soa(forms)
      evs = events.select { |e| forms.any? { mark(e, _1["oid"]) } }
      { visits: evs.map { { oid: _1["oid"], name: text(_1["name"]), retired: on?(_1["retired"]) } },
        rows: forms.map { |f| { oid: f["oid"], name: text(f["name"]), retired: on?(f["retired"]), cells: evs.map { mark(_1, f["oid"]) } } } }
    end

    # ------------------------------------------------------------ フォーム
    def form_props(form)
      oid = form["oid"]
      definition = DataCapture::Presenter.form_definition(@defn, oid)
      groups = definition[:groups].filter_map do |g|
        items = g[:items].select { @cdash || !_1[:retired] }
        next if items.empty? # 項目がすべて使用終了のグループ（見本）は出さない

        g.merge(items: items.map { |it| @cdash || it[:choices].nil? ? it : it.merge(choices: it[:choices].reject { on?(_1[:retired]) }) })
      end
      { definition: definition.merge(groups:),
        visits: events.filter_map { |e| (m = mark(e, oid)) && { name: text(e["name"]), retired: m == "retired" } },
        datasets: groups.to_h { [ _1[:oid], @datasets["#{oid}.#{_1[:oid]}"] ] }.compact, retired: @cdash && on?(form["retired"]) ? retired_note(form["retired"]) : nil,
        notes: groups.flat_map { _1[:items] }.to_h { [ _1[:oid], item_notes(oid, _1) ] } }
    end

    def item_notes(form_oid, it)
      spec = @defn.item(form_oid, it[:oid]).spec
      { cdash: (@cdash ? spec["cdash"].presence || it[:oid] : nil),
        show_if: readable(it[:show_if], form_oid), derivation: readable(it[:derivation], form_oid),
        retired: @cdash && on?(spec["retired"]) ? retired_note(spec["retired"]) : nil }.compact
    end

    def readable(src, form_oid) = src.present? ? (@view.expression(src, form: form_oid) || src) : nil

    # 使用終了の注記（プロトコルの版・後継・理由）
    def retired_note(ret)
      return t("retired.head") unless ret.is_a?(Hash)

      parts = []
      parts << t("retired.from", version: Ecdsl.py_str(ret["protocol_version"])) if on?(ret["protocol_version"])
      parts << t("retired.replaced_by", oid: ret["replaced_by"]) if on?(ret["replaced_by"])
      parts << text(ret["reason"]) if on?(ret["reason"])
      parts.empty? ? t("retired.head") : t("retired.wrap", head: t("retired.head"), parts: parts.join(t("retired.sep")))
    end
  end
end
