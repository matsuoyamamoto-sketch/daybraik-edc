# frozen_string_literal: true

module Identity
  # 電子署名の再認証（DS-02 8 章、Part 11 §11.200(a)(1)、URS-ESG-003・004）
  #
  #   Identity::Reauthenticate.call(ctx, session:, login:, password:)  # => Result（value は signature_reauths の ID）
  #   Identity::Reauthenticate.sign(ctx, session:, login:, password:) { |reauth_id| 署名の操作 }  # => Result（value はブロックの値）
  #
  # - そのセッションで最初の署名: ログイン ID とパスワード（id_password）。ログイン ID はセッションの本人と一致すること
  # - 同じセッションの 2 回目以降: パスワードだけ（password）。セッションが変われば最初と同じ
  # - 成功したら signature_reauths に 1 行（DB のトリガが本人・要求 ID・日時を入れ、最初の署名なら signature_auth_at を入れる）。
  #   署名の関数（DS-10）が本人・2 分以内・1 回だけ消費する
  # - 失敗はアクセスログ reauth_failure、ロックの回数に数える。5 回でロックし、セッションも終わる（details[:locked]）
  # 署名の画面（DS-10）は、送信と同じ要求の中でこれを呼び、成功したときだけ署名を実行する
  module Reauthenticate
    module_function

    def first_in_session?(session) = session.signature_auth_at.nil?

    # 署名の手順（電子署名・公開の承認・緊急キーオープン・キーオープンの申請と承認で同じ）: 再認証して、成功したときだけブロック
    # （再認証の記録の ID を受け取り、DB の署名の関数に渡す）を実行し、その値を Result.success にする。再認証の誤りはそのまま返す。
    # 再認証と署名の操作は別のトランザクション。入力の誤りで再認証を無駄にしないよう、呼ぶ側は確かめを先に済ませる
    def sign(ctx, session:, password:, login: nil)
      reauth = call(ctx, session:, login:, password:)
      return reauth unless reauth.success?

      Result.success(yield(reauth.value))
    end

    def call(ctx, session:, password:, login: nil)
      Db::Scope.write(ctx, studies: []) do
        now = Time.current
        user = User.lock.find(ctx.actor.id)
        current = UserSession.lock.find_by(id: session.id, user_id: user.id)
        result = if current.nil? || !current.active?
          Result.failure(:REAUTH_REQUIRED, I18n.t("errors.codes.REAUTH_REQUIRED"))
        else
          attempt(ctx, user, current, login, password.to_s, now)
        end
        Audit.flush!
        result
      end
    end

    def attempt(ctx, user, session, login, password, now)
      first = first_in_session?(session)
      login_ok = !first || login.to_s.strip.casecmp?(user.login)
      if login_ok && user.authenticate(password)
        user.update!(failed_attempts: 0) if user.failed_attempts.positive?
        reauth = SignatureReauth.create!(session_id: session.id, kind: first ? "id_password" : "password")
        Result.success(reauth.id)
      else
        Lockout.register_failure!(ctx, user, event: "reauth_failure", filters: { purpose: "signature" }, now:)
        Result.failure(:REAUTH_REQUIRED, I18n.t(first ? "identity.reauth.invalid_id_password" : "identity.reauth.invalid_password"),
                       { locked: user.locked? })
      end
    end
  end
end
