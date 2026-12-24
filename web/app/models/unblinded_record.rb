# frozen_string_literal: true

# 非盲検の接続（DB ロール edc_unblinded。config/database.yml の unblinded。DS-09 3 章・6 章）。
# モデルは持たない（非盲検の表は SQL で読む）。接続は Db::Scope.unblinded だけが使う
class UnblindedRecord < ActiveRecord::Base
  self.abstract_class = true

  connects_to database: { writing: :unblinded }
end
