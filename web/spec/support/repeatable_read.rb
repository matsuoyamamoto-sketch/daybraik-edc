# frozen_string_literal: true

# 出力のワーカー（Exports::Build）は REPEATABLE READ のトランザクションで動く（DS-12 5 章）。RSpec は各例を 1 つのトランザクションで
# 囲むため、その例の最初の文で分離レベルを変える（BEGIN の後、ほかの文より前でなければ変えられない）。
# グループの先頭で include_context "repeatable read" とする（グループの before はテストのトランザクションの開始の後に動く）。
# Db::Scope.write(isolation: :repeatable_read) は外側の分離レベルを確かめる
RSpec.shared_context "repeatable read" do
  before { ApplicationRecord.lease_connection.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ") }
end
