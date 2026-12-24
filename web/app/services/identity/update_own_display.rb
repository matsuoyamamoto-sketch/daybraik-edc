# frozen_string_literal: true

module Identity
  # 本人による表示の設定（言語・タイムゾーン）の変更（DS-01 9 章、DS-02 3.1。段階 20 の 20-6。2026-12-19 のユーザーの決定「本人だけ」）。
  # アカウントの画面から。言語は画面とメールの言語、タイムゾーンは日時の表示（記録は UTC のまま）。理由は求めず、メールも送らない
  # （本人の操作のため。氏名の変更と同じ）。監査証跡 user.update（変えた項目の前後）
  #
  #   Identity::UpdateOwnDisplay.call(ctx, locale:, time_zone:)  # => Result（value は利用者）
  class UpdateOwnDisplay < ApplicationService
    def initialize(ctx, locale:, time_zone:)
      super(ctx)
      @locale = locale.to_s.strip
      @time_zone = time_zone.to_s.strip
    end

    private

    def target_study_ids = []

    def authorize!
      raise ServiceError.new(:PERMISSION_DENIED) unless ctx.actor&.human? && ctx.channel == "web"
    end

    def validate!
      raise ServiceError.new(:INVALID_INPUT, I18n.t("account.errors.locale")) unless DisplaySettings::LOCALES.key?(@locale)
      raise ServiceError.new(:INVALID_INPUT, I18n.t("account.errors.time_zone")) unless DisplaySettings.time_zone?(@time_zone)
    end

    def perform
      user = User.lock.find(ctx.actor.id)
      old = { locale: user.locale, time_zone: user.time_zone }
      new = { locale: @locale, time_zone: @time_zone }
      changed = new.keys.reject { old[_1] == new[_1] }
      raise ServiceError.new(:STATE_CONFLICT, I18n.t("identity.admin.errors.no_change")) if changed.empty?

      user.update!(**new)
      Audit.record(action: "user.update", study: :global, target: user, target_ref: user.login,
                   old_value: old.slice(*changed), new_value: new.slice(*changed))
      user
    end
  end
end
