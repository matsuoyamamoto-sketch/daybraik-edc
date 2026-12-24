# frozen_string_literal: true

# アクセストークンとリフレッシュトークン（DS-02 11.3）。ハッシュで保存する。
# どの行も認可の単位（family）に属する。family は Oauth::TokensController が要求ごとに決め（Current.oauth_family）、
# 作るときに Identity::OauthGrants が割り当てる（認可コードの交換なら新しい family、リフレッシュなら元の family）
class OauthAccessToken < ApplicationRecord
  self.table_name = "oauth_access_tokens"
  include ::Doorkeeper::Orm::ActiveRecord::Mixins::AccessToken

  belongs_to :family, class_name: "OauthGrantFamily"

  before_validation :assign_family, on: :create

  # リフレッシュトークンの回転は厳密に行う（DS-02 11.4、11.5）: リフレッシュのとき古いリフレッシュトークンを行ロックの中で
  # すぐ失効させ、失効済みのものが再び使われたら認可ごと失効させる（refresh_reuse）。
  # Doorkeeper は列 previous_refresh_token があると「新しいトークンが使われるまで古いものも有効」にするため、ここで止める
  # （その列は使わず、既定の空のまま）
  def self.refresh_token_revoked_on_use? = false

  def expires_at = created_at + expires_in.seconds
  def scope_list = scopes.to_a.map(&:to_s)

  private

  def assign_family
    self.family ||= Identity::OauthGrants.family_for_new_token!(self)
  end
end
