# frozen_string_literal: true

require "rails_helper"

# 利用者情報の変更（氏名・メール。DS-02 3.1。段階 17 の 17-3。2026-12-19 のユーザーの決定）:
# 利用者の管理者（user.admin）が氏名とメールを理由付きで変える。メールを変えるとログイン ID も新しいメール（小文字）に変わり、前の ID は
# ほかの人に使わせない。すぐに変え、変更前と変更後の両方のアドレスに知らせる。招待中の人は新しいアドレスに招待を送り直す。
# 本人はアカウントの画面で氏名と表示の設定（言語・タイムゾーン。段階 20 の 20-6）を変える
RSpec.describe "利用者情報の変更", type: :request do
  let(:admin) { create_admin! }
  let(:user) { create_user!(name_en: "Taro User") }
  let!(:roles) { sync_global_roles! }

  before do
    https!
    ActionMailer::Base.deliveries.clear
  end

  def sign_in(who)
    enroll_totp!(who)
    cookies[Identity::Settings.session_cookie] = start_session!(who)
  end

  def change(target, **params)
    post admin_user_profile_path(target), params: { name_ja: target.name_ja, name_en: target.name_en.to_s, email: target.email,
                                                     reason: "本人から届け出" }.merge(params)
  end

  def updates(target)
    audit_events(Study::GLOBAL_ID).select { _1.action == "user.update" && _1.target_id == target.id }
  end

  def password_step(login) = Identity::PasswordStep.call(anon_ctx, login:, password: EdcFactory::PASSWORD)

  it "管理者: 氏名だけを変える。監査証跡に変えた項目の前後、今のアドレスに知らせる。ログイン ID は変わらない",
     urs: %w[URS-USR-003 URS-ESG-004] do
    sign_in(admin)
    old_login = user.login
    change(user, name_ja: " 鈴木 太郎 ", name_en: "")
    expect(response).to redirect_to(admin_user_path(user))
    expect(flash[:notice]).to eq("利用者情報を変えました。本人に知らせました。")
    expect(user.reload).to have_attributes(name_ja: "鈴木 太郎", name_en: nil, login: old_login)
    event = updates(user).sole
    expect(event).to have_attributes(reason: "本人から届け出", actor_id: admin.id, target_ref: old_login)
    expect(event.old_value).to eq("name_ja" => "利用者 #{old_login}", "name_en" => "Taro User")
    expect(event.new_value).to eq("name_ja" => "鈴木 太郎", "name_en" => nil)
    mail = sent_mails.sole
    expect(mail).to include(to: user.email, subject: "[EDC] 利用者情報が変わりました")
    expect(mail[:body]).to include("「鈴木 太郎」")
    expect(UserLoginHistory.where(user_id: user.id)).to be_empty

    # 変わったところがなければ断る。理由は必須、自分自身には行えない、user.admin が要る
    change(user.reload)
    expect(flash[:alert]).to eq("変わったところがありません。")
    change(user, name_ja: "別の名前", reason: "")
    expect(flash[:alert]).to eq("変更の理由を入力してください。")
    change(admin, name_ja: "管理者の別名")
    expect(flash[:alert]).to eq("自分自身には行えません。")
    change(user, name_ja: "")
    expect(flash[:alert]).to eq("氏名を入力してください。")
    change(user, email: "no-at-mark")
    expect(flash[:alert]).to eq("メールアドレスの形式が違います。")
    get admin_user_path(admin)
    expect(inertia.props[:profile][:url]).to be_nil
    sign_in(user)
    change(create_user!, name_ja: "別の名前")
    expect(response).to have_http_status(:forbidden)
  end

  it "管理者: メールを変えるとログイン ID も新しいメール（小文字）に。前の ID は残し、両方のアドレスに知らせる",
     urs: %w[URS-USR-003 URS-ESG-004] do
    sign_in(admin)
    old = { login: user.login, email: user.email }
    change(user, email: "Taro.New@Example.org")
    expect(flash[:notice]).to eq("利用者情報を変えました。ログイン ID は taro.new@example.org になりました。変更前と変更後の両方のアドレスに知らせました。")
    expect(user.reload).to have_attributes(email: "Taro.New@Example.org", login: "taro.new@example.org", status: "active")
    expect(UserLoginHistory.where(user_id: user.id).pluck(:login, :replaced_by)).to eq([ [ old[:login], admin.id ] ])
    event = updates(user).sole
    expect(event.old_value).to eq("login" => old[:login], "email" => old[:email])
    expect(event.new_value).to eq("login" => "taro.new@example.org", "email" => "Taro.New@Example.org")

    mails = sent_mails.index_by { _1[:to] }
    expect(mails.keys).to contain_exactly(old[:email], "Taro.New@Example.org")
    expect(mails[old[:email]][:subject]).to eq("[EDC] メールアドレスが変わりました")
    expect(mails[old[:email]][:body]).to include(old[:login])
    expect(mails[old[:email]][:body]).not_to include("taro.new@example.org") # 前のアドレスには新しいアドレスを書かない
    expect(mails["Taro.New@Example.org"][:subject]).to eq("[EDC] メールアドレスとログイン ID が変わりました")
    expect(mails["Taro.New@Example.org"][:body]).to include("taro.new@example.org", old[:login])

    # 前の ID ではログインできず、新しい ID（大文字・小文字を問わない）でログインする。パスワードと多要素認証はそのまま
    expect(password_step(old[:login]).code).to eq(:UNAUTHENTICATED)
    expect(password_step("TARO.NEW@example.org")).to be_success

    get admin_user_path(user)
    expect(inertia.props[:previous_logins].map { _1[:login] }).to eq([ old[:login] ])
    expect(inertia.props[:profile]).to include(login: "taro.new@example.org", email: "Taro.New@Example.org")
  end

  it "管理者: 招待中の人のメールを変えると、前の招待のリンクを使えなくし、新しいアドレスに招待を送り直す", urs: %w[URS-USR-001 URS-USR-003] do
    sign_in(admin)
    post admin_users_path, params: { email: "invitee@example.org", name_ja: "招待 花子", locale: "ja",
                                     role_ids: [ roles.fetch("AUDIT_GLOBAL").id ], verification_method: "staff_directory", reason: "監査の担当" }
    invited = User.find_by_login("invitee@example.org")
    first = token_in(sent_mails.find { _1[:subject] == "[EDC] アカウントの招待" })
    ActionMailer::Base.deliveries.clear

    change(invited, email: "invitee.new@example.org")
    expect(flash[:notice]).to eq("利用者情報を変えました。ログイン ID は invitee.new@example.org になりました。前の招待のリンクは使えなくなり、新しいアドレスに招待を送り直しました。")
    mails = sent_mails.index_by { _1[:to] }
    expect(mails.transform_values { _1[:subject] }).to eq("invitee@example.org" => "[EDC] メールアドレスが変わりました",
                                                          "invitee.new@example.org" => "[EDC] アカウントの招待")
    expect(mails["invitee.new@example.org"][:body]).to include("ログイン ID は invitee.new@example.org です")
    expect(Identity::Invitation.state(anon_ctx, token: first)).to be_nil
    expect(Identity::Invitation.state(anon_ctx, token: token_in(mails["invitee.new@example.org"]))[:user].id).to eq(invited.id)
    expect(audit_events(Study::GLOBAL_ID).select { _1.target_id == invited.id }.map(&:action).last(2)).to eq(%w[user.update user.invite])
  end

  it "前のログイン ID とメールは、ほかの人には使わせない（同じ人は戻せる）。招待でも断る", urs: "URS-ESG-004" do
    sign_in(admin)
    other = create_user!
    old_login = user.login
    change(other, email: user.email.upcase)
    expect(flash[:alert]).to eq("このメールアドレスはほかの利用者が使っています。")
    expect(User.login_conflict(user.login.upcase)).to eq(:login_taken)
    expect(User.login_conflict(user.login, except: user.id)).to be_nil

    change(user, email: "moved@example.org")
    change(user.reload, email: "moved.again@example.org")
    expect(UserLoginHistory.where(user_id: user.id).order(:id).pluck(:login)).to eq([ old_login, "moved@example.org" ])

    retired = "このメールアドレスと同じログイン ID はほかの利用者が前に使っていたため、使えません（ログイン ID は再利用しません）。"
    change(other, email: "Moved@Example.org")
    expect(flash[:alert]).to eq(retired)
    expect(other.reload.email).not_to eq("Moved@Example.org")
    post admin_users_path, params: { email: "MOVED@example.org", name_ja: "新しい人", locale: "ja",
                                     role_ids: [ roles.fetch("AUDIT_GLOBAL").id ], verification_method: "staff_directory", reason: "監査の担当" }
    expect(flash[:alert]).to eq("#{retired}管理者に相談してください。")
    expect(User.where("lower(email) = ?", "moved@example.org")).to be_empty

    # 同じ人は前の ID に戻せる（戻す前の ID も残る）
    change(user.reload, email: "moved@example.org")
    expect(user.reload.login).to eq("moved@example.org")
    expect(UserLoginHistory.where(user_id: user.id).order(:id).pluck(:login)).to eq([ old_login, "moved@example.org", "moved.again@example.org" ])
  end

  it "本人: アカウントの画面で氏名だけを変える（理由なし・メールなし）。メールは変えられない", urs: "URS-USR-003" do
    sign_in(user)
    get account_path
    expect(inertia.props[:account]).to include(name_ja: user.name_ja, name_en: "Taro User")
    post account_name_path, params: { name_ja: "本人 太郎", name_en: " ", email: "self.change@example.org" }
    expect(response).to redirect_to(account_path)
    expect(flash[:notice]).to eq("氏名を変えました。")
    expect(user.reload).to have_attributes(name_ja: "本人 太郎", name_en: nil, email: "#{user.login}@example.org")
    event = updates(user).sole
    expect(event).to have_attributes(actor_id: user.id, reason: nil)
    expect(event.new_value).to eq("name_ja" => "本人 太郎", "name_en" => nil)
    expect(sent_mails).to be_empty

    post account_name_path, params: { name_ja: "", name_en: "" }
    expect(flash[:alert]).to eq("氏名を入力してください。")
    post account_name_path, params: { name_ja: "あ" * 101 }
    expect(flash[:alert]).to eq("氏名は 100 文字までです。")
    post account_name_path, params: { name_ja: "本人 太郎", name_en: "" }
    expect(flash[:alert]).to eq("変わったところがありません。")
  end

  it "本人: アカウントの画面で表示の設定（言語・タイムゾーン）を変える（理由なし・メールなし）。次の画面からその言語・タイムゾーンになり、" \
     "利用者の管理者の詳細は見るだけ（段階 20 の 20-6）", urs: %w[URS-I18N-001 URS-I18N-002] do
    sign_in(user)
    get account_path
    expect(inertia.props[:account]).to include(locale: "ja", time_zone: "Asia/Tokyo", locale_label: "日本語", time_zone_label: "Asia/Tokyo（UTC+09:00）")
    expect(inertia.props[:display][:locales].pluck(:value)).to eq(%w[ja en])
    zones = inertia.props[:display][:time_zones].index_by { _1[:value] }
    expect(zones.keys).to include("UTC", "Asia/Tokyo", "America/New_York", "Europe/London")
    expect(zones.keys).not_to include("Japan", "US/Eastern") # 地域名だけ（古い別名は出さない）
    expect(zones.keys).to eq(zones.keys.sort)
    expect(zones["Asia/Tokyo"][:label]).to eq("Asia/Tokyo（UTC+09:00）")
    expect(zones["America/New_York"][:label]).to match(/\AAmerica\/New_York（UTC-0[45]:00）\z/) # 夏時間は今の差

    post account_display_path, params: { locale: "en", time_zone: "America/New_York" }
    expect(response).to redirect_to(account_path)
    expect(flash[:notice]).to eq("Your display settings were changed.") # 変えた後の言語で
    expect(user.reload).to have_attributes(locale: "en", time_zone: "America/New_York")
    event = updates(user).sole
    expect(event).to have_attributes(actor_id: user.id, reason: nil)
    expect(event.old_value).to eq("locale" => "ja", "time_zone" => "Asia/Tokyo")
    expect(event.new_value).to eq("locale" => "en", "time_zone" => "America/New_York")
    expect(sent_mails).to be_empty

    # 次の画面から英語で、日時は New York の時刻（記録は UTC のまま）
    get account_path
    expect(inertia.props[:app]).to include(locale: "en")
    expect(inertia.props[:account][:time_zone_label]).to match(%r{\AAmerica/New_York \(UTC-0[45]:00\)\z})
    expires = user.password_expires_at
    expect(inertia.props[:account][:password_expires_at]).to eq(expires.in_time_zone("America/New_York").strftime("%Y-%m-%d %H:%M %Z"))
    expect(ApplicationRecord.lease_connection.select_value("SHOW TimeZone")).to eq("UTC") # DB の日時は UTC のまま（DS-01 9 章）
    expect(user.reload.password_changed_at.utc_offset).to eq(0)

    post account_display_path, params: { locale: "fr", time_zone: "UTC" }
    expect(flash[:alert]).to eq("Choose Japanese or English for the language.")
    post account_display_path, params: { locale: "en", time_zone: "Mars/Olympus" }
    expect(flash[:alert]).to eq("Choose a time zone from the list.")
    post account_display_path, params: { locale: "en", time_zone: "US/Eastern" }
    expect(flash[:alert]).to eq("Choose a time zone from the list.")
    post account_display_path, params: { locale: "en", time_zone: "America/New_York" }
    expect(flash[:alert]).to eq("Nothing has changed.")
    post account_display_path, params: { locale: "ja", time_zone: "America/New_York" } # 1 つだけ変えると、その項目だけが残る
    expect(flash[:notice]).to eq("表示の設定を変えました。")
    expect(updates(user).last.new_value).to eq("locale" => "ja")
    expect(updates(user).size).to eq(2)

    # 利用者の管理者は詳細で見るだけ（変える欄・URL はない）
    sign_in(admin)
    get admin_user_path(user)
    expect(inertia.props[:user]).to include(locale: "日本語", time_zone: match(/\AAmerica\/New_York（UTC-0[45]:00）\z/))
    expect(inertia.props[:profile].keys).to contain_exactly(*%w[name_ja name_en email login url])
  end
end
