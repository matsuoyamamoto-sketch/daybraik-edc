# frozen_string_literal: true

module Access
  # テスト用の役をやめる（ふだんの権限に戻る。DS-01 5.7）
  #
  #   Access::TestRoleStop.call(ctx, session:, active:)   # active: Access::TestRole::Active（Authentication が確かめたもの）
  #
  # - ctx はテスト用の役を入れない本人の文脈。権限は問わない（ログイン中の本人がいつでも戻れる）。
  # - セッションから役を外す。役の行は残す（次に同じ施設・ロールを選べば使い回す）。
  # - 監査証跡 role_assignment.test_end（試験の区画。印は付けない）。
  class TestRoleStop < ApplicationService
    def initialize(ctx, session:, active:)
      super(ctx)
      @session = session
      @active = active
    end

    private

    def target_study_ids = [ @active.study_id ]

    def authorize!
      raise ArgumentError, "テスト用の役はふだんの文脈でやめます" if ctx.test_assignment_id
    end

    def perform
      UserSession.lock.find(@session.id).update!(test_assignment_id: nil)
      @session.test_assignment_id = nil
      Audit.record(action: "role_assignment.test_end", study: @active.study_id, target_type: "role_assignment", target_id: @active.id,
                   target_ref: "#{@active.study_oid}/#{ctx.actor.login}/#{@active.site_code}/#{@active.role_code}",
                   old_value: { site: @active.site_code, role: @active.role_code })
      nil
    end
  end
end
