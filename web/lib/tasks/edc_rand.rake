# frozen_string_literal: true

# 失った割付の入れ直し（DS-09 5.8、手順書 OP-02 5.1。OI-B26）。DB を前の時刻に戻した後に、システム管理者が手順書に沿って流す。
# 管理の接続（edc_migrator）を使う。ファイルには群と乱数値が入るので、割付責任者だけが開ける場所に置き、終わったら消す
#
#   EDC_DB_HOST=<壊れた DB> bin/rails edc:rand:restore_file OID=EX-001 FILE=/…/EX-001.jsonl
#     … 壊れた DB（か、別のインスタンスに戻した DB）から記録を書き出す。控え（割付群の出力の zip の restore/ALLOCATIONS.jsonl）があれば要らない
#   bin/rails edc:rand:restore OID=EX-001 FILE=… PERFORMED_BY=<ログイン ID> CONFIRMED_BY=<割付責任者のログイン ID> REASON=…
#     … 試すだけ。入れ直す割付の一覧と、ファイルの SHA-256 を出す（DB は変わらない）
#   bin/rails edc:rand:restore …（同じ） SHA256=<試したときの値>
#     … 入れる。続けて、割付日を使うエディットチェックの評価し直しと、リプレイ検証を行う
namespace :edc do
  namespace :rand do
    need = lambda do |*names|
      missing = names.select { ENV[_1].blank? }
      abort "#{missing.join('・')} を指定してください（使い方は lib/tasks/edc_rand.rake）" if missing.any?
      names.map { ENV[_1] }
    end
    with_conn = lambda do |&work|
      work.call(Archives::Purge.connection)
    rescue Randomization::Restore::Refused, SystemCallError => e
      abort "できませんでした: #{e.message}"
    ensure
      Archives::Purge::Connection.connection_pool.disconnect! if Archives::Purge::Connection.connected?
    end

    desc "失った割付を入れ直すための記録を、壊れた DB から書き出す（群を含む。OP-02）"
    task restore_file: :environment do
      oid, file = need.call("OID", "FILE")
      with_conn.call do |conn|
        lines = Randomization::Restore.dump(conn, oid:)
        abort "試験 #{oid} に割付がありません" if lines.empty?
        File.open(file, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |f| f.write(lines.join("\n"), "\n") }
        puts "試験 #{oid} の割付 #{lines.size} 件を書き出しました。SHA-256: #{Digest::SHA256.file(file).hexdigest}"
      end
    end

    desc "失った割付を入れ直す（SHA256 がなければ試すだけ。二人と理由が必須。OP-02）"
    task restore: :environment do
      oid, file, performed_by, confirmed_by, reason = need.call("OID", "FILE", "PERFORMED_BY", "CONFIRMED_BY", "REASON")
      r = with_conn.call do |conn|
        Randomization::Restore.run(conn, oid:, text: File.binread(file), performed_by:, confirmed_by:, reason:, sha256: ENV["SHA256"].presence)
      end
      puts "DB にある割付 #{r[:existing]} 件はファイルと同じです。"
      next puts("入れ直す割付はありません。") if r[:rows].empty?

      r[:rows].each { puts "  割付順 #{_1[:seq]}  #{_1[:allocation_no]}  症例 #{_1[:subject_no]}" }
      unless r[:applied]
        puts "試しただけです（#{r[:rows].size} 件。DB は変わっていません）。二人で一覧を確かめ、次を付けてもう一度流します: SHA256=#{r[:sha256]}"
        next
      end
      puts "#{r[:rows].size} 件を入れ直しました。"
      ctx = RequestContext.system
      Db::Scope.write(ctx, studies: [ r[:study_id] ]) do
        r[:rows].map { _1[:subject_id] }.uniq.each do |id|
          Checks::Engine.after_randomization(study_id: r[:study_id], subject: Subject.find_by!(study_id: r[:study_id], id:))
        end
        Audit.flush!
      end
      puts "エディットチェックを評価し直しました。"
      results = r[:rows].map { _1[:rand_id] }.uniq.map do |rand_id|
        v = Randomization::Verify.run(ctx, study_id: r[:study_id], kind: "nightly", rand_id:)
        puts "リプレイ検証 #{rand_id}: #{v[:result]}（割付 #{v[:allocations]} 件）"
        v[:result]
      end
      abort "リプレイ検証が一致しません。割付を始めずに OP-03 で調べます。" unless results.all?("match")
    end
  end
end
