# frozen_string_literal: true

# 追記のみの表のモデル: 新しいレコードは保存できるが、保存した後（DB から読んだレコードも）は ActiveRecord から変えない
module AppendOnly
  extend ActiveSupport::Concern

  def readonly? = persisted?
end
