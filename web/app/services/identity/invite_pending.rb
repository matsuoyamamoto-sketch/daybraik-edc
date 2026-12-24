# frozen_string_literal: true

module Identity
  # 本人確認待ちの招待を、本人確認を記録して招待する（DS-02 9.2。2026-12-19 のユーザーの決定）。試験の利用者の画面から
  #
  #   Identity::InvitePending.call(ctx, study:, pending:, name_ja:, name_en: nil, locale: "ja", verification_method:, verification_note: nil)
  #   # => Result（value は { user:, invited: true/false, pending: }）
  #
  # - 権限: 試験の user.manage。施設を限った付与（標準では PI）は、その施設の施設単位のロールの行だけ（ほかの行はないものとして扱う）。
  # - 画面の招待と同じ処理（Identity::Invite）で、アカウント・本人確認・付与を作り招待メールを送る（登録済みのメールなら付与だけ）。
  #   氏名・英字の氏名・言語は画面で直せる。理由は AI の plan の理由（本人確認待ちの番号を添える）。
  # - 行に招待した印を付け（決めた人・日時は DB）、監査証跡 pending_invitation.invite（試験の区画）
  class InvitePending < ApplicationService
    def initialize(ctx, study:, pending:, name_ja:, verification_method:, name_en: nil, locale: "ja", verification_note: nil)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @pending_id = Integer(pending.respond_to?(:id) ? pending.id : pending, exception: false) || 0
      @invite = { name_ja:, name_en:, locale:, verification_method:, verification_note: }
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "user.manage", study: @study_id)

    def perform
      row = PendingInvitations.find!(ctx, @study_id, @pending_id)
      result = Invite.apply!(ctx, study: @study_id, email: row.email, role: row.role_id, site_id: row.site_id,
                                  reason: "#{row.reason}（#{row.label}）", **@invite)
      row.update!(status: "invited", user_id: result[:user].id)
      Audit.record(action: "pending_invitation.invite", study: @study_id, target: row, target_ref: row.label,
                   old_value: { status: "pending" }, new_value: { status: "invited", user: result[:user].login, invited: result[:invited] })
      result.merge(pending: row)
    end
  end
end
