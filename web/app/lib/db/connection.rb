# frozen_string_literal: true

module Db
  # 主 DB の接続（ApplicationRecord.lease_connection）を conn で使う。クラスは include、module_function のモジュールは extend する
  module Connection
    private

    def conn = ApplicationRecord.lease_connection
  end
end
