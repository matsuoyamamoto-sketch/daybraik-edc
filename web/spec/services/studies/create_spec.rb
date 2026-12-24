# frozen_string_literal: true

require "rails_helper"

# 試験の作成（DS-01 5.2・6.1、DS-03）
RSpec.describe Studies::Create do
  let(:creator) { create_user! }
  let(:dm) { create_user! }
  let(:lead) { create_user! }
  let(:oid) { "NEW-#{SecureRandom.alphanumeric(6).upcase}" }

  before { grant!(creator, create_global_role!(code: "STUDY_ADMIN", permissions: %w[study.create]), study: nil) }

  def call(who: creator, **args)
    described_class.call(web_ctx(who), **{ oid:, name_ja: "架空の第 II 相試験", regulatory_category: "gcp", blinding: "double",
                                           retention_years: 15, dm_user: dm, lead_user: lead, reason: "新規の受託" }.merge(args))
  end

  it "試験・区画・標準のロールを作り、DM と LEAD_DM を付与して、すべて監査証跡に残す", urs: %w[URS-USR-003 URS-AUD-001] do
    result = call
    expect(result).to be_success
    study = result.value
    expect(study).to have_attributes(oid:, status: "setup", blinding: "double", retention_years: 15)
    codes = StudyBuild::Engine.standard_roles.map { _1["code"] }
    expect(read_scope(study) { Role.where(study_id: study.id).pluck(:code) }).to match_array(codes)
    actions = audit_events(study.id).map(&:action)
    expect(actions.first).to eq("study.create")
    expect(actions.count("role.create")).to eq(codes.size)
    expect(actions.count("role_assignment.grant")).to eq(2)
    expect(audit_events(study.id).first).to have_attributes(target_ref: oid, reason: "新規の受託")
    expect(Access::Policy.allowed?(web_ctx(dm), "spec.define", study:)).to be(true)
    expect(Access::Policy.allowed?(web_ctx(lead), "release.approve", study:)).to be(true)
    expect(Access::Policy.allowed?(web_ctx(lead), "user.manage", study:)).to be(true) # 2026-12-16 から
    expect(Access::Policy.allowed?(web_ctx(creator), "study.read", study:)).to be(false) # 作った人は自動では加わらない
  end

  it "本番環境のほか（UAT・開発）では UAT 用の施設 T01〜T03 を準備中・確認の印なしで作り、監査証跡に残す（2026-12-16）",
     urs: %w[URS-SITE-001 URS-AUD-001] do
    study = call.value
    sites = read_scope(study) { StudySite.where(study_id: study.id).order(:site_code).to_a }
    expect(sites.map(&:site_code)).to eq(%w[T01 T02 T03])
    expect(sites.map(&:name_ja)).to eq([ "テスト施設 T01", "テスト施設 T02", "テスト施設 T03" ])
    expect(sites.map(&:name_en)).to eq([ "Test Site T01", "Test Site T02", "Test Site T03" ])
    expect(sites).to all(have_attributes(status: "pending", irb_approved: false, head_approved: false, contract_signed: false,
                                         timezone: StudySite::DEFAULT_TIMEZONE))
    expect(sites.map(&:institution_code)).to all(match(/\AS[0-9]{6,}\z/)) # 医療機関コードは DB の S＋6 桁
    adds = audit_events(study.id).select { _1.action == "study_site.add" }
    expect(adds.map(&:target_ref)).to eq(%w[T01 T02 T03])
    expect(adds).to all(have_attributes(reason: I18n.t("studies.create.uat_sites")))
    expect(StudySite.next_site_code(sites.map(&:site_code).to_set)).to eq("001") # 自動の連番は 001 から
  end

  it "本番環境では UAT 用の施設を作らない（2026-12-16）" do
    study = with_edc_env("production") { call.value }
    expect(read_scope(study) { StudySite.where(study_id: study.id).count }).to eq(0)
    expect(audit_events(study.id).map(&:action)).not_to include("study_site.add")
  end

  it "LEAD_DM も試験全体の利用者の管理を持ち、DM を含むどのロールも付与・取り消しできる。自分に施設単位のロールは付けられない（2026-12-16）",
     urs: %w[URS-USR-003 URS-USR-010] do
    study = call.value
    roles = read_scope(study) { Role.where(study_id: study.id).index_by(&:code) }
    t01 = read_scope(study) { StudySite.find_by!(study_id: study.id, site_code: "T01").site_id }
    grant = ->(user, code, site_id = nil) { Access::Grant.call(web_ctx(lead), study:, user:, role: roles.fetch(code), site_id:, reason: "体制の変更") }

    second_dm = grant.(create_user!, "DM").value
    expect(second_dm).to be_present
    expect(grant.(create_user!, "PI", t01)).to be_success
    expect(Access::Revoke.call(web_ctx(lead), study:, assignment: second_dm, reason: "体制の変更")).to be_success
    expect(grant.(lead, "PI", t01).code).to eq(:SOD_VIOLATION) # 施設単位のロールと試験全体の付与は兼ねない
    expect(grant.(lead, "STUDY_OFFICE")).to be_success         # 見るだけのロールは兼ねられる（職務分離にも反しない）
  end

  it "DM と LEAD_DM は別の人（職務分離）", urs: "URS-REL-004" do
    result = call(lead_user: dm)
    expect(result.code).to eq(:INVALID_INPUT)
    expect(result.details[:fields]).to include(:lead_user)
  end

  it "入力の誤りは項目ごとに返す" do
    result = call(oid: "lower", name_ja: "", regulatory_category: "x", blinding: "double_blind", retention_years: 0)
    expect(result.code).to eq(:INVALID_INPUT)
    expect(result.details[:fields].keys).to contain_exactly(:oid, :name_ja, :regulatory_category, :blinding, :retention_years)
  end

  it "同じ OID の試験は作れない（STATE_CONFLICT）。存在しない利用者は INVALID_INPUT" do
    expect(call).to be_success
    expect(call.code).to eq(:STATE_CONFLICT)
    expect(call(oid: "#{oid}X", dm_user: 999_999_999).code).to eq(:INVALID_INPUT)
  end

  it "全体の study.create がなければ作れない" do
    expect(call(who: dm).code).to eq(:PERMISSION_DENIED)
  end

  it "付与のない試験をスコープに入れられるのは、study.create を持つ人が、この接続で採番したばかりの ID だけ" do
    other = create_study! # 採番（nextval）した後
    expect { Db::Scope.write(web_ctx(creator), studies: [], creating_study: other.id + 1) { nil } }
      .to raise_error(Db::Scope::Error, /この接続で採番したもの/)
    expect { Db::Scope.write(web_ctx(dm), studies: [], creating_study: other.id) { nil } }
      .to raise_error(Db::Scope::Error, /権限がありません/)
  end
end
