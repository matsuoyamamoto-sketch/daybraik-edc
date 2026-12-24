# frozen_string_literal: true

require "rails_helper"
require "pg"

# アーカイブの保持期限の記録と廃棄（DS-13 7.5・11.2）は、承認の後のジョブと定期処理が重なることがある（2026-12-23 の運用の確認で、
# 二重の記録を DB が断り、定期処理が失敗になった）。ほかの処理が順番を持っている間は、対象を見ずに :skipped で終わる
RSpec.describe "アーカイブの処理の重なり", urs: %w[URS-EXP-007] do
  let(:other) do
    c = ApplicationRecord.connection_db_config.configuration_hash
    PG.connect(host: c[:host], port: c[:port], dbname: c[:database], user: c[:username], password: c[:password])
  end

  after { other.close }

  { Archives::ObjectLock => "archive_object_lock", Archives::Dispose => "archive_dispose" }.each do |mod, name|
    it "#{mod}: ほかの処理が順番を持っている間は対象を見ない。空いたら見る" do
      due = []
      sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| due << p[:sql] if p[:sql].include?(mod::ONE_SQL) }
      other.exec("SELECT pg_advisory_lock(hashtext('#{name}'), 7)")
      expect(mod.run(1, 7)).to eq(:skipped)
      expect(due).to be_empty

      other.exec("SELECT pg_advisory_unlock(hashtext('#{name}'), 7)")
      expect(mod.run(1, 7)).to eq(:skipped) # 7 番のアーカイブはない
      expect(due.size).to eq(1)
    ensure
      ActiveSupport::Notifications.unsubscribe(sub)
    end
  end
end
