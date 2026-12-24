# frozen_string_literal: true

module Identity
  # 無効化に伴う後始末（管理者の無効化と、長期未使用の日次ジョブで共通）
  module Disabling
    module_function

    def after_disable!(user, now:)
      Sessions.end_all!(user, "disabled", now:)
      OauthRevocation.revoke_all!(user, reason: "disabled", now:)
      OneTimeToken::PURPOSES.each { OneTimeTokens.supersede!(user, purpose: _1, now:) }
    end
  end
end
