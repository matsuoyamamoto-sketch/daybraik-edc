# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("lib/edc/ddl").to_s

# 監査証跡・アクセスログの読み取りのアプリの規則（DS-12 8.3）: アプリ（edc_app）は audit_events・access_logs を RLS の下で直接読めるため、
# 画面は必ず Audit::Search（DB の audit_search・access_log_search。呼ぶたびに audit_view を残す）を通ることを静的に確かめる。
# 例外は、入力画面で見られる値だけを出す 2 か所（値の履歴 DS-05 6.2、SDV の後の値の変更 DS-10）と、記録を書く部品と、画面のない 2 か所
# （外部保管の毎日の処理 DS-01 7.7、DB からの削除の管理タスクの追補のファイルの名前 DS-13 9.4。2026-12-18 の CI の失敗で足した）。
RSpec.describe "監査証跡の読み取りの規則" do
  ROOT = Rails.root

  def sources = ROOT.glob("{app,lib}/**/*.rb").reject { _1.to_s.include?("/lib/tasks/") }
  def rel(path) = path.relative_path_from(ROOT).to_s

  it "audit_events を直接読むのは Audit の中と、決めた例外だけ" do
    allowed = %w[app/lib/audit.rb app/lib/audit/search.rb app/models/audit_event.rb
                 app/lib/data_capture/value_history.rb app/lib/sdv/modified.rb
                 app/lib/audit/external_export.rb app/lib/audit/external_branch.rb app/lib/archives/purge.rb]
    found = sources.select { _1.read.match?(/\baudit_events\b|\bAuditEvent\b/) }.map { rel(_1) }
    expect(found - allowed).to eq([])
  end

  it "access_logs を読むコードはない（書くのは AccessLog.write と DB の関数だけ）" do
    reads = sources.select { |f| f.read.match?(/FROM\s+access_logs|AccessLog\.(where|find|all|order|pluck|select|count)/) }.map { rel(_1) }
    expect(reads).to eq([])
  end

  it "監査証跡の画面のコントローラは Audit::Search だけを使う" do
    %w[app/controllers/audit_trails_controller.rb app/controllers/admin/audit_trails_controller.rb app/controllers/concerns/audit_pages.rb].each do |file|
      text = ROOT.join(file).read
      expect(text).not_to match(/\baudit_events\b|\bAuditEvent\b|\baccess_logs\b|\bAccessLog\./), file
    end
    expect(ROOT.join("app/controllers/concerns/audit_pages.rb").read).to include("Audit::Search.audit", "Audit::Search.access")
  end

  it "DB が書く操作（ddl の 'action', '<操作>'）はすべて表示の名前を持つ" do
    literal = Edc::Ddl.schema_files.flat_map { _1.read.scan(/'action',\s*'([a-z_]+(?:\.[a-z_]+)+)'/).flatten }.uniq
    expect(literal - Audit.action_labels.keys).to eq([])
    expect(Audit.action_labels.keys & Audit.actions.to_a).to match_array(Audit.actions.to_a) # アプリの操作もすべて名前を持つ
    expect(Audit.actions).not_to include("item_data.create") # DB が書く操作は Audit.record で書けない
  end
end
