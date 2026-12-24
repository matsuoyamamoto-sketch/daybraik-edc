# frozen_string_literal: true

require "rails_helper"

# 文の中の権限のコードを、ロールの画面と同じ権限の名前にする（2026-12-12 のユーザーの要望。DB のエラーの文を画面・MCP に返すとき）
RSpec.describe Access::PermissionText do
  it "コードを「権限の名前」の権限にし、前後の「権限」と空白をまとめる" do
    expect(described_class.humanize("施設の移動には試験の site.manage が要ります"))
      .to eq("施設の移動には試験の「参加施設を登録・変更し、症例の施設を移す」の権限が要ります")
    expect(described_class.humanize("症例の施設で rand.allocate の権限がありません")).to eq("症例の施設で「割付を実行する」の権限がありません")
    expect(described_class.humanize("利用者の管理には全体の権限 user.admin が要ります"))
      .to eq("利用者の管理には全体の「アカウントを管理する」の権限が要ります")
    expect(described_class.humanize("試験で rand.list_upload と rand.unblinded_view の権限が要ります"))
      .to eq("試験で「割付表を登録する」の権限と「割付群・割付表を見る（非盲検）」の権限が要ります")
  end

  it "長いコードを先に見て、コードでない語（plan_id・audit.read_global の一部など）は変えない" do
    expect(described_class.humanize("audit.read_global の権限が要ります")).to eq("「全体の監査証跡・アクセスログを見る」の権限が要ります")
    expect(described_class.humanize("edc.read と mcp.audit.reader は権限ではない")).to eq("edc.read と mcp.audit.reader は権限ではない")
    expect(described_class.humanize(nil)).to be_nil
  end

  it "DB のエラーの文は、権限の名前にして返す（Db::Errors）" do
    pg = instance_double(PG::Result)
    allow(pg).to receive(:error_field).with(PG::Result::PG_DIAG_SQLSTATE).and_return("42501")
    allow(pg).to receive(:error_field).with(PG::Result::PG_DIAG_MESSAGE_PRIMARY).and_return("SUBJECT_TRANSFER: 施設の移動には試験の site.manage が要ります")
    cause = Struct.new(:result).new(pg)
    error = ActiveRecord::StatementInvalid.new("x")
    allow(error).to receive(:cause).and_return(cause)
    converted = Db::Errors.service_error(error)
    expect(converted.code).to eq(:PERMISSION_DENIED)
    expect(converted.message).to eq("施設の移動には試験の「参加施設を登録・変更し、症例の施設を移す」の権限が要ります")
    expect(converted.details).to eq(reason_code: "SUBJECT_TRANSFER")
  end
end
