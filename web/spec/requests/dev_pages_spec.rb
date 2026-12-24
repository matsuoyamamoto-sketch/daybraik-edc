# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("../devenv/dev_pages")

# 開発だけのページ（ログインの情報・メール。devenv/dev_pages.rb）。パスワードと確認コードを出すため、開発のほかでは出ないこと
RSpec.describe "開発だけのページ", type: :request do
  def open_page(path, addr: "127.0.0.1", host: "localhost:3000")
    status, _, body = DevPages.call(Rack::MockRequest.env_for("http://#{host}#{path}", "REMOTE_ADDR" => addr))
    [ status, body.join ]
  end

  it "開発のほかでは、入口がなく、直に呼んでも 404。控えも書かない" do
    https!
    %w[/dev/login /dev/mails].each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end
    expect(open_page("/login").first).to eq(404)
    DevPages.remember("someone", "secret")
    expect(DevPages.passwords_file).not_to exist
  end

  describe "開発" do
    before { allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("development")) }

    it "この PC から localhost で開いたときだけ出す" do
      expect(open_page("/login", addr: "192.0.2.10").first).to eq(404)
      expect(open_page("/login", host: "evil.example").first).to eq(404)
      expect(open_page("/other").first).to eq(404)
    end

    it "控えたパスワードと今の確認コードを出す。控えがなければそう書く" do
      user = builder!(create_study!)
      secret = enroll_totp!(user)
      Dir.mktmpdir do |dir|
        allow(DevPages).to receive(:passwords_file).and_return(Pathname(dir).join("logins.json"))
        expect(open_page("/login").last).to include("控えなし")
        DevPages.remember(user.login, "Demo-<abc>")
        freeze_time do
          status, body = open_page("/login")
          expect(status).to eq(200)
          expect(body).to include(user.login, "Demo-&lt;abc&gt;", ROTP::TOTP.new(secret).now)
        end
      end
    end

    it "メールを新しい順に出し、リンクは自分の PC のものだけ。中身の HTML は効かない" do
      Dir.mktmpdir do |dir|
        allow(Rails).to receive(:root).and_return(Pathname(dir))
        FileUtils.mkdir_p("#{dir}/tmp/mails")
        { "1" => "http://localhost:3000/invitation?token=a", "2" => "https://evil.example/ <script>x</script>" }.each do |n, body|
          File.write("#{dir}/tmp/mails/#{n}.txt", "To: a@example.org\nSubject: 件名#{n}\nDate: 2026-12-23T05:00:00+00:00\n\n#{body}")
        end
        body = open_page("/mails").last
        expect(body.index("件名2")).to be < body.index("件名1")
        expect(body).to include("2026-12-23 14:00:00", '<a href="http://localhost:3000/invitation?token=a"', "&lt;script&gt;")
        expect(body).not_to include("<script>", 'href="https://evil')
      end
    end
  end
end
