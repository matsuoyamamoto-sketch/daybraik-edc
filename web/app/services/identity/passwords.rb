# frozen_string_literal: true

module Identity
  # パスワードの保存（DS-02 4 章）。規則は呼ぶ側が PasswordPolicy で先に確かめる。
  # bcrypt で password_digest に入れ、password_changed_at を更新し、履歴（password_histories）に足す
  module Passwords
    module_function

    def set!(user, password, now: Time.current)
      user.password = password
      user.password_changed_at = now
      user.save!
      PasswordHistory.create!(user_id: user.id, password_digest: user.password_digest, created_at: now)
    end
  end
end
