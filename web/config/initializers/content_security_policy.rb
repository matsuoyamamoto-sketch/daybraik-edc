# frozen_string_literal: true

# すべての画面の CSP（基本設計 3.5。リスクアセスメント R04、OI-B34）。読み込み・送信・通信は自分のオリジンだけ。
#
# - スクリプトは inline・eval を許さない（default-src の 'self' が効く）。Inertia の最初の値の script 要素は JSON で、実行されないので通る
# - style は inline を許す（Mantine は style 要素と style 属性を使う）
# - img の data: は、ビルドした CSS の中のアイコン（SVG）のため
# - form-action に OAuth のリダイレクト先を足すのは、ログインと同意の画面だけ（SessionsController・Oauth::AuthorizationsController）
# - 割付のシミュレーションの報告は、より厳しい CSP を自分で付ける（RandomizationUnblindedController）
Rails.application.configure do
  config.content_security_policy do |policy|
    policy.default_src     :self
    policy.style_src       :self, :unsafe_inline
    policy.img_src         :self, :data
    policy.object_src      :none
    policy.base_uri        :none
    policy.form_action     :self
    policy.frame_ancestors :none
  end
end
