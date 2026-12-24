# frozen_string_literal: true

# 署名の再認証の成功（DS-02 8 章、DS-10 4.5）。照合はアプリ、利用者・日時・要求 ID は DB のトリガが付ける。
# 署名の関数が本人・2 分以内・1 回だけ消費する
class SignatureReauth < ApplicationRecord
  KINDS = %w[id_password password].freeze

  belongs_to :user, optional: true # 利用者は DB のトリガが入れる
  belongs_to :user_session, foreign_key: :session_id
end
