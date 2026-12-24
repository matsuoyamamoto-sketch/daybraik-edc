# frozen_string_literal: true

module Identity
  # パスワードの規則（DS-02 2 章、URS-SEC-004）
  #
  #   Identity::PasswordPolicy.violations(password, user:, enforce_min_age: false)  # => [:length, :classes, ...]
  #   Identity::PasswordPolicy.check!(...)   # 違反があれば ServiceError（INVALID_INPUT、details の violations に一覧）
  #
  # - 長さ 12〜64 文字、ASCII の表示可能文字と空白だけ、4 種のうち 3 種以上
  # - 禁止語: ログイン ID・メールの @ の前・氏名（英字）を含むもの（大文字・小文字を区別しない）、よく使われるパスワード
  # - 直近 5 回（今のパスワードを含む）と同じものは使えない（bcrypt で照合）
  # - 最短の使用期間 24 時間（本人の変更だけ。enforce_min_age: true）
  module PasswordPolicy
    ALLOWED = /\A[\x20-\x7E]*\z/
    CLASSES = [ /[A-Z]/, /[a-z]/, /[0-9]/, /[^A-Za-z0-9]/ ].freeze
    ORDER = %i[length characters classes personal common reused min_age].freeze

    module_function

    def violations(password, user:, enforce_min_age: false, now: Time.current)
      pw = password.to_s
      found = []
      found << :length unless pw.length.between?(Settings.password_min_length, Settings.password_max_length)
      found << :characters unless pw.match?(ALLOWED)
      found << :classes if CLASSES.count { pw.match?(_1) } < Settings.password_min_classes
      found << :personal if personal?(pw, user)
      found << :common if CommonPasswords.include?(pw)
      found << :reused if found.empty? && reused?(pw, user) # bcrypt の照合は重いため、ほかに違反がなければ
      found << :min_age if enforce_min_age && too_soon?(user, now)
      found
    end

    def check!(password, user:, enforce_min_age: false, now: Time.current)
      found = violations(password, user:, enforce_min_age:, now:)
      return if found.empty?

      raise ServiceError.new(:INVALID_INPUT, messages(found).join(" "), { violations: found })
    end

    def messages(found)
      found.map do |key|
        I18n.t("identity.password_policy.#{key}", min: Settings.password_min_length, max: Settings.password_max_length,
                                                   classes: Settings.password_min_classes,
                                                   history: Settings.password_history,
                                                   hours: Settings.password_min_age.in_hours.to_i)
      end
    end

    # 画面に出す規則の説明
    def rules_text = I18n.t("identity.password_policy.rules", min: Settings.password_min_length,
                                                               max: Settings.password_max_length,
                                                               classes: Settings.password_min_classes,
                                                               history: Settings.password_history)

    def personal?(password, user)
      down = password.downcase
      personal_tokens(user).any? { down.include?(_1) }
    end

    # ログイン ID・メールの @ の前・氏名（英字）と、それを記号で区切った語（4 文字以上）
    def personal_tokens(user)
      min = Settings.personal_token_min_length
      whole = [ user.login, user.email.to_s.split("@").first, user.name_en ].compact.map { _1.downcase.strip }
      parts = whole.flat_map { _1.split(/[^a-z0-9]+/) }.select { _1.length >= [ min, 4 ].max }
      (whole.select { _1.length >= min } + parts).uniq
    end

    def reused?(password, user)
      digests = PasswordHistory.where(user_id: user.id).order(created_at: :desc, id: :desc)
                               .limit(Settings.password_history).pluck(:password_digest)
      digests.unshift(user.password_digest_was || user.password_digest)
      digests.compact.uniq.any? { BCrypt::Password.new(_1).is_password?(password) }
    end

    def too_soon?(user, now)
      user.password_changed_at.present? && user.password_changed_at > now - Settings.password_min_age
    end
  end
end
