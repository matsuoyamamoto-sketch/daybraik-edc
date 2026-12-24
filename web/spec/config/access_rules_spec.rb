# frozen_string_literal: true

require "rails_helper"

# 権限の一覧と職務分離（DS-01 5.1・5.5）の写しが食い違わないこと
RSpec.describe "権限の一覧と職務分離" do
  let(:repo) { Rails.root.join("..") }
  let(:shared) { YAML.safe_load_file(repo.join("spec/schema/access_rules.yaml")) }

  it "config/access の permissions.yml・sod.yml は spec/schema/access_rules.yaml と一致する" do
    expect(Access::Rules.permissions).to eq(shared["permissions"].transform_values { _1["scope"] })
    expect(Access::Rules.sod_rules).to eq(shared["sod"])
    expect(Access::Rules.site_role_exclusive).to eq(shared["site_role_exclusive"])
  end

  it "標準のロール（spec/schema/standard_roles.yaml）の権限はすべて一覧にある" do
    roles = YAML.safe_load_file(repo.join("spec/schema/standard_roles.yaml")).fetch("roles")
    used = roles.flat_map { _1.fetch("permissions") }.uniq
    expect(used).to include("study.read", "user.manage")
    expect(used - Access::Rules.permissions.keys).to eq([])
  end

  it "権限はすべて画面の区分に入り、区分と権限の説明が日本語・英語の両方にある（試験の画面のロールの表）" do
    expect(Access::Rules.permission_groups.values.flatten).to match_array(Access::Rules.permissions.keys)
    %i[ja en].each do |locale|
      Access::Rules.permission_groups.each do |group, perms|
        expect(I18n.t("access.permission_groups.#{group}", locale:, default: nil)).to be_a(String), "#{locale} #{group}"
        perms.each { expect(I18n.t("access.permissions.#{_1}", locale:, default: nil)).to be_a(String), "#{locale} #{_1}" }
      end
    end
    expect(Access::Rules.permission_groups["global"]).to eq(Access::Rules.permissions.select { |_, s| s == "global" }.keys)
  end

  it "職務分離の規則の権限はすべて一覧にある" do
    used = Access::Rules.sod_rules.flat_map { _1["left"] + _1["right"] } + Access::Rules.site_role_exclusive["observe_only"]
    expect(used - Access::Rules.permissions.keys).to eq([])
  end

  it "利用者の管理と知らせの受け取りを分ける組はなく、前の change.approve は alert.receive に名前を変えた（2026-12-16）" do
    pairs = Access::Rules.sod_rules.flat_map { |r| r["left"].product(r["right"]) }
    expect(pairs).not_to include([ "user.manage", "alert.receive" ])
    expect(Access::Rules.sod_violations(%w[user.manage alert.receive])).to eq([])
    expect(Access::Rules.permissions).to include("alert.receive" => "study")
    expect(Access::Rules.permissions).not_to have_key("change.approve")
  end
end
