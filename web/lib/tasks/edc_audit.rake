# frozen_string_literal: true

# 復元で外れた外部保管の登録（DS-01 7.7、手順書 OP-02 4.2。OI-B28）。DB を前の時刻に戻した後、利用者に開く前に、システム管理者が流す
#
#   bin/rails edc:audit:branch PERFORMED_BY=<流す人> CONFIRMED_BY=<確かめる人> REASON=…
#     … 探すだけ。DB の記録にないオブジェクトと、分かれた連番を出す（何も書かない）
#   bin/rails edc:audit:branch …（同じ） SHA256=<探したときの値>
#     … 登録する（外部保管の _restore/ に記録を置き、監査証跡 audit.export_branch を残す。オブジェクトは消さない）
namespace :edc do
  namespace :audit do
    desc "DB を戻した後に、外れた外部保管を探して登録する（SHA256 がなければ探すだけ。二人と理由が必須。OP-02）"
    task branch: :environment do
      names = %w[PERFORMED_BY CONFIRMED_BY REASON]
      missing = names.select { ENV[_1].blank? }
      abort "#{missing.join('・')} を指定してください（使い方は lib/tasks/edc_audit.rake）" if missing.any?

      performed_by, confirmed_by, reason = names.map { ENV[_1] }
      r = begin
        Audit::ExternalBranch.run(performed_by:, confirmed_by:, reason:, sha256: ENV["SHA256"].presence)
      rescue Audit::ExternalBranch::Refused, SystemCallError => e
        abort "できませんでした: #{e.message}"
      end
      r[:unknown].each { puts "DB にない試験の外部保管があります: #{_1}（戻した時刻の後に作った試験。一覧に書いて残します）" }
      next puts("外れた外部保管はありません。") if r[:studies].empty?

      r[:studies].each do |s|
        puts "#{s[:oid] || '全体'}: DB と同じ最後の連番 #{s[:branch_seq] || '（なし）'}・今の DB の末尾 #{s[:db_last_seq]}"
        s[:objects].each { puts "  外れた    #{_1['object']}（連番 #{_1['from_seq']}〜#{_1['to_seq']}）" }
        s[:reinstated].each { puts "  元に戻った #{_1}" }
      end
      if r[:applied]
        puts "#{r[:studies].size} 区画に登録しました。"
      else
        puts "探しただけです。「DB と同じ最後の連番」が戻した直後の末尾（after.txt の last_seq）と同じことを二人で確かめ、次を付けてもう一度流します: SHA256=#{r[:sha256]}"
      end
    end
  end
end
