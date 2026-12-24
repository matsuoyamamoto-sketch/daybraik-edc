# frozen_string_literal: true

# パスワードのハッシュの履歴（DS-02 4.2。再利用の禁止に直近 5 件を使う。行は消さない）
class PasswordHistory < ApplicationRecord
  belongs_to :user
end
