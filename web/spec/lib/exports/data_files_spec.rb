# frozen_string_literal: true

require "rails_helper"

# データの出力の症例の表（DS-12 6.5）: 治療終了日（TRTEDT）は割付日の後、観察終了日（ENDDT）の前に書く（DS-05 4.2。2026-12-14）
RSpec.describe Exports::DataFiles do
  it "SUBJECTS に状態・割付日・治療終了日・観察終了日を書く" do
    Dir.mktmpdir do |dir|
      row = { "site_code" => "11", "subject_no" => "11-001", "status" => "treatment_ended", "is_test" => false, "enrolled_on" => "2026-12-01",
              "eligibility_confirmed_on" => "2026-12-01", "randomized_on" => Date.new(2026, 12, 2), "treatment_ended_on" => Date.new(2026, 12, 10),
              "ended_on" => nil, "consent_withdrawn_on" => nil, "withdrawal_data_use" => nil, "excluded" => false }
      described_class.new(dir:, spec: {}, study_oid: "EX-1", datasets: [], columns: [], encoding: "utf8", lang: "ja", tz: "Asia/Tokyo")
                     .write(subjects: [ row ], items: ->(_) { [] })
      csv = CSV.read(File.join(dir, "csv/wide/SUBJECTS.csv"), headers: true, encoding: "bom|utf-8")
      expect(csv.headers).to eq(%w[STUDYID SITEID SUBJID STATUS TESTFL ENRLDT ELIGDT RANDDT TRTEDT ENDDT WDDT WDUSE EXCLFL])
      expect(csv.first.to_h).to include("STATUS" => "treatment_ended", "RANDDT" => "2026-12-02", "TRTEDT" => "2026-12-10", "ENDDT" => nil)
    end
  end
end
