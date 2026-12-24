# frozen_string_literal: true

require "rails_helper"

# すべての画面の応答に付ける守りのヘッダー（基本設計 3.5。OI-B34）: CSP（スクリプト・通信は自分のオリジンだけ）と、ブラウザの
# キャッシュに残さない印（no-store）。画面を足しても付くことを、既定の側で確かめる
RSpec.describe "応答のヘッダー", type: :request do
  let!(:world) { uat_study! }
  let(:study) { world[0] }
  let(:builder) { world[1] }
  let(:dm) { staff!(study, "DM") }

  before { https! }

  def sign_in(user)
    enroll_totp!(user) unless read_scope(study) { MfaCredential.exists?(user_id: user.id) }
    cookies[Identity::Settings.session_cookie] = start_session!(user)
  end

  def directives = response.headers["Content-Security-Policy"].split(";").to_h { |d| d.strip.split(" ", 2) }

  def expect_guarded(form_action: "'self'")
    expect(response.headers["Cache-Control"]).to eq("no-store")
    expect(directives).to eq(
      "default-src" => "'self'", "style-src" => "'self' 'unsafe-inline'", "img-src" => "'self' data:", "object-src" => "'none'",
      "base-uri" => "'none'", "form-action" => form_action, "frame-ancestors" => "'none'"
    )
  end

  it "ログインの後の画面と、画面の移動（Inertia の JSON）に付く" do
    sign_in(dm)
    [ root_path, study_path(study.id), subjects_path(study.id), account_path ].each do |path|
      get path
      expect(response).to have_http_status(:ok), path
      expect_guarded
    end
    get subjects_path(study.id), headers: { "X-Inertia" => "true", "X-Inertia-Version" => InertiaRails.configuration.version.to_s }
    expect(response.media_type).to eq("application/json")
    expect(response.headers["Cache-Control"]).to eq("no-store")
  end

  it "未ログインの転送・見つからない試験・ファイルのダウンロードにも付く" do
    get root_path
    expect(response).to have_http_status(:redirect)
    expect(response.headers["Cache-Control"]).to eq("no-store")

    sign_in(dm)
    get subjects_path(999_999)
    expect(response).to have_http_status(:not_found)
    expect(response.headers["Cache-Control"]).to eq("no-store")

    get queries_path(study.id, format: :csv)
    expect(response.media_type).to eq("text/csv")
    expect(response.headers["Cache-Control"]).to eq("no-store")
  end

  it "ログインの画面だけ、送信先に OAuth のリダイレクト先を足す" do
    get login_path
    expect_guarded(form_action: "'self'")
    oauth_app!
    get login_path
    expect_guarded(form_action: "'self' #{OauthApplication.where(active: true).sole.redirect_origin}")
    get forgot_password_path
    expect_guarded
  end
end
