# frozen_string_literal: true

require "rails_helper"

# 症例 PDF の材料を症例ごとに置く一時のファイル（DS-13 20.8）
RSpec.describe Archives::Spool do
  let(:dir) { Pathname(Dir.mktmpdir) }
  let(:spool) { described_class.new(dir.join("spool")) }

  after { FileUtils.rm_rf(dir) }

  def row(site, subject, value) = { "site_code" => site, "subject_no" => subject, "value" => value }

  it "症例ごとに、書いた順・同じ型の値で返す。行が症例の順に並んでいなくても、同じ番号の症例が別の施設にあっても取り違えない" do
    at = Time.utc(2026, 12, 23, 1, 2, 3.456789r)
    rows = [ row("11", "001", 1), row("11", "001", at), row("12", "001", { "値" => [ nil, true ] }), row("11", "001", BigDecimal("1.5")), row("11", "002", "二") ]
    spool.write(:items, rows.each)
    spool.write(:audits, [].each)
    expect(spool.read(:items, %w[11 001])).to eq([ rows[0], rows[1], rows[3] ])
    expect(spool.read(:items, %w[11 001])[1]["value"].nsec).to eq(456_789_000)
    expect(spool.read(:items, %w[12 001])).to eq([ rows[2] ])
    expect(spool.read(:items, %w[11 002])).to eq([ rows[4] ])
    expect(spool.read(:items, %w[13 001])).to eq([])
    expect(spool.read(:audits, %w[11 001])).to eq([])
  end

  it "作った利用者（ワーカー）だけが読める場所に置き、clear で消す" do
    spool.write(:items, [ row("11", "001", "患者の値" * 20) ].each)
    file = dir.join("spool/items.bin")
    expect(dir.join("spool").stat.mode & 0o777).to eq(0o700)
    expect(file.stat.mode & 0o777).to eq(0o600)
    spool.clear
    expect(dir.join("spool")).not_to exist
  end
end
