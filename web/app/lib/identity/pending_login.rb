# frozen_string_literal: true

module Identity
  # パスワードが合った後、2 段目が済むまでの仮の状態（DS-02 6.1）。暗号化 Cookie に入れる。セッションは作らない。
  # enroll: 多要素認証のリセットの後で、TOTP の確認の代わりに登録を行う（DS-02 5.3）
  PendingLogin = Data.define(:user_id, :expires_at, :enroll) do
    def self.from_cookie(value)
      return nil unless value.is_a?(Hash) && value["uid"].is_a?(Integer) && value["exp"].is_a?(Integer)

      new(user_id: value["uid"], expires_at: Time.zone.at(value["exp"]), enroll: value["enr"] == true)
    end

    def initialize(user_id:, expires_at:, enroll: false) = super

    def to_cookie = { "uid" => user_id, "exp" => expires_at.to_i, "enr" => enroll }
    def expired?(now = Time.current) = now >= expires_at
  end
end
