# frozen_string_literal: true

# 開発だけのページ: 架空の利用者のログインの情報（/dev/login）と、送ったことにしたメール（/dev/mails）
#
# パスワードと確認コードを出すため、開発（RAILS_ENV=development）で、この PC から開いたときだけ答える。web/config/routes.rb も開発のときだけ
# 入口を作る。本番に配るもの（web/）の外に置く。パスワードは DB から読めないので、シードと edc:dev:password が書く控え
# （web/tmp/dev_logins_<DB 名>.json。git に入らない）から出す
module DevPages
  MAILS = 60
  STYLE = "body{font:15px/1.7 system-ui,sans-serif;max-width:1200px;margin:1rem auto;padding:0 1rem;color:#212529}nav a{margin-right:1.5rem}" \
          "table{border-collapse:collapse}td,th{border:1px solid #ced4da;padding:.3rem .6rem;text-align:left}code{overflow-wrap:anywhere}" \
          ".otp{font-size:1.3rem;font-weight:700}h1{font-size:1.4rem}pre{white-space:pre-wrap;background:#f1f3f5;padding:.8rem}"

  module_function

  def call(env)
    request = Rack::Request.new(env)
    return reply(404, "Not Found") unless Rails.env.development? && local?(request)

    case request.path_info
    when "", "/" then [ 302, { "location" => "/dev/login" }, [] ]
    when "/login" then page("ログイン", login_html)
    when "/mails" then page("メール", mails_html)
    else reply(404, "Not Found")
    end
  end

  def local?(request) = %w[127.0.0.1 ::1].include?(request.get_header("REMOTE_ADDR")) && %w[localhost 127.0.0.1 [::1]].include?(request.host)

  # ---- パスワードの控え（シードと edc:dev:password が呼ぶ）
  def passwords_file = Rails.root.join("tmp/dev_logins_#{ApplicationRecord.connection_db_config.database}.json")

  def passwords = passwords_file.exist? ? JSON.parse(passwords_file.read(encoding: "UTF-8")) : {}

  def remember(login, password)
    return unless Rails.env.development?

    FileUtils.mkdir_p(passwords_file.dirname)
    File.write(passwords_file, JSON.pretty_generate(passwords.merge(login => password)), perm: 0o600)
  end

  # ---- ページ
  def login_html
    known = passwords
    rows = Db::Scope.read(RequestContext.system(global_read: true), studies: []) do
      keys = MfaCredential.usable.order(:id).to_a.to_h { [ _1.user_id, _1.secret ] }
      User.where(kind: "human", status: "active").order(:login).to_a.map do |u|
        [ h(u.name_ja), "<code>#{h(u.login)}</code>", known[u.login] ? "<code>#{h(known[u.login])}</code>" : "控えなし",
          keys[u.id] ? "<code class=otp>#{ROTP::TOTP.new(keys[u.id]).now}</code>" : "未登録" ]
      end
    end
    left = 30 - (Time.now.to_i % 30)
    "<meta http-equiv=refresh content=#{left + 1}><h1>ログイン（#{h(Identity::Settings.env_label)}）</h1>" \
      "<p><a href=/login target=_blank>ログインの画面</a>。確認コードは 30 秒ごとに変わります（自動で読み直します）。同じコードは 2 回使えません。断られたら次のコードを待ってください。</p>" \
      "#{table(%w[名前 ログイン\ ID パスワード 確認コード], rows)}" \
      "<p>「控えなし」は、<code>bin/rails edc:dev:password LOGIN=ログイン ID</code> で作り直すと出ます。</p>"
  end

  def mails_html
    files = Dir[Rails.root.join("tmp/mails/*.txt")].sort.reverse
    list = files.first(MAILS).map do |f|
      head, body = File.read(f, encoding: "UTF-8").scrub.split("\n\n", 2)
      to, subject, date = %w[To Subject Date].map { |k| head[/^#{k}: (.*)$/, 1] }
      at = Time.zone.parse(date.to_s)&.in_time_zone("Asia/Tokyo")&.strftime("%Y-%m-%d %H:%M:%S")
      text = h(body).gsub(%r{http://(?:localhost|127\.0\.0\.1):\d+/[^\s<]*}) { %(<a href="#{_1}" target="_blank">#{_1}</a>) }
      "<details><summary>#{h(at)}　→ #{h(to)}　<b>#{h(subject)}</b></summary><pre>#{text}</pre></details>"
    end
    "<h1>メール（外へは送っていません）</h1><p>新しい順に #{list.size} 通（全部で #{files.size} 通。#{h(Rails.root.join('tmp/mails'))}）。</p>#{list.join}"
  end

  def table(head, rows)
    "<table><tr>#{head.map { "<th>#{_1}</th>" }.join}</tr>#{rows.map { |r| "<tr>#{r.map { |c| "<td>#{c}</td>" }.join}</tr>" }.join}</table>"
  end

  def h(value) = ERB::Util.html_escape(value.to_s)

  def page(title, body)
    html = "<!doctype html><html lang=ja><meta charset=utf-8><title>#{title} | 開発</title><style>#{STYLE}</style>" \
           "<nav><a href=/dev/login>ログイン</a><a href=/dev/mails>メール</a></nav>#{body}"
    reply(200, html, "text/html; charset=utf-8")
  end

  def reply(status, body, type = "text/plain; charset=utf-8") = [ status, { "content-type" => type, "cache-control" => "no-store" }, [ body ] ]
end
