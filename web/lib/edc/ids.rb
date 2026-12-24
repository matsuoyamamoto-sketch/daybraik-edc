# frozen_string_literal: true

require "ulid"

module Edc
  # 外部に見せる ID: 接頭辞＋ULID（DS-01 9 章）。形式は ^<接頭辞>_[0-9A-Z]{26}$
  module Ids
    FORMAT = /\A[a-z]+_[0-9A-Z]{26}\z/

    module_function

    def request_id = "req_#{ULID.generate}"
    def plan_id = "pln_#{ULID.generate}"
    def valid?(id, prefix) = id.is_a?(String) && id.start_with?("#{prefix}_") && id.match?(FORMAT)
  end
end
