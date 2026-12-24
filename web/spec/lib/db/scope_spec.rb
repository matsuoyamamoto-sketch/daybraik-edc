# frozen_string_literal: true

require "rails_helper"

# Db::Scope（DS-01 4.3、5.4）
RSpec.describe Db::Scope do
  let!(:study_a) { create_study! }
  let!(:study_b) { create_study! }
  let!(:study_c) { create_study! }
  let(:user) { create_user! }

  before do
    grant!(user, create_role!(study_a, code: "CRC", permissions: %w[study.read data.entry]))
    grant!(user, create_role!(study_b, code: "CRC", permissions: %w[study.read]))
  end

  def setting(name) = sql_value("SELECT current_setting($1, true)", name)

  it "文脈がなければ何も見えない（設定漏れは見えない側に倒れる）", urs: "URS-SEC-006" do
    expect(Study.count).to eq(0)
    expect(Role.where.not(study_id: nil).count).to eq(0)
  end

  it "要求した試験 ∩ 付与のある試験だけが見える", urs: "URS-SEC-006" do
    seen = described_class.read(web_ctx(user), studies: [ study_a.id, study_c.id ]) { Study.pluck(:id) }
    expect(seen).to eq([ study_a.id ])
  end

  it ":all は付与のある全試験（試験の一覧）", urs: "URS-SEC-006" do
    seen = described_class.read(web_ctx(user), studies: :all) { |s| [ s.study_ids, Study.order(:id).pluck(:id) ] }
    expect(seen).to eq([ [ study_a.id, study_b.id ], [ study_a.id, study_b.id ] ])
  end

  it "取り消した付与の試験はスコープから外れる", urs: "URS-USR-002" do
    other = create_user!
    ra = grant!(other, create_role!(study_c, code: "MON", permissions: %w[study.read]))
    expect(described_class.read(web_ctx(other), studies: :all) { Study.pluck(:id) }).to eq([ study_c.id ])
    revoke!(ra)
    expect(described_class.read(web_ctx(other), studies: :all) { Study.pluck(:id) }).to eq([])
  end

  it "セッション変数は中でだけ有効で、終わったら空に戻る（次の処理に残さない）" do
    ctx = web_ctx(user)
    inside = described_class.write(ctx, studies: [ study_a.id ]) do
      %w[app.user_id app.study_ids app.channel app.origin app.request_id app.global_read].map { setting(_1) }
    end
    expect(inside).to eq([ user.id.to_s, "{#{study_a.id}}", "web", "human", ctx.request_id, "off" ])
    expect(Db::Scope::VARIABLES.map { setting(_1) }.uniq).to eq([ "" ])
    expect(Study.count).to eq(0)
  end

  it "クエリキャッシュが有効でも、スコープごとにセッション変数を設定し、ほかのスコープの結果を使わない", urs: "URS-SEC-006" do
    ctx = web_ctx(user)
    probe = ->(n) { sql_value("SELECT current_setting('app.study_ids', true) /* #{n} */") } # 文を変えてキャッシュに当てない
    ActiveRecord::Base.cache do
      firsts = 2.times.map { |n| described_class.write(ctx, studies: [ study_a.id ]) { probe.call(n) } } # 同じ文脈を 2 回（ジョブの症例ごと）
      expect(firsts).to eq([ "{#{study_a.id}}" ] * 2)
      wide = described_class.read(ctx, studies: [ study_a.id, study_b.id ]) { Study.order(:id).pluck(:id) }
      narrow = described_class.read(ctx, studies: [ study_a.id ]) { Study.order(:id).pluck(:id) }
      expect([ wide, narrow ]).to eq([ [ study_a.id, study_b.id ], [ study_a.id ] ])
    end
  end

  it "読み取りでは書き込めず、終わると何も残らない" do
    expect {
      described_class.read(web_ctx(user), studies: [ study_a.id ]) { Study.find(study_a.id).update!(name_ja: "変更") }
    }.to raise_error(ActiveRecord::StatementInvalid, /read-only transaction/)
    described_class.read(web_ctx(user), studies: [ study_a.id ]) { nil }
    expect(sql_value("SELECT current_setting('transaction_read_only')")).to eq("off")
    expect(setting("app.user_id")).to eq("")
  end

  it "入れ子にできない" do
    expect {
      described_class.read(web_ctx(user), studies: :all) { described_class.read(web_ctx(user), studies: :all) { nil } }
    }.to raise_error(Db::Scope::Error, /入れ子/)
  end

  it "監査証跡を積んだまま flush しなければエラーにして取り消す（書き忘れの検出）", urs: "URS-AUD-001" do
    expect {
      described_class.write(web_ctx(user), studies: [ study_a.id ]) do
        Study.find(study_a.id).update!(name_ja: "変更した名前")
        Audit.record(action: "study.update", study: study_a, new_value: { name_ja: "変更した名前" })
      end
    }.to raise_error(Db::Scope::Error, /Audit.flush!/)
    name = described_class.read(web_ctx(user), studies: [ study_a.id ]) { Study.find(study_a.id).name_ja }
    expect(name).not_to eq("変更した名前")
  end

  it "全体の読み取りは、全体の権限（user.admin・audit.read_global）があるときだけ on" do
    admin = create_user!
    grant!(admin, create_global_role!(code: "AUDITOR", permissions: %w[audit.read_global]), study: nil)
    expect(described_class.read(web_ctx(admin), studies: :all) { |s| s.global_read }).to be(true)
    expect(described_class.read(web_ctx(user), studies: :all) { |s| s.global_read }).to be(false)
  end

  it "システムの処理は試験を明示する" do
    expect { described_class.read(RequestContext.system, studies: :all) { nil } }.to raise_error(ArgumentError)
  end

  it "人の操作で全体の読み取りを文脈に指定することはできない" do
    expect {
      RequestContext.new(request_id: Edc::Ids.request_id, actor: user, channel: "web", origin: "human", global_read: true)
    }.to raise_error(ArgumentError, /システムの処理だけ/)
  end

  # 割付群の出力のワーカー（15-8）は非盲検の接続を REPEATABLE READ で始める。外側のトランザクション（テスト）があれば分離レベルを確かめる
  it "非盲検の接続も分離レベルを指定でき、外側の分離レベルが違えばエラー" do
    expect {
      described_class.unblinded(web_ctx(user), studies: [ study_a.id ], isolation: :repeatable_read) { nil }
    }.to raise_error(Db::Scope::Error, /repeatable read ではありません/)
    expect {
      described_class.unblinded(web_ctx(user), studies: [ study_a.id ], isolation: :snapshot) { nil }
    }.to raise_error(ArgumentError, /isolation/)
  end
end
