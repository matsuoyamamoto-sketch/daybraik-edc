# frozen_string_literal: true

module Identity
  # 本人あての通知メールの宛先（DS-02 12 章。Notify に渡す値）
  module Recipient
    module_function

    def of(user) = { to: user.email, name: user.display_name(user.locale), locale: user.locale, time_zone: user.time_zone }
  end
end
