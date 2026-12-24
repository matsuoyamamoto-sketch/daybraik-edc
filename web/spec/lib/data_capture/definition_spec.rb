# frozen_string_literal: true

require "rails_helper"

# 入力の定義（DataCapture::Definition）。症例の登録で開く Visit（DS-05 3.1。2026-12-13 のユーザーの決定）
RSpec.describe DataCapture::Definition, urs: %w[URS-DAT-002] do
  def defn(events) = described_class.new({ "forms" => [], "events" => events })

  it "登録で開くのは、種類が log の、使用終了でないイベント（spec の順）" do
    d = defn([ { "oid" => "SCR", "type" => "scheduled" }, { "oid" => "LOG", "type" => "log" }, { "oid" => "FU", "type" => "follow_up" },
               { "oid" => "OLDLOG", "type" => "log", "retired" => { "reason" => "使わなくなった" } }, { "oid" => "LOG2", "type" => "log" } ])
    expect(d.auto_open_events).to eq(%w[LOG LOG2])
    expect(defn([ { "oid" => "SCR", "type" => "scheduled" } ]).auto_open_events).to eq([])
  end
end
