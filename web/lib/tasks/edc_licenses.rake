# frozen_string_literal: true

# 使っている部品のライセンスの一覧（design/open_items.md OI-D19）。Gemfile.lock（間接の gem も）と package-lock.json から
# THIRD_PARTY_LICENSES.md を作り、AGPLv3 と組み合わせられると分かっているライセンスのほかがあれば、名前を出して止まる（終了コード 1）
#
#   bin/rails edc:licenses           … 一覧を作り直す
#   CHECK=1 bin/rails edc:licenses   … 書かずに、今の一覧が最新かと、許す一覧の外のライセンスがないかを確かめる
#
# lock にないもの（同梱のフォント・一覧、Python・R の道具）は support/edc_licenses.rb の BUNDLED・TOOLS に手で書く
namespace :edc do
  desc "使っている部品のライセンスの一覧（THIRD_PARTY_LICENSES.md）"
  task licenses: :environment do
    require_relative "support/edc_licenses"
    rows = EdcLicenses.rows
    text = EdcLicenses.markdown(rows)
    path = Rails.root.join("..", "THIRD_PARTY_LICENSES.md")
    bad = EdcLicenses.unknown(rows)
    bad.each { |r| puts "確かめていないライセンス: #{r.kind} #{r.name} #{r.version}（#{r.license}）" }
    if ENV["CHECK"] == "1"
      stale = !path.exist? || path.read != text
      puts "THIRD_PARTY_LICENSES.md が古いままです。bin/rails edc:licenses で作り直してください" if stale
      exit 1 if stale || bad.any?
      puts "部品 #{rows.size} 件のライセンスは、すべて許す一覧の中です"
    else
      path.write(text)
      puts "部品 #{rows.size} 件を THIRD_PARTY_LICENSES.md に書きました"
      exit 1 if bad.any?
    end
  end
end
