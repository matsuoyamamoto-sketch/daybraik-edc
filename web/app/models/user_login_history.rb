# frozen_string_literal: true

# 前のログイン ID（DS-02 3.1。2026-12-19）。メールの変更でログイン ID が変わったときに、DB のトリガ（edc_users_login_guard）だけが
# 書く。アプリは読むだけ（ほかの人に使わせないことの確かめと、利用者の管理の画面の表示）
class UserLoginHistory < ApplicationRecord
  self.table_name = "user_login_history"

  belongs_to :user

  def readonly? = true
end
