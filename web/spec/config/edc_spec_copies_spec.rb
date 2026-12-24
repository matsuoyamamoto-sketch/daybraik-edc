# frozen_string_literal: true

require "rails_helper"

# 検証エンジンの写し（DS-03 4 章）が元（spec/）と同じであること。元を直したら写しも直す
RSpec.describe "spec の検証エンジンの写し" do
  let(:repo) { Rails.root.join("..") }

  it "EC-DSL と spec の読み込みは spec/ruby/lib と同じ" do
    %w[ecdsl.rb spec_yaml.rb].each do |name|
      expect(Rails.root.join("lib/edc_spec", name).read).to eq(repo.join("spec/ruby/lib", name).read), name
    end
  end

  it "スキーマは spec/schema/study_spec.schema.json と同じ" do
    expect(JSON.parse(Rails.root.join("config/spec/study_spec.schema.json").read))
      .to eq(JSON.parse(repo.join("spec/schema/study_spec.schema.json").read))
  end

  it "標準のロールは spec/schema/standard_roles.yaml と同じ" do
    expect(YAML.safe_load_file(Rails.root.join("config/access/standard_roles.yml")))
      .to eq(YAML.safe_load_file(repo.join("spec/schema/standard_roles.yaml")))
  end
end
