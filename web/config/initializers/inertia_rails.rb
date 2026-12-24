# frozen_string_literal: true

# Inertia（画面は React・Mantine。2026-12-07 のユーザーの決定）。
# 版（version）はビルドした inertia.js のダイジェスト。作り直すと、開いている画面は次の遷移で全体を読み直す
InertiaRails.configure do |config|
  config.version = lambda {
    Rails.application.assets.load_path.find("inertia.js")&.digest.to_s
  }
  config.always_include_errors_hash = true
  config.use_script_element_for_initial_page = true
  # 臨床データを含む画面の状態をブラウザの履歴に平文で残さない（DS-05 10 章の「端末に残さない」）
  config.encrypt_history = true
  # 画面の枠（HTML）はコントローラによらず layouts/inertia.html.erb
  config.layout = "inertia"
end
