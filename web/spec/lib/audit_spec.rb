# frozen_string_literal: true

require "rails_helper"

# Audit.record・Audit.flush!（DS-01 7 章）
RSpec.describe Audit do
  let!(:study_a) { create_study! }
  let!(:study_b) { create_study! }
  let(:user) { create_user! }

  before do
    grant!(user, create_role!(study_a, code: "DM", permissions: %w[study.read]))
    grant!(user, create_role!(study_b, code: "DM", permissions: %w[study.read]))
  end

  it "記録は DB の関数が連番・時刻・操作者・経路・要求 ID を付けて書く", urs: %w[URS-AUD-001 URS-AUD-002] do
    ctx = web_ctx(user)
    n = Db::Scope.write(ctx, studies: [ study_a.id ]) do
      Audit.record(action: "study.update", study: study_a, target: study_a, target_ref: study_a.oid,
                   old_value: { name_ja: "旧" }, new_value: { name_ja: "新" }, reason: "誤記の訂正")
      Audit.flush!
    end
    expect(n).to eq(1)
    ev = audit_events(study_a.id, request_id: ctx.request_id).sole
    expect(ev).to have_attributes(seq: 1, actor_id: user.id, actor_login: user.login, channel: "web", origin: "human",
                                  action: "study.update", target_type: "study", target_id: study_a.id,
                                  old_value: { "name_ja" => "旧" }, new_value: { "name_ja" => "新" }, reason: "誤記の訂正",
                                  tz: "Asia/Tokyo")
  end

  it "複数の試験は試験ごとに書き、連番は試験ごとに 1 から欠番なし、連鎖の検証に合格する", urs: %w[URS-AUD-001 URS-AUD-003] do
    Db::Scope.write(web_ctx(user), studies: [ study_a.id, study_b.id ]) do
      Audit.record(action: "study.update", study: study_b, new_value: { x: 1 })
      Audit.record(action: "study.update", study: study_a, new_value: { x: 2 })
      Audit.record(action: "study.update", study: study_b, new_value: { x: 3 })
      Audit.flush!
    end
    expect(audit_events(study_b.id).map(&:seq)).to eq([ 1, 2 ])
    expect(audit_events(study_a.id).map(&:seq)).to eq([ 1 ])
    ok = Db::Scope.read(RequestContext.system, studies: [ study_b.id ]) do
      sql_value("SELECT ok FROM audit_verify_chain($1)", study_b.id)
    end
    expect(ok).to be(true)
  end

  it "人の操作に伴うシステムの処理は、記録ごとに発生源を system にできる（逆はできない）", urs: "URS-MCP-003" do
    ctx = web_ctx(user)
    Db::Scope.write(ctx, studies: [ study_a.id ]) do
      Audit.record(action: "study.update", study: study_a, origin: "system")
      Audit.flush!
    end
    expect(audit_events(study_a.id, request_id: ctx.request_id).sole.origin).to eq("system")
  end

  it "一覧（config/audit/actions.yml）にない操作はエラー" do
    Db::Scope.write(web_ctx(user), studies: [ study_a.id ]) do
      expect { Audit.record(action: "study.destroy", study: study_a) }.to raise_error(Audit::Error, /知らない操作/)
    end
  end

  it "Db::Scope.write の外・読み取りの中では記録できない" do
    expect { Audit.record(action: "study.update", study: study_a) }.to raise_error(Audit::Error, /Db::Scope.write/)
    Db::Scope.read(web_ctx(user), studies: [ study_a.id ]) do
      expect { Audit.record(action: "study.update", study: study_a) }.to raise_error(Audit::Error, /読み取り/)
    end
  end

  it "スコープ外の試験には書けない（DB の関数が拒否する）", urs: "URS-SEC-006" do
    expect {
      Db::Scope.write(web_ctx(user), studies: [ study_a.id ]) do
        Audit.record(action: "study.update", study: study_b)
        Audit.flush!
      end
    }.to raise_error(ActiveRecord::StatementInvalid, /試験スコープにありません/)
  end

  it "一覧の操作は DB の形式（<対象>.<動詞>）に合う" do
    expect(Audit.actions).to all(match(/\A[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+\z/))
  end
end
