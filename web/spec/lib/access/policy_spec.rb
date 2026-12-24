# frozen_string_literal: true

require "rails_helper"

# Access::Policy の判定表（DS-01 5.3 の 1〜4。5 の MCP のスコープ（環境 ∩ スコープ ∩ ロール）は spec/requests/mcp_spec.rb の「ツールの一覧」）
RSpec.describe Access::Policy do
  let!(:study) { create_study! }
  let!(:other_study) { create_study! }
  let!(:site_a) { create_site!(study) }
  let!(:site_b) { create_site!(study) }
  let(:crc_role) { create_role!(study, code: "CRC", permissions: %w[study.read data.view data.entry], site_scoped: true) }
  let(:dm_role) { create_role!(study, code: "DM", permissions: %w[study.read data.view query.raise]) }
  let(:user) { create_user! }

  def allowed?(permission, who: user, study: self.study, site: nil)
    described_class.allowed?(web_ctx(who), permission, study:, site:)
  end

  context "1. 利用者の状態", urs: "URS-USR-002" do
    before { grant!(user, dm_role) }

    it("有効な利用者は許可") { expect(allowed?("query.raise")).to be(true) }

    it "ロック中は拒否" do
      user.update!(locked_at: Time.current, lock_reason: "failed_attempts")
      expect(allowed?("query.raise")).to be(false)
    end

    it "無効化した利用者は拒否" do
      user.update!(status: "disabled", disabled_at: Time.current, disabled_reason: "admin")
      expect(allowed?("query.raise")).to be(false)
    end
  end

  context "2. 付与", urs: "URS-USR-002" do
    it("付与がなければ拒否") { expect(allowed?("study.read")).to be(false) }

    it "取り消した付与は拒否" do
      revoke!(grant!(user, dm_role))
      expect(allowed?("study.read")).to be(false)
    end

    it "別の試験の付与では許可しない（試験間の分離）", urs: "URS-SEC-006" do
      grant!(user, create_role!(other_study, code: "DM", permissions: %w[study.read query.raise]))
      expect(allowed?("query.raise", study: other_study)).to be(true)
      expect(allowed?("query.raise")).to be(false)
    end
  end

  context "3. ロールの権限", urs: "URS-USR-003" do
    before { grant!(user, dm_role) }

    it("ロールにない権限は拒否") { expect(allowed?("data.entry")).to be(false) }

    it "使用終了のロールは拒否" do
      setup_scope([ study.id ]) { Role.find(dm_role.id).update!(active: false) }
      expect(allowed?("query.raise")).to be(false)
    end
  end

  context "4. 施設", urs: "URS-USR-003" do
    before { grant!(user, crc_role, site_id: site_a) }

    it("付与の施設なら許可") { expect(allowed?("data.entry", site: site_a)).to be(true) }
    it("ほかの施設は拒否") { expect(allowed?("data.entry", site: site_b)).to be(false) }
    it("施設を持たない対象（試験の定義など）は、施設を限った付与でも許可（OI-A11）") { expect(allowed?("study.read")).to be(true) }

    it "全施設の付与（site_id が null）はどの施設でも許可" do
      grant!(user, dm_role)
      expect(allowed?("query.raise", site: site_b)).to be(true)
    end
  end

  context "全体の権限" do
    let(:admin_role) { create_global_role!(code: "USER_ADMIN", permissions: %w[user.admin]) }

    it "管理者権限の付与で、試験なしで判定する" do
      grant!(user, admin_role, study: nil)
      expect(described_class.allowed?(web_ctx(user), "user.admin")).to be(true)
      expect(described_class.allowed?(web_ctx(create_user!), "user.admin")).to be(false)
    end

    it "全体の権限に試験を付けたり、試験の権限を試験なしで判定したりすると誤り" do
      expect { described_class.allowed?(web_ctx(user), "user.admin", study:) }.to raise_error(ArgumentError)
      expect { described_class.allowed?(web_ctx(user), "data.entry") }.to raise_error(ArgumentError)
      expect { described_class.allowed?(web_ctx(user), "data.write", study:) }.to raise_error(ArgumentError, /知らない権限/)
    end
  end

  describe ".authorize!" do
    it "試験に付与がなければ NOT_FOUND（存在を推測させない）、あれば PERMISSION_DENIED（DS-01 3.2）" do
      expect { described_class.authorize!(web_ctx(user), "data.entry", study:) }
        .to raise_error(ServiceError) { expect(_1.code).to eq(:NOT_FOUND) }
      grant!(user, dm_role)
      expect { described_class.authorize!(web_ctx(user), "data.entry", study:) }
        .to raise_error(ServiceError) { expect(_1.code).to eq(:PERMISSION_DENIED) }
      expect(described_class.authorize!(web_ctx(user), "query.raise", study:)).to be(true)
    end
  end

  it "システム利用者には業務の権限がない" do
    expect(described_class.allowed?(RequestContext.system, "study.read", study:)).to be(false)
  end

  it "判定は要求の中でだけ覚える（取り消しは次の要求から効く）" do
    ra = grant!(user, dm_role)
    ctx = web_ctx(user)
    expect(described_class.allowed?(ctx, "query.raise", study:)).to be(true)
    revoke!(ra)
    expect(described_class.allowed?(ctx, "query.raise", study:)).to be(true)
    expect(described_class.allowed?(web_ctx(user), "query.raise", study:)).to be(false)
  end

  it "判定はビュー access_effective_permissions の行と一致する（棚卸しの出力と同じ規則）", urs: "URS-USR-008" do
    users = Array.new(4) { create_user! }
    grant!(users[0], dm_role)
    grant!(users[1], crc_role, site_id: site_a)
    revoke!(grant!(users[2], dm_role))
    users[3].update!(locked_at: Time.current, lock_reason: "failed_attempts")
    grant!(users[3], crc_role, site_id: site_b)

    view = setup_scope([ study.id ]) do
      ApplicationRecord.lease_connection.select_rows(<<~SQL.squish, "spec", [ study.id, "{#{users.map(&:id).join(',')}}" ])
        SELECT user_id, permission, site_id FROM access_effective_permissions WHERE study_id = $1 AND user_id = ANY ($2::bigint[])
      SQL
    end
    Access::Rules.permissions.reject { |_, scope| scope == "global" }.each_key do |perm|
      users.each do |u|
        [ nil, site_a, site_b ].each do |site|
          expected = view.any? { |uid, p, sid| uid == u.id && p == perm && (site.nil? || sid.nil? || sid == site) }
          expect(allowed?(perm, who: u, site:)).to eq(expected), "#{u.login} #{perm} 施設 #{site.inspect}"
        end
      end
    end
  end
end
