# frozen_string_literal: true

# サービスの業務上のエラー（DS-01 3.2）。サービスの骨格が Result.failure に変える
class ServiceError < StandardError
  CODES = %i[UNAUTHENTICATED PERMISSION_DENIED NOT_FOUND INVALID_INPUT REASON_REQUIRED STATE_CONFLICT STALE_OBJECT
             SOD_VIOLATION REAUTH_REQUIRED RATE_LIMITED INTERNAL].freeze

  attr_reader :code, :details

  def initialize(code, message = nil, details = {})
    raise ArgumentError, "知らないエラーコードです: #{code}" unless CODES.include?(code)

    @code = code
    @details = details
    super(message || I18n.t("errors.codes.#{code}"))
  end
end
