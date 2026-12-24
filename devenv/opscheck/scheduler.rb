# AWS の定期の実行（EventBridge Scheduler）と GuardDuty の代わり。画面を手で見て回る間だけ動かす（view.sh）
#   rails.sh uat|prod runner scheduler.rb
Rails.application.load_tasks
$stdout.sync = true
production = Mcp::Settings.env == "production"
often = [ "malware_results", production ? "release_inbox" : "release_results", "exports", "archives", "resume" ]
hourly = %w[audit_verify sig_verify rand_verify audit_export]
last = nil
loop do
  load File.join(__dir__, "scan_tags.rb")
  due = often.dup
  if last.nil? || Time.current - last > 3600
    due += hourly
    last = Time.current
  end
  due.each do |name|
    Rake::Task["edc:jobs:#{name}"].tap(&:reenable).invoke
  rescue SystemExit, StandardError => e
    puts "#{Time.current.iso8601} 失敗 #{name}: #{e.class} #{e.message}" # 次の回にやり直す
  end
  sleep 10
end
