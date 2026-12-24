# frozen_string_literal: true

require "rails_helper"

# OQ-SB-03（DS-14 4.4。段階 21 の 21-2。2026-12-20 のユーザーの決定）: 架空の試験 EX-001 の spec（studies/EX-001/EX-001_spec.yaml。
# 架空のプロトコルから crf-spec スキルで作った、AI 生成の印つきの spec）を画面と同じ経路で取り込み（plan → 適用）、データマネジメント責任者が
# レビューして UAT に展開し、
#   - 版の詳細の画面（ビューアー）の値を、日本語（DM）と英語（英語の利用者）の両方で spec の全要素と 1 つずつ突き合わせる（違いが 0）
#   - UAT の版が持つ正規化した spec は、取り込んだ YAML を正規化したものと同じ（SDTM の属性も残る）
#   - spec_get は下書き・UAT の版とも、取り込んだ YAML を文字まで同じに返す（SHA-256 も同じ）
#   - SDTM の属性は spec に保持して spec_get で返し、画面には出さない（SDTM は EDC の外。2026-12-13 のユーザーの決定）
#   - CDASH の名前（cdash）も spec に保持して spec_get で返す。ビューアーには出さない（標準の名前の項目は OID が cdash と同じで、
#     ID の繰り返しになるため。2026-12-20 のユーザーの選択）。aCRF の注釈は OQ-SB-04
# 画面で取り込んで展開する通しと、分類ごとの代表の表示は Playwright spec/e2e/oq_sb03.spec.ts
RSpec.describe "EX-001 の spec の取り込みと spec どおりの表示（OQ-SB-03）", type: :request,
               urs: %w[URS-CRF-001 URS-CRF-004 URS-CRF-005 URS-CRF-006 URS-CRF-007 URS-CRF-009 URS-REG-003] do
  let(:yaml) { Rails.root.join("../studies/EX-001/EX-001_spec.yaml").read }
  let(:spec) { EdcSpec::Loader.load(yaml).first }
  let!(:study) { create_study!(oid: "EX-001") }
  let(:dm) { builder!(study, permissions: %w[study.read spec.define release.request]) }
  let(:lead) { reviewer!(study) }
  let(:english) { create_user!(locale: "en").tap { grant!(_1, create_role!(study, code: "MONITOR", permissions: %w[study.read])) } }

  before { https! }

  def sign_in(user)
    @enrolled ||= Set.new
    enroll_totp!(user) if @enrolled.add?(user.id)
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def version(kind) = read_scope(study) { StudyVersion.where(study_id: study.id, kind:).order(:seq).last }

  # 画面と同じ: DM が取り込み（plan → 適用）、データマネジメント責任者が AI 生成の要素をまとめてレビューし、DM が UAT に展開する
  def import_review_deploy!
    sign_in(dm)
    post plan_spec_import_path(study.id), params: { spec_yaml: yaml, change_reason: "プロトコル EX-001 第 1.0 版からの作成（OQ-SB-03）",
                                                    source_documents: "プロトコル EX-001 第 1.0 版（架空）" }
    expect(inertia.component).to eq("SpecImports/Plan")
    post spec_import_path(study.id), params: inertia.props[:form].slice(*%w[spec_yaml_b64 base_revision change_reason source_documents plan_digest])
    expect(response).to redirect_to(study_version_path(study.id, "r1"))
    get study_version_path(study.id, "r1")
    expect(inertia.props[:deploy][:blocked]).to eq(I18n.t("release.deploy_uat.unreviewed", count: 143)) # フォーム 16・項目 84・チェック 43

    sign_in(lead)
    post spec_review_path(study.id, "r1"), params: { all: "1", comment: "プロトコル EX-001 第 1.0 版と照合した（OQ-SB-03）" }
    sign_in(dm)
    post deploy_uat_study_version_path(study.id, "r1"), params: { note: "EX-001 の最初の UAT 展開（OQ-SB-03）" }
    expect(response).to redirect_to(study_version_path(study.id, "u1"))
  end

  def viewer_as(user)
    sign_in(user)
    get study_version_path(study.id, "u1")
    expect(response).to have_http_status(:ok)
    inertia.props[:viewer]
  end

  # ---- spec の値から、画面に出るはずの値を作る（文言の表がない値は I18n が例外にする）
  def tx(value, lang) = value.is_a?(Hash) ? Localized.text(value, lang) : value&.to_s
  def vt(key, lang, **) = I18n.t("study_build.viewer.#{key}", locale: lang, raise: true, **)
  def form_oid(entry) = entry.is_a?(Hash) ? entry["form"] : entry

  def source_text(s, lang)
    s && [ (vt("protocol_version", lang, version: s["version"]) if s["version"]), s["section"], s["note"] ].compact.join(" ")
  end

  def window_text(w, lang)
    return nil unless w

    anchor = w["anchor"].to_s
    label = if Ecdsl::SYSTEM_VALUES.key?(anchor) then vt("system_values.#{anchor.delete_prefix('SYS.').downcase}", lang)
    else
      form, item = anchor.split(".")
      f = spec["forms"].find { _1["oid"] == form }
      vt("expr.other_form", lang, form: tx(f["name"], lang),
                                  label: tx(f["item_groups"].flat_map { _1["items"] }.find { _1["oid"] == item }["label"], lang))
    end
    out = vt("window_text", lang, anchor: label, day: w["target_day"], minus: w["minus"] || 0, plus: w["plus"] || 0)
    w["interval_days"] ? out + vt("window_interval", lang, days: w["interval_days"]) : out
  end

  def data_type_text(it, lang)
    return vt("partial_dates.#{it['allow_unknown'] || 'day'}", lang) if it["data_type"] == "partial_date"

    vt("data_types.#{it['data_type']}", lang)
  end

  def keys_in(value, found = Set.new)
    case value
    when Hash
      value.each do |k, v|
        found << k.to_s
        keys_in(v, found)
      end
    when Array then value.each { keys_in(_1, found) }
    end
    found
  end

  # 画面（ビューアー）と spec の違いを文の一覧で返す（違いがなければ空）
  def differences(view, lang)
    diffs = []
    same = ->(where, shown, expected) { diffs << "#{where}: 画面 #{shown.inspect} / spec #{expected.inspect}" unless shown == expected }
    present = ->(where, shown) { diffs << "#{where}: 画面に読める形がない" if shown.blank? }

    # 試験
    s = spec["study"]
    pr = s["protocol"]
    same.("study.name", view[:study][:name], tx(s["name"], lang))
    same.("study.phase", view[:study][:phase], s["phase"])
    same.("study.protocol", view[:study][:protocol], [ pr["number"], vt("protocol_version", lang, version: pr["version"]), pr["date"].to_s ].join(" "))
    same.("study.protocol_title", view[:study][:protocol_title], tx(pr["title"], lang))
    same.("study.regulatory_category", view[:study][:regulatory_category], I18n.t("studies.categories.#{s['regulatory_category']}", locale: lang, raise: true))
    same.("study.blinding", view[:study][:blinding], vt("blindings.#{s['blinding']}", lang))
    same.("study.languages", view[:study][:languages], s["languages"].join(", "))
    same.("study.retention_years", view[:study][:retention_years], s["retention_years"])

    # Visit（スケジュール・繰り返し・長期の追跡調査・Visit × フォーム）
    events = spec["events"]
    same.("events", view[:events].map { _1[:oid] }, events.map { _1["oid"] })
    events.each do |e|
      row = view[:events].find { _1[:oid] == e["oid"] } or next
      w = "event:#{e['oid']}"
      same.("#{w}.name", row[:name], tx(e["name"], lang))
      same.("#{w}.type", row[:type], vt("event_types.#{e['type']}", lang))
      same.("#{w}.visitnum", row[:visitnum], e["visitnum"])
      same.("#{w}.window", row[:window], window_text(e["window"], lang))
      same.("#{w}.repeating", row[:repeating], e["repeating"] ? vt("repeats", lang, max: e["max_repeats"] || "-") : nil)
      same.("#{w}.forms", row[:forms].map { _1[:oid] }, Array(e["forms"]).map { form_oid(_1) })
    end

    # フォーム・項目グループ（繰り返し）・項目
    same.("forms", view[:forms].map { _1[:oid] }, spec["forms"].map { _1["oid"] })
    spec["forms"].each do |f|
      row = view[:forms].find { _1[:oid] == f["oid"] } or next
      w = "form:#{f['oid']}"
      same.("#{w}.name", row[:name], tx(f["name"], lang))
      same.("#{w}.instructions", row[:instructions], tx(f["instructions"], lang))
      same.("#{w}.sdv", row[:sdv], f["sdv"] == true)
      same.("#{w}.origin", row[:origin], f["origin"])
      same.("#{w}.source", row[:source], source_text(f["source"], lang))
      same.("#{w}.visits", row[:visits], events.select { |e| Array(e["forms"]).any? { form_oid(_1) == f["oid"] } }.map { tx(_1["name"], lang) })
      same.("#{w}.groups", row[:groups].map { _1[:oid] }, f["item_groups"].map { _1["oid"] })
      f["item_groups"].each do |g|
        grow = row[:groups].find { _1[:oid] == g["oid"] } or next
        gw = "group:#{f['oid']}.#{g['oid']}"
        same.("#{gw}.label", grow[:label], tx(g["label"], lang))
        same.("#{gw}.repeating", grow[:repeating], g["repeating"] == true)
        same.("#{gw}.items", grow[:items].map { _1[:oid] }, g["items"].map { _1["oid"] })
        g["items"].each do |it|
          irow = grow[:items].find { _1[:oid] == it["oid"] } or next
          iw = "item:#{f['oid']}.#{it['oid']}"
          cl = spec["codelists"].find { _1["oid"] == it["codelist"] }
          same.("#{iw}.label", irow[:label], tx(it["label"], lang))
          same.("#{iw}.data_type", irow[:data_type], data_type_text(it, lang))
          same.("#{iw}.length", irow[:length], it["length"])
          same.("#{iw}.digits", irow[:digits], it["significant_digits"])
          same.("#{iw}.codelist", irow[:codelist]&.then { [ _1[:oid], _1[:name] ] }, cl && [ cl["oid"], tx(cl["name"], lang) ])
          same.("#{iw}.unit", irow[:unit], tx(it["unit"], lang))
          range = it["range"]
          same.("#{iw}.range", irow[:range], range && (range.key?("min") || range.key?("max")) ? "#{range['min']}〜#{range['max']}" : nil)
          same.("#{iw}.required", irow[:required], it["required"] == true)
          it["control"] ? same.("#{iw}.control", irow[:control], vt("controls.#{it['control']}", lang)) : present.("#{iw}.control", irow[:control])
          same.("#{iw}.show_if", irow[:show_if]&.dig(:raw), it["show_if"])
          present.("#{iw}.show_if の読める形", irow[:show_if][:text]) if it["show_if"]
          same.("#{iw}.derivation", irow[:derivation]&.dig(:raw), it["derivation"])
          present.("#{iw}.derivation の読める形", irow[:derivation][:text]) if it["derivation"]
          same.("#{iw}.help", irow[:help], tx(it["help"], lang))
          same.("#{iw}.identifiable", irow[:identifiable], it["identifiable"] == true)
          same.("#{iw}.origin", irow[:origin], it.fetch("origin", f["origin"])) # 項目の origin はフォームの値を継承する（spec ガイド 5.3）
          same.("#{iw}.source", irow[:source], source_text(it["source"], lang))
        end
      end
    end

    # コードリスト（spec の順）と、割付の群から自動で作る CL.ARM
    shown = view[:codelists].reject { _1[:auto] }
    same.("codelists", shown.map { _1[:oid] }, spec["codelists"].map { _1["oid"] })
    spec["codelists"].each do |c|
      row = shown.find { _1[:oid] == c["oid"] } or next
      w = "codelist:#{c['oid']}"
      ct = c["cdisc_ct"] || {}
      same.("#{w}.name", row[:name], tx(c["name"], lang))
      same.("#{w}.data_type", row[:data_type], c["data_type"]) if c["data_type"]
      same.("#{w}.ct", row[:ct], [ ct["codelist_code"], (ct["version"] && "(#{ct['version']})") ].compact.join(" "))
      same.("#{w}.items", row[:items].map { [ _1[:code], _1[:decode] ] }, c["items"].map { [ _1["code"].to_s, tx(_1["decode"], lang) ] })
    end
    arm = view[:codelists].select { _1[:auto] }
    same.("codelist:CL.ARM", arm.map { [ _1[:oid], _1[:items].map { |i| [ i[:code], i[:decode] ] } ] },
          [ [ "CL.ARM", spec.dig("randomization", "arms").map { [ _1["code"], tx(_1["name"], lang) ] } ] ])

    # エディットチェック
    checks = spec["edit_checks"]
    same.("checks", view[:checks].map { _1[:oid] }, checks.map { _1["oid"] })
    checks.each do |c|
      row = view[:checks].find { _1[:oid] == c["oid"] } or next
      w = "check:#{c['oid']}"
      same.("#{w}.name", row[:name], tx(c["name"], lang))
      same.("#{w}.category", row[:category], vt("categories.#{c['category']}", lang))
      same.("#{w}.target", row[:target][:raw], c["target"])
      %w[condition assert].each do |k|
        same.("#{w}.#{k}", row[k.to_sym]&.dig(:raw), c[k])
        present.("#{w}.#{k} の読める形", row[k.to_sym][:text]) if c[k]
      end
      same.("#{w}.message", row[:message], tx(c["message"], lang))
      same.("#{w}.run_on", row[:run_on], Array(c["run_on"]).map { vt("run_on_labels.#{_1}", lang) }.join("・")) if c["run_on"]
      same.("#{w}.active", row[:active], c["active"] != false)
      same.("#{w}.deviation", row[:deviation], c["deviation"] == true)
      same.("#{w}.tests", row[:tests], Array(c["tests"]).size)
      same.("#{w}.origin", row[:origin], c["origin"])
      same.("#{w}.source", row[:source], source_text(c["source"], lang))
    end
    diffs
  end

  it "取り込んで UAT に展開した版の画面（日本語・英語）が spec の全要素と同じで、spec_get は取り込んだ YAML を文字まで同じに返す（SDTM・CDASH は spec_get だけ）" do
    # 前提: EX-001 の規模（例の spec より大きい。追跡調査・ログの Visit、繰り返し・条件付き表示を含む）
    expect(spec.values_at("events", "forms", "codelists", "edit_checks").map(&:size)).to eq([ 7, 16, 22, 43 ])
    items = spec["forms"].flat_map { |f| f["item_groups"].flat_map { _1["items"] } }
    expect(items.size).to eq(84)
    expect(spec["forms"].flat_map { _1["item_groups"] }.count { _1["repeating"] }).to eq(9)
    expect(items.count { _1["show_if"] }).to eq(19)
    expect(spec["events"].map { _1["type"] }).to include("follow_up", "log")

    import_review_deploy!

    # 画面: 日本語（DM）と英語（英語の利用者）で、spec との違いが 0
    ja = viewer_as(dm)
    en = viewer_as(english)
    expect(differences(ja, "ja")).to eq([])
    expect(differences(en, "en")).to eq([])
    expect(en[:forms].find { _1[:oid] == "AE" }[:name]).to eq("Adverse Events") # 英語の画面は英語の文言
    # identifiable の項目（生年月日）と、追跡調査の Visit（年単位の長期追跡。20 回まで繰り返す）
    brth = ja[:forms].find { _1[:oid] == "DM" }[:groups].flat_map { _1[:items] }.find { _1[:oid] == "BRTHDAT" }
    expect(brth).to include(identifiable: true, help: "日が不明の場合は UN と入力")
    expect(ja[:events].find { _1[:oid] == "FU" }).to include(type: "追跡", repeating: vt("repeats", "ja", max: 20))
    # SDTM の属性は画面に出さない（SDTM は EDC の外）
    expect(keys_in(ja)).not_to include("sdtm")
    expect(keys_in(en)).not_to include("sdtm")

    # 保存: UAT の版は下書きと同じ spec で、取り込んだ YAML を正規化したもの（SDTM の属性も残る）
    draft = version("draft")
    uat = version("uat")
    normalized = JSON.parse(EdcSpec::Jcs.dump(EdcSpec::Normalize.call(spec, StudyBuild::Engine.schema)))
    expect(JSON.parse(EdcSpec::Jcs.dump(uat.spec_json))).to eq(normalized)
    expect(uat.json_sha256).to eq(draft.json_sha256)
    attr = ->(s, key) { s["forms"].flat_map { |f| f["item_groups"].flat_map { |g| g["items"].map { [ f["oid"], _1["oid"], _1[key] ] } } }.select(&:last) }
    %w[sdtm cdash].each do |key|
      expect(attr.call(uat.spec_json, key)).to eq(attr.call(spec, key))
      expect(attr.call(uat.spec_json, key).size).to eq(items.count { _1[key] }) # SDTM 82・CDASH 58
    end

    # spec_get（MCP）: 下書き・UAT の版とも、取り込んだ YAML を文字まで同じに返す（SDTM・CDASH の属性を含む）
    token = issue_mcp_token!(dm)
    { "draft" => "r1", "r1" => "r1", "uat" => "u1" }.each do |label, shown|
      got = mcp_call(token, "spec_get", { study: study.oid, version: label })
      expect(got["isError"]).to be_falsey, got.inspect[0, 500]
      body = got["structuredContent"]
      expect(body).to include("version" => shown, "spec_yaml" => yaml, "sha256" => Digest::SHA256.hexdigest(yaml))
    end
    got = EdcSpec::Loader.load(mcp_call(token, "spec_get", { study: study.oid, version: "uat" })["structuredContent"]["spec_yaml"]).first
    %w[sdtm cdash].each { expect(attr.call(got, _1)).to eq(attr.call(spec, _1)) }
  end
end
