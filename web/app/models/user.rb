# frozen_string_literal: true

# 利用者（DS-01 2 章、DS-02）。試験横断で 1 人 1 行。削除しない
class User < ApplicationRecord
  SYSTEM_ID = 1
  # ログイン ID の形式（DDL 01 の users_login_format と同じ）。招待ではメールをそのままログイン ID にする（2026-12-04 決定）
  LOGIN_FORMAT = /\A[A-Za-z0-9][A-Za-z0-9._@-]{2,63}\z/
  EMAIL_FORMAT = /\A[^@\s]+@[^@\s]+\.[^@\s]+\z/
  VERIFICATION_METHODS = %w[staff_directory photo_id institution_letter other].freeze

  # パスワードは bcrypt（DS-02 4.1）。規則（長さ・文字種・履歴など）は Identity::PasswordPolicy で確かめる。
  # システム利用者はパスワードを持たないため、モデルの検証は使わない
  has_secure_password validations: false

  has_many :role_assignments, -> { where(revoked_at: nil) }, inverse_of: :user
  has_many :user_sessions
  has_many :mfa_credentials
  has_many :password_histories
  has_many :login_histories, class_name: "UserLoginHistory"

  def self.system = find(SYSTEM_ID)

  def self.find_by_login(login)
    return nil if login.blank?

    find_by("lower(login) = lower(?)", login.to_s)
  end

  # そのログイン ID をほかの人が使っているか（:login_taken）、前に使っていたか（:login_retired。URS-ESG-004。同じ人が前の ID に
  # 戻すのはよい）。使えるなら nil。大文字・小文字を区別しない（DB の users_login_lower・edc_users_login_guard と同じ）
  def self.login_conflict(login, except: nil)
    others = except ? where.not(id: except) : all
    return :login_taken if others.exists?([ "lower(login) = lower(?)", login.to_s ])

    history = UserLoginHistory.where("lower(login) = lower(?)", login.to_s)
    history = history.where.not(user_id: except) if except
    :login_retired if history.exists?
  end

  def system? = kind == "system"
  def human? = kind == "human"
  def active? = status == "active"
  def invited? = status == "invited"
  def disabled? = status == "disabled"
  def locked? = locked_at.present?

  def unlock_at = locked_at && (locked_at + Identity::Settings.auto_unlock_after)

  # パスワードの有効期限（DS-02 4.3）
  def password_expires_at = password_changed_at && (password_changed_at + Identity::Settings.password_max_age)
  def password_expired?(now = Time.current) = human? && password_expires_at.present? && now >= password_expires_at

  def display_name(locale = I18n.locale) = Localized.pick(name_ja, name_en, locale)
end
