# frozen_string_literal: true

module Exports
  # DB の真（"t"）・JSON の true・画面の "true" を真とみる（出力の条件と依頼の値）
  module Truthy
    private

    def truthy(v) = v == true || v == "t" || v == "true"
  end
end
