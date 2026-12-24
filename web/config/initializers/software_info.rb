# frozen_string_literal: true

# 版・ソースの入手先の設定の誤りは、画面を開いたときでなく起動のときに見つける（SoftwareInfo）
Rails.application.config.after_initialize { SoftwareInfo.props }
