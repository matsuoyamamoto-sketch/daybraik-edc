# frozen_string_literal: true

require "rails_helper"

# CRF ライブラリ（DS-03 10 章）
RSpec.describe "CRF ライブラリ" do
  let(:manager_role) { create_global_role!(code: "LIB_MGR", permissions: %w[library.manage]) }
  let(:registrant) { create_user!.tap { grant!(_1, manager_role, study: nil) } }
  let(:approver) { create_user!.tap { grant!(_1, manager_role, study: nil) } }

  let(:fragment) do
    <<~YAML
      forms:
        - oid: AEX
          name: {ja: 有害事象（ライブラリ）, en: Adverse Events}
          source: {version: "1.0", section: "9.1"}
          item_groups:
            - oid: AEX_MAIN
              repeating: true
              items:
                - oid: AESTDAT
                  label: {ja: 発現日, en: Start Date}
                  data_type: partial_date
                  required: true
                - oid: AEENDAT
                  label: {ja: 転帰日, en: End Date}
                  data_type: partial_date
                - oid: AESER
                  label: {ja: 重篤, en: Serious}
                  data_type: single_choice
                  codelist: CL.NY
                  origin: ai
      codelists:
        - oid: CL.NY
          name: {ja: はい/いいえ, en: No Yes Response}
          data_type: text
          items:
            - {code: Y, decode: {ja: はい, en: "Yes"}}
            - {code: N, decode: {ja: いいえ, en: "No"}}
      edit_checks:
        - oid: EC.AEX.001
          name: {ja: 転帰日 ≧ 発現日, en: End on or after start}
          category: consistency
          target: AEX.AEENDAT
          assert: "AEX.AEENDAT >= AEX.AESTDAT"
          message: {ja: 転帰日が発現日より前です。, en: End date is before start date.}
    YAML
  end

  def register(who: registrant, yaml: fragment, **args) = Library::Register.call(web_ctx(who), fragment_yaml: yaml, **args)
  def decide(form, decision, who: approver, comment: nil) = Library::Decide.call(web_ctx(who), form:, decision:, comment:)
  def library(form) = LibraryForm.find(form.id)

  it "フォーム 1 つ分の YAML を登録する（origin・source は外す）。承認は登録者と別の人", urs: %w[URS-CRF-010 URS-AUD-001] do
    result = register(description: "第 II 相の標準")
    expect(result).to be_success
    form = result.value[:form]
    expect(form).to have_attributes(form_oid: "AEX", version: 1, status: "draft", registered_by: registrant.id,
                                    description: "第 II 相の標準")
    content = form.content_json
    expect(content["form"]).not_to have_key("source")
    expect(content["form"]["item_groups"][0]["items"].map(&:keys).flatten).not_to include("origin")
    expect(content["codelists"].map { _1["oid"] }).to eq([ "CL.NY" ])
    expect(content["edit_checks"].map { _1["oid"] }).to eq([ "EC.AEX.001" ])
    expect(form.content_sha256).to eq(EdcSpec::Jcs.sha256(content))

    expect(decide(form, "approve", who: registrant).code).to eq(:SOD_VIOLATION)
    expect(decide(form, "approve")).to be_success
    expect(library(form)).to have_attributes(status: "approved", decided_by: approver.id)
    expect(audit_events(Study::GLOBAL_ID).map(&:action).last(2)).to eq(%w[library_form.register library_form.approve])
  end

  it "承認済みと同じ内容は登録できない。内容が違えば次の版" do
    first = register.value[:form]
    decide(first, "approve")
    expect(register.code).to eq(:STATE_CONFLICT)
    second = register(yaml: fragment.sub("有害事象（ライブラリ）", "有害事象（改）"))
    expect(second.value[:form]).to have_attributes(form_oid: "AEX", version: 2)
  end

  it "却下はコメントが必須。承認済みだけを理由付きで廃止できる" do
    form = register.value[:form]
    expect(decide(form, "reject", comment: "短い").code).to eq(:REASON_REQUIRED)
    expect(Library::Retire.call(web_ctx(approver), form:, reason: "使わなくなった").code).to eq(:STATE_CONFLICT)
    expect(decide(form, "reject", comment: "コードリストを CDISC CT に合わせてください")).to be_success
    expect(decide(form, "approve").code).to eq(:STATE_CONFLICT)

    other = register(yaml: fragment.sub("有害事象（ライブラリ）", "有害事象（改）")).value[:form]
    decide(other, "approve")
    expect(Library::Retire.call(web_ctx(approver), form: other, reason: "短い").code).to eq(:REASON_REQUIRED)
    expect(Library::Retire.call(web_ctx(registrant), form: other, reason: "新しい版に置き換えた")).to be_success
    expect(library(other).status).to eq("retired")
  end

  it "フォーム 1 つ分でない YAML・検査エラーのある YAML は INVALID_INPUT（エラーの一覧付き）" do
    two = fragment.sub("forms:\n", "forms:\n  - {oid: OTHER, name: {ja: 別}, item_groups: []}\n")
    expect(register(yaml: two).code).to eq(:INVALID_INPUT)
    expect(register(yaml: "study: {oid: X}\n").code).to eq(:INVALID_INPUT)
    broken = register(yaml: fragment.sub("codelist: CL.NY", "codelist: CL.NONE"))
    expect(broken.code).to eq(:INVALID_INPUT)
    expect(broken.details[:errors].map { _1["message"] }).to include(match(/CL.NONE/))
  end

  it "全体の library.manage がなければ登録できない" do
    expect(register(who: create_user!).code).to eq(:PERMISSION_DENIED)
  end

  describe "試験の版からの取り出し" do
    let(:spec_json) { EdcSpec::Normalize.call(EdcSpec::Loader.load(sample_yaml("EX-LIB")).first, StudyBuild::Engine.schema) }

    it "フォームの中で閉じたチェックだけを含め、他のフォームを参照するチェックは外して知らせる" do
      content, excluded = StudyBuild::LibraryContent.extract(spec_json, "AE")
      expect(content["edit_checks"].map { _1["oid"] }).to include("EC.AE.001")
      expect(excluded).to include("EC.AE.002") # IC.DSSTDAT を参照
      expect(content["codelists"].map { _1["oid"] }).to include("CL.NY")
      expect(content["form"]["item_groups"].flat_map { _1["items"] }.map(&:keys).flatten).not_to include("origin")
      expect(StudyBuild::LibraryContent.extract(spec_json, "NONE")).to eq([ nil, [] ])
    end
  end
end
