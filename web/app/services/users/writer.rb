# frozen_string_literal: true

module Users
  # 利用者の一括の plan（Users::Plan）を書く（DS-02 9 章）。UAT の MCP の適用（ApplyBulk）と本番の申請の承認（ChangeRequests::Approve）
  # で同じ。既にある Db::Scope.write の中で、取り消し → 付与 → 本人確認待ちの順に書く。
  # 付与・取り消しは画面と同じ部品（Access::Grant・Access::Revoke）で、記録もそれぞれが残す（試験の区画）。
  # 新しい人はアカウント・付与を作らず本人確認待ち（pending_invitations）だけを残し、監査証跡 pending_invitation.create（試験の区画）
  module Writer
    module_function

    def apply!(ctx, plan, reason:, change_request: nil)
      study_id = plan.study.id
      plan.changes.each do |c|
        case c["kind"]
        when "revoke" then Access::Revoke.apply!(ctx, study: study_id, assignment: c["assignment_id"], reason:)
        when "grant" then Access::Grant.apply!(ctx, study: study_id, user: c["user_id"], role: c["role_id"], site_id: c["site_id"], reason:)
        when "invite" then invite!(study_id, c, reason:, change_request:)
        end
      end
    end

    def invite!(study_id, change, reason:, change_request:)
      row = PendingInvitation.create!(study_id:, email: change["email"], name_ja: change["name"], role_id: change["role_id"],
                                      site_id: change["site_id"], reason:, change_request_id: change_request&.id)
      row.reload # 作った人・経路・plan は DB のトリガが入れる
      Audit.record(action: "pending_invitation.create", study: study_id, target: row, target_ref: row.label,
                   new_value: { email: row.email, name_ja: row.name_ja, role: change["role"], site: change["site"],
                                plan_id: row.mcp_plan_id, change_request: change_request&.label }.compact,
                   reason:)
      row
    end

    # 同じ試験の利用者の一括を直列にする（plan の計算し直しと適用の間に別の一括が入らない）
    def lock_study!(study_id)
      ApplicationRecord.lease_connection.select_values("SELECT id FROM roles WHERE study_id = $1 ORDER BY id FOR UPDATE", "Users::Writer",
                                                       [ study_id ])
    end
  end
end
