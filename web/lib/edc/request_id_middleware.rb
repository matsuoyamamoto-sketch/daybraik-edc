# frozen_string_literal: true

module Edc
  # 要求ごとに req_ ＋ ULID を採番し、X-Request-Id に入れる（DS-01 2 章）。
  # 利用者が送ってきた X-Request-Id は使わない（記録の ID を外から決めさせない）。
  # この後の ActionDispatch::RequestId がこの値を request.request_id と応答ヘッダに使う。
  class RequestIdMiddleware
    def initialize(app)
      @app = app
    end

    def call(env)
      env["HTTP_X_REQUEST_ID"] = Ids.request_id
      @app.call(env)
    end
  end
end
