# frozen_string_literal: true

# 認可コード（DS-02 11.3）。ハッシュで保存し、60 秒・1 回だけ。PKCE（S256）と resource（RFC 8707）を持つ
class OauthAccessGrant < ApplicationRecord
  self.table_name = "oauth_access_grants"
  include ::Doorkeeper::Orm::ActiveRecord::Mixins::AccessGrant
end
