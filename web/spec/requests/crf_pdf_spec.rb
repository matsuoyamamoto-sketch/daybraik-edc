# frozen_string_literal: true

require "rails_helper"

# OQ-SB-04（DS-14 4.4。段階 21 の 21-3。2026-12-20 のユーザーの決定）: 架空の試験 EX-001 の spec（studies/EX-001/EX-001_spec.yaml）を
# UAT に展開した版 u1 から、CRF 見本（1 フォームと一式）と aCRF（CDASH の注釈。一式）を、日本語と英語の PDF で出す（6 つ）。
#
# PDF は、入力画面と同じ部品で描く React の画面（StudyVersions/CrfSample）をサーバのヘッドレス Chromium が開いて印刷して作る
# （Documents::Pdf）。サーバの HTML は画面の値を持つだけの殻のため、本物の Chromium で PDF を作らせ、印刷の直前に描き終えた画面
# （Chromium の DOM。PDF と同じ中身）を取り出して、spec の値と突き合わせる:
#   - 表紙: 文書名・試験名・プロトコルの番号と版と日付・試験 ID（Study OID）・spec の版・EDC の版・出力日時（URS-CRF-013）
#   - ページの下の欄（印刷の CSS）: 試験 ID・プロトコルの版・文書名・ページ番号
#   - Visit × フォームの表、選んだフォームだけ（1 フォーム・一式。URS-CRF-012）、フォームの名前・説明・使う Visit
#   - すべての項目: ラベル・単位・ヘルプ・選択肢・表示条件と自動計算の読める式・繰り返し
#   - aCRF: すべての項目に CDASH の変数（spec の cdash、なければ項目の OID）、選択肢に入力されるコード、値が出るデータセット。
#     SDTM の変数・ドメインは出さない（SDTM は EDC の外。URS-CRF-011）。見本には注釈を出さない
#   - 英語版は spec の英語と英語の文言だけで描く（日本語の文字・区切りがない）
# 取り出す DOM は印刷で隠す部分（ログの行のしぼり込みの帯など）も含むため、見える文字の確かめは PDF より広い
# 画面から出す通しは Playwright spec/e2e/oq_sb04.spec.ts
RSpec.describe "CRF 見本・aCRF の日本語・英語の PDF（OQ-SB-04）", type: :request, urs: %w[URS-CRF-011 URS-CRF-012 URS-CRF-013] do
  let(:yaml) { Rails.root.join("../studies/EX-001/EX-001_spec.yaml").read }
  let!(:study) { create_study!(oid: "EX-001") }
  let(:dm) { builder!(study, permissions: %w[study.read spec.define release.request]) }
  let(:spec) { read_scope(study) { StudyVersion.where(study_id: study.id, kind: "uat").sole.spec_json } }
  let(:all_forms) { spec["forms"].pluck("oid") }

  before do
    https!
    deploy_uat!(dm, study, apply_spec!(web_ctx(dm), study, yaml, reason: "プロトコル EX-001 第 1.0 版からの作成（OQ-SB-04）"))
    enroll_totp!(dm)
    cookies[Identity::Settings.session_cookie] = start_session!(dm)
  end

  # PDF を出し、[PDF, 印刷の直前の DOM, 依頼の前後の時刻] を返す
  def render_pdf(kind:, lang:, forms: nil)
    doms = []
    allow_any_instance_of(Ferrum::Page).to receive(:pdf).and_wrap_original do |m, *args, **kw| # rubocop:disable RSpec/AnyInstance
      doms << m.receiver.evaluate("document.documentElement.outerHTML")
      m.call(*args, **kw)
    end
    from = Time.current
    get crf_sample_study_version_path(study.id, "u1", kind:, lang:, out: "pdf", forms:)
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/pdf")
    expect(response.body).to start_with("%PDF-")
    name = "EX-001_#{kind == 'cdash' ? 'aCRF-CDASH' : 'CRF見本'}_u1.pdf"
    expect(response.headers["Content-Disposition"]).to start_with("attachment").and include("filename*=UTF-8''#{ERB::Util.url_encode(name)}")
    expect(doms.size).to eq(1)
    [ response.body, doms.first, from..Time.current ]
  end

  # ---- spec の値（文言は選んだ言語。文言の表がない値は I18n が例外にする）
  def tx(value, lang) = value.is_a?(Hash) ? Localized.text(value, lang) : value&.to_s
  def lt(key, lang, **) = I18n.t("study_build.crf_sample.#{key}", locale: lang, raise: true, **)
  def event_forms(event) = Array(event["forms"]).map { _1.is_a?(Hash) ? _1["form"] : _1 }
  def codelist(oid) = spec["codelists"].find { _1["oid"] == oid }
  def squish(node) = node.text.gsub(/\s+/, " ").strip

  # 見える文字（スクリプト・CSS を除く）
  def visible_text(doc)
    body = doc.at_css("body").dup
    body.css("script, style").each(&:remove)
    squish(body)
  end

  # 1 つの PDF の中身を spec と突き合わせる
  def check(kind:, lang:, forms:, pdf:, dom:, during:)
    doc = Nokogiri::HTML5(dom)
    cdash = kind == "cdash"
    chosen = forms || all_forms
    title = lt("titles.#{kind}", lang)
    protocol = spec.dig("study", "protocol")
    protocol_name = "#{protocol['number']} v#{protocol['version']}"
    expect(doc.at_css("html")["data-crf-ready"]).to eq("1")
    expect(doc.at_css("title").text).to eq("#{title} | DaybrAIk") # PDF の文書の題名

    # 表紙（URS-CRF-013）
    cover = doc.at_css('[data-testid="crf-cover"]')
    expect(squish(cover.at_css("h1"))).to eq(title)
    expect(squish(cover.at_css("h3"))).to eq(tx(spec.dig("study", "name"), lang))
    rows = cover.css('[data-testid="crf-cover-table"] tr').map { |tr| tr.css("td").map { squish(_1) } }
    expect(rows[0..3]).to eq([ [ lt("cover.protocol", lang), "#{protocol_name} (#{protocol['date']})" ], [ "Study OID", "EX-001" ],
                               [ lt("cover.spec_version", lang), spec["spec_version"] ], [ lt("cover.edc_version", lang), "u1" ] ])
    expect(rows[4][0]).to eq(lt("cover.generated", lang))
    generated = Time.find_zone(dm.time_zone.presence || "Asia/Tokyo").strptime(rows[4][1], "%Y-%m-%d %H:%M")
    expect(generated).to be_between(during.begin.beginning_of_minute, during.end)

    # ページの下の欄（印刷の CSS の @page。すべてのページ）: 左に試験 ID とプロトコルの版、中央にページ番号、右に文書名
    css = doc.css("style").map(&:text).join
    expect(css).to include("@bottom-left { content: url(", %("\\2003" "EX-001 | #{lt('cover.protocol', lang)} #{protocol_name}";),
                           %(@bottom-center { content: counter(page) " / " counter(pages);), %(@bottom-right { content: "#{title}";))

    # Visit × フォームの表: 選んだフォームを使う Visit だけ
    visits = spec["events"].select { |e| (event_forms(e) & chosen).any? }
    soa = doc.at_css('[data-testid="crf-soa"]')
    expect(soa.css("thead th").map { squish(_1) }).to eq([ lt("form", lang), *visits.map { tx(_1["name"], lang) } ])
    expect(soa.css("tbody tr").map { |tr| tr.css("td").map { squish(_1) } }).to eq(
      chosen.map do |oid|
        [ "#{tx(spec['forms'].find { _1['oid'] == oid }['name'], lang)} (#{oid})", *visits.map { event_forms(_1).include?(oid) ? "●" : "" } ]
      end
    )

    # フォーム（選んだものだけ、spec の順）
    expect(doc.css('section[data-testid^="crf-form-"]').map { _1["data-testid"].delete_prefix("crf-form-") }).to eq(chosen)
    view = StudyBuild::SpecView.new(spec, lang:)
    datasets = EdcSpec::Util.export_datasets(spec)
    chosen.each do |form_oid|
      f = spec["forms"].find { _1["oid"] == form_oid }
      sec = doc.at_css(%([data-testid="crf-form-#{form_oid}"]))
      expect(squish(sec.at_css("h3"))).to eq(tx(f["name"], lang))
      used = spec["events"].select { event_forms(_1).include?(form_oid) }.map { tx(_1["name"], lang) }
      expect(squish(sec)).to include(lt("visits", lang, list: used.join(lt("visits_sep", lang)))) if used.any?
      expect(squish(sec)).to include(tx(f["instructions"], lang).gsub(/\s+/, " ").strip) if f["instructions"]

      f["item_groups"].each do |g|
        group = sec.at_css(%([data-testid="crf-group-#{form_oid}.#{g['oid']}"]))
        expect(group).to be_present, "#{form_oid}.#{g['oid']}"
        expect(squish(group)).to include(lt("repeating", lang)) if g["repeating"]
        g["items"].each { check_item(sec, form_oid, _1, lang:, cdash:, view:) }
      end

      # aCRF は値が出るデータセット（DS-12 6.1）を、フォーム OID のものは右上、ほかはグループの見出しの右に
      datasets.select { _1[1] == form_oid }.each do |name, _, groups|
        ids = name == form_oid ? [ "crf-dataset-#{form_oid}" ] : groups.map { "crf-dataset-#{form_oid}.#{_1}" }
        ids.each { expect(sec.at_css(%([data-testid="#{_1}"]))&.text).to eq(cdash ? name : nil), _1 }
      end
    end

    text = visible_text(doc)
    if cdash
      # SDTM の変数・ドメインは出さない（CDASH の変数・項目 OID・データセット・コードと同じ名前のものは除いて確かめる）
      shown = spec["forms"].flat_map { |f| f["item_groups"].flat_map { |g| g["items"].flat_map { [ _1["oid"], _1["cdash"] ] } } }
      shown += datasets.map(&:first) + spec["codelists"].flat_map { |cl| cl["items"].pluck("code") }
      sdtm = spec["forms"].flat_map { |f| f["item_groups"].flat_map { |g| g["items"].flat_map { Array(_1["sdtm"]).pluck("variable") } } }
      expect(sdtm.uniq - shown.compact).not_to be_empty # 確かめる意味がある（AESTDTC など）
      (sdtm.uniq - shown.compact).each { expect(text).not_to match(/\b#{_1}\b/) }
      expect(text).not_to include("SDTM")
    else
      expect(doc.css(".crf-ann")).to be_empty # 見本は注釈を出さない
    end
    # 英語版に日本語の文字・区切り（・｜）がない（2026-12-20 の試行で、使う Visit の区切りとログの行の要約の区切りを英語にした）
    expect(text).not_to match(/[\p{Han}\p{Hiragana}\p{Katakana}・｜]/) if lang == "en"

    # PDF: 表紙・表の後、フォームごとに改ページ
    expect(pdf.b.scan(%r{/Type\s*/Page\b}).size).to be >= 2 + chosen.size
    text
  end

  def check_item(sec, form_oid, it, lang:, cdash:, view:)
    key = "#{form_oid}.#{it['oid']}"
    node = sec.at_css(%([data-testid="crf-item-#{key}"]))
    expect(node).to be_present, key
    s = squish(node)
    expect(s).to include(tx(it["label"], lang) || it["oid"])
    expect(s).to include(tx(it["unit"], lang)) if it["unit"]
    expect(s).to include(tx(it["help"], lang)) if it["help"]
    if it["codelist"]
      choices = codelist(it["codelist"])["items"]
      choices = choices.first(1) if it["control"] == "checkbox" # チェックは 1 番目の選択肢（spec の解説書）
      choices.each do |c|
        label = tx(c["decode"], lang) || c["code"]
        expect(s).to include(cdash ? "#{label} (#{c['code']})" : label), "#{key} #{c['code']}"
      end
    end
    expect(s).to include(lt("show_if", lang, text: view.expression(it["show_if"], form: form_oid))) if it["show_if"]
    expect(s).to include(lt("derivation", lang, text: view.expression(it["derivation"], form: form_oid))) if it["derivation"]
    ann = node.at_css(%([data-testid="crf-ann-#{key}"]))
    expect(ann&.text).to eq(cdash ? (it["cdash"].presence || it["oid"]) : nil), key
  end

  it "CRF 見本: 1 フォーム（有害事象）と一式を、日本語と英語の PDF で出す（表紙・下の欄・Visit × フォームの表・すべての項目）" do
    [ [ "ja", %w[AE] ], [ "en", %w[AE] ], [ "ja", nil ], [ "en", nil ] ].each do |lang, forms|
      pdf, dom, during = render_pdf(kind: "blank", lang:, forms:)
      text = check(kind: "blank", lang:, forms:, pdf:, dom:, during:)
      expect(text).to include(lang == "ja" ? "有害事象名" : "Adverse Event Term")
    end
  end

  it "aCRF（CDASH）: 一式を日本語と英語の PDF で出す。すべての項目に CDASH の変数、選択肢にコード、データセット。SDTM は出さない" do
    %w[ja en].each do |lang|
      pdf, dom, during = render_pdf(kind: "cdash", lang:)
      text = check(kind: "cdash", lang:, forms: nil, pdf:, dom:, during:)
      expect(text).to include(lang == "ja" ? "はい (Y)" : "Yes (Y)")
    end
  end
end
