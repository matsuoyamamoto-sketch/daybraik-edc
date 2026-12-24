# frozen_string_literal: true

module Documents
  # 画面（Inertia の React の画面）を、コントローラの外（ワーカー）で HTML の文書にする。Documents::Pdf に渡して PDF にする
  # （アーカイブの CRF 見本・aCRF。DS-13 7.2。コントローラの PDF（StudyVersionsController#crf_sample）と同じレイアウト・スクリプト）。
  # 画面の文言は shared の messages と同じもの（InertiaPages::MESSAGE_SCOPES）を、指定の言語で渡す
  #
  #   html = InertiaDocument.html("StudyVersions/CrfSample", props, lang: "ja")
  #   Documents::Pdf.render(html, assets: InertiaDocument.assets, ready: "[data-crf-ready]")
  module InertiaDocument
    ASSETS = %w[inertia.js inertia.css].freeze

    module_function

    def html(component, props, lang:)
      I18n.with_locale(lang) do
        page = { component:, props: props.merge(messages: messages), url: "/", version: nil, encryptHistory: false, clearHistory: false }
        ApplicationController.render(template: "inertia", layout: "inertia", locals: { page: })
      end
    end

    def messages
      InertiaPages::MESSAGE_SCOPES.each_with_object(I18n.t("frontend").dup) { |scope, out| out[scope.to_sym] = I18n.t(scope) }
    end

    # 文書が読むスクリプトと CSS（URL のパス → ビルドしたファイル）
    def assets
      ASSETS.to_h do |name|
        asset = Rails.application.assets.load_path.find(name) or raise Pdf::Failed, "#{name} がありません（npm run build）"
        [ ApplicationController.helpers.asset_path(name), asset.path.to_s ]
      end
    end
  end
end
