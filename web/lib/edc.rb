# frozen_string_literal: true

# EDC の共通の部品（Rails の自動読み込みの外。config/application.rb が起動の前に読み込む）
module Edc
end

require_relative "edc/ids"
require_relative "edc/request_id_middleware"
require_relative "edc/ddl"
require_relative "edc/signal_safe_zlib"
