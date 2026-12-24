# frozen_string_literal: true

module Identity
  # config/identity.yml（DS-02 2 章）
  module Settings
    ENV_LABELS = { "development" => "DEV", "test" => "TEST" }.freeze

    module_function

    def all = @all ||= Rails.application.config_for(:identity).freeze

    def password_min_length = all.fetch(:password_min_length)
    def password_max_length = all.fetch(:password_max_length)
    def password_min_classes = all.fetch(:password_min_classes)
    def password_history = all.fetch(:password_history)
    def password_min_age = all.fetch(:password_min_age_hours).hours
    def password_max_age = all.fetch(:password_max_age_days).days
    def password_expiry_notice_days = all.fetch(:password_expiry_notice_days)
    def personal_token_min_length = all.fetch(:personal_token_min_length)
    def common_passwords_file = Rails.root.join(all.fetch(:common_passwords_file))
    def common_passwords_sha256 = all.fetch(:common_passwords_sha256)
    def bcrypt_cost = all.fetch(:bcrypt_cost)
    def lockout_threshold = all.fetch(:lockout_threshold)
    def auto_unlock_after = all.fetch(:auto_unlock_minutes).minutes
    def pending_login_for = all.fetch(:pending_login_minutes).minutes
    def idle_timeout = all.fetch(:idle_timeout_minutes).minutes
    def idle_warning = all.fetch(:idle_warning_minutes).minutes
    def absolute_timeout = all.fetch(:absolute_timeout_hours).hours
    def last_seen_interval = all.fetch(:last_seen_interval_seconds).seconds
    def login_rate_per_ip = all.fetch(:login_rate_per_ip)
    def login_rate_per_login = all.fetch(:login_rate_per_login)
    def link_rate_per_ip = all.fetch(:link_rate_per_ip)
    def totp_drift_seconds = all.fetch(:totp_drift_steps) * ROTP::DEFAULT_INTERVAL
    def recovery_code_count = all.fetch(:recovery_code_count)
    def recovery_code_length = all.fetch(:recovery_code_length)
    def recovery_codes_low = all.fetch(:recovery_codes_low)
    def invitation_valid_for = all.fetch(:invitation_hours).hours
    def password_reset_valid_for = all.fetch(:password_reset_minutes).minutes
    def password_reset_per_hour = all.fetch(:password_reset_per_hour)
    def reset_verified_for = all.fetch(:reset_verified_minutes).minutes
    def inactivity_after = all.fetch(:inactivity_days).days
    def session_cookie = cookie_name(:session_cookie)
    def pending_cookie = cookie_name(:pending_cookie)
    def reset_cookie = cookie_name(:reset_cookie)
    def invitation_cookie = cookie_name(:invitation_cookie)

    # Cookie はポートで分かれないため、開発で 2 つ目の DB のサーバ（本番環境の edc_prodsim。DS-11 18 章）を同じホストで動かすと、
    # 互いのログインを消し合う（知らないセッションの Cookie は消すため）。開発だけ、DB の名前（EDC_DB_NAME）を Cookie の名前に付ける
    def cookie_name(key)
      name = all.fetch(key)
      db = ENV["EDC_DB_NAME"].to_s.gsub(/[^A-Za-z0-9_]/, "")
      Rails.env.development? && db.present? ? "#{name}_#{db}" : name
    end

    # 環境名（認証アプリの表示 EDC-<環境>）。本番・UAT は EDC_ENV_LABEL を必ず設定する（PROD / UAT）
    def env_label
      ENV.fetch("EDC_ENV_LABEL") { ENV_LABELS.fetch(Rails.env) { raise KeyError, "EDC_ENV_LABEL を設定してください" } }
    end

    def totp_issuer = "#{all.fetch(:totp_issuer)}-#{env_label}"

    # 復旧コードの HMAC の鍵（DS-02 5.1。本番は Secrets Manager の値を EDC_RECOVERY_CODE_KEY に 64 桁の 16 進で）。
    # 開発・テストは secret_key_base から導く
    def recovery_code_key
      @recovery_code_key ||= if (hex = ENV["EDC_RECOVERY_CODE_KEY"].presence)
        raise ArgumentError, "EDC_RECOVERY_CODE_KEY は 64 桁の 16 進です" unless hex.match?(/\A\h{64}\z/)

        [ hex ].pack("H*")
      elsif Rails.env.production?
        raise KeyError, "EDC_RECOVERY_CODE_KEY を設定してください"
      else
        Rails.application.key_generator.generate_key("edc/identity/recovery-codes", 32)
      end
    end
  end
end
