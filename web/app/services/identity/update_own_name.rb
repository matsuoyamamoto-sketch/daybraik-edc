# frozen_string_literal: true

module Identity
  # 本人による氏名の変更（DS-02 3.1。2026-12-19 のユーザーの決定「管理者に加え、本人が氏名だけ」）。アカウントの画面から。
  # メール（とログイン ID）は利用者の管理者だけが変える（Identity::Admin::UpdateProfile）。理由は求めず、メールも送らない
  # （本人の操作のため）。監査証跡 user.update（変えた項目の前後）
  #
  #   Identity::UpdateOwnName.call(ctx, name_ja:, name_en:)  # => Result
  class UpdateOwnName < ApplicationService
    def initialize(ctx, name_ja:, name_en:)
      super(ctx)
      @name_ja = name_ja.to_s.strip
      @name_en = name_en.to_s.strip.presence
    end

    private

    def target_study_ids = []

    def authorize!
      raise ServiceError.new(:PERMISSION_DENIED) unless ctx.actor&.human? && ctx.channel == "web"
    end

    def validate!
      invalid!(:name_required) if @name_ja.empty?
      invalid!(:name_too_long) if [ @name_ja, @name_en.to_s ].any? { _1.length > Admin::UpdateProfile::NAME_MAX }
    end

    def invalid!(key)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("identity.admin.profile.errors.#{key}", max: Admin::UpdateProfile::NAME_MAX))
    end

    def perform
      user = User.lock.find(ctx.actor.id)
      old = { name_ja: user.name_ja, name_en: user.name_en }
      new = { name_ja: @name_ja, name_en: @name_en }
      changed = new.keys.reject { old[_1] == new[_1] }
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.admin.errors.no_change")) if changed.empty?

      user.update!(**new)
      Audit.record(action: "user.update", study: :global, target: user, target_ref: user.login,
                   old_value: old.slice(*changed), new_value: new.slice(*changed))
      user
    end
  end
end
