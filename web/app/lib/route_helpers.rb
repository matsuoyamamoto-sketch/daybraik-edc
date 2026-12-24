# frozen_string_literal: true

# 画面の URL（Rails.application.routes.url_helpers）を url_helpers で使う（画面に渡す値を組み立てる部品が include する）
module RouteHelpers
  private

  def url_helpers = Rails.application.routes.url_helpers
end
