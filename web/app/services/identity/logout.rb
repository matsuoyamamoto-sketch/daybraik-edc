# frozen_string_literal: true

module Identity
  # ログアウト（DS-02 7.2）。セッションを終了し、アクセスログ logout
  module Logout
    module_function

    def call(ctx, session:, now: Time.current)
      return if session.nil?

      Db::Scope.write(ctx, studies: []) do
        s = UserSession.lock.find_by(id: session.id)
        next unless s&.active?

        s.end!("logout", now:)
        AccessLog.write(ctx, event: "logout", actor: s.user)
      end
    end
  end
end
