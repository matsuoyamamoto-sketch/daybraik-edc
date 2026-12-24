# frozen_string_literal: true

require "rails_helper"

# サービスの骨格（DS-01 3.1）
RSpec.describe ApplicationService do
  let!(:study) { create_study! }
  let(:user) { create_user! }

  before { grant!(user, create_role!(study, code: "LEAD", permissions: %w[study.read study.lifecycle])) }

  # 試験名を変えるだけの試しのサービス
  let(:service_class) do
    Class.new(ApplicationService) do
      def initialize(ctx, study_id:, name:, audit: true, fail_with: nil)
        super(ctx)
        @study_id, @name, @audit, @fail_with = study_id, name, audit, fail_with
      end

      private

      def target_study_ids = [ @study_id ]
      def authorize! = Access::Policy.authorize!(ctx, "study.lifecycle", study: @study_id)

      def perform
        study = Study.find(@study_id)
        study.update!(name_ja: @name)
        Audit.record(action: "study.update", study:, target: study, new_value: { name_ja: @name }) if @audit
        raise ServiceError.new(@fail_with) if @fail_with

        study.name_ja
      end
    end
  end

  def name_now = Db::Scope.read(web_ctx(user), studies: [ study.id ]) { Study.find(study.id).name_ja }

  it "権限 → 変更 → 監査証跡を同じトランザクションで行い、Result.success を返す", urs: "URS-AUD-001" do
    ctx = web_ctx(user)
    result = service_class.call(ctx, study_id: study.id, name: "新しい名前")
    expect(result).to be_success
    expect(result.value).to eq("新しい名前")
    expect(audit_events(study.id, request_id: ctx.request_id).map(&:action)).to eq([ "study.update" ])
  end

  it "監査証跡を記録しない変更系サービスはエラーにして取り消す（書き忘れの検出）", urs: "URS-AUD-001" do
    expect { service_class.call(web_ctx(user), study_id: study.id, name: "記録なし", audit: false) }
      .to raise_error(ApplicationService::MissingAudit)
    expect(name_now).not_to eq("記録なし")
  end

  it "業務上のエラーは取り消して Result.failure にする" do
    result = service_class.call(web_ctx(user), study_id: study.id, name: "途中で失敗", fail_with: :STATE_CONFLICT)
    expect(result).to be_failure
    expect(result.code).to eq(:STATE_CONFLICT)
    expect(name_now).not_to eq("途中で失敗")
    expect(audit_events(study.id)).to be_empty
  end

  it "権限がなければ変更しない", urs: "URS-USR-003" do
    reader = create_user!
    grant!(reader, create_role!(study, code: "READER", permissions: %w[study.read]))
    result = service_class.call(web_ctx(reader), study_id: study.id, name: "権限なし")
    expect(result.code).to eq(:PERMISSION_DENIED)
    expect(name_now).not_to eq("権限なし")
  end
end
