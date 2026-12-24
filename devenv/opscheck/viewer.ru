# 運用の確認の案内のページ（https://aws.localhost:3202。view.sh）。見る順番・ログインの情報と確認コード・届いたメール・S3 に置かれたもの
# 架空のデータの環境だけで使う（パスワードも確認コードも出すため、エミュレータ以外では起動しない。開くのは自分の PC だけ）
abort "エミュレータ以外では動かしません" unless ENV["AWS_ENDPOINT_URL"].to_s.start_with?("https://127.0.0.1:")
require "aws-sdk-s3"
require "aws-sdk-kms"
require "cgi/escape"
require "json"
require "mail"
require "openssl"

OPS = ENV.fetch("EDC_OPS_DIR", "#{Dir.home}/edc-ops")
URLS = { "uat" => "https://uat.localhost:3200", "prod" => "https://prod.localhost:3201" }.freeze
NAMES = { "uat" => "UAT", "prod" => "本番環境" }.freeze
ROLES = { "admin" => "利用者の管理者", "dm" => "DM", "lead" => "LEAD_DM", "pi" => "責任医師（PI）", "crc" => "CRC" }.freeze
S3 = Aws::S3::Client.new
KMS = Aws::KMS::Client.new
H = ->(v) { CGI.escapeHTML(v.to_s) }
JST = ->(t) { t&.getlocal("+09:00")&.strftime("%Y-%m-%d %H:%M:%S") }

def table(head, rows)
  "<table><tr>#{head.map { "<th>#{H[_1]}</th>" }.join}</tr>#{rows.map { |r| "<tr>#{r.map { "<td>#{_1}</td>" }.join}</tr>" }.join}</table>"
end

# 認証アプリの代わり（RFC 6238）
def code(secret)
  bits = secret.gsub(/\s/, "").each_char.map { "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".index(_1).to_s(2).rjust(5, "0") }.join
  h = OpenSSL::HMAC.digest("SHA1", bits.scan(/.{8}/).map { _1.to_i(2) }.pack("C*"), [ Time.now.to_i / 30 ].pack("Q>")).bytes
  o = h.last & 15
  (((h[o] & 0x7f) << 24 | h[o + 1] << 16 | h[o + 2] << 8 | h[o + 3]) % 1_000_000).to_s.rjust(6, "0")
end

def login_page
  state = JSON.parse(File.read("#{OPS}/state.json"))
  rows = URLS.keys.flat_map do |env|
    ROLES.filter_map do |who, name|
      secret = state["secrets"]["#{env}/#{who}"] or next
      [ %(<a href="#{URLS[env]}/login" target="_blank">#{NAMES[env]}</a>), H[name], "<code>ops.#{who}@example.org</code>", "<code>Ops-Check.2026!x</code>",
        "<code class=otp>#{code(secret)}</code>" ]
    end
  end
  "<h1>ログイン</h1><p>確認コードは 30 秒ごとに変わります（あと #{30 - (Time.now.to_i % 30)} 秒。自動で読み直します）。同じコードは 2 回使えません。断られたら次のコードを待ってください。</p>" \
    "<meta http-equiv=refresh content=#{31 - (Time.now.to_i % 30)}>" + table(%w[環境 役 ログイン\ ID パスワード 確認コード], rows)
end

def s3_page
  S3.list_buckets.buckets.map do |b|
    versions = S3.list_object_versions(bucket: b.name).versions.sort_by(&:last_modified).reverse
    rows = versions.first(60).map do |o|
      head = S3.head_object(bucket: b.name, key: o.key, version_id: o.version_id)
      tag = S3.get_object_tagging(bucket: b.name, key: o.key).tag_set.find { _1.key == "GuardDutyMalwareScanStatus" }&.value
      [ "<code>#{H[o.key]}</code>", H[o.size], JST[o.last_modified], head.object_lock_mode ? "#{JST[head.object_lock_retain_until_date]} まで消せない" : "", H[tag] ]
    end
    "<h2>#{H[b.name]}（#{versions.size}）</h2>" + (rows.empty? ? "<p>空</p>" : table(%w[キー バイト 置いた時刻 Object\ Lock マルウェアの検査], rows))
  end.unshift("<h1>S3（エミュレータ）</h1>").join + "<h1>KMS の鍵</h1>" +
    table(%w[鍵 種類 使い方], KMS.list_keys.keys.map { k = KMS.describe_key(key_id: _1.key_id).key_metadata; [ "<code>#{H[k.arn]}</code>", H[k.key_spec], H[k.key_usage] ] })
end

def mail_page
  mails = Dir["#{OPS}/mails/*.eml"].sort.reverse.first(60).map { Mail.read(_1) }
  "<h1>届いたメール（外へは送っていません）</h1>" + mails.map do |m|
    body = (m.multipart? ? m.text_part : m).decoded.dup.force_encoding("UTF-8").scrub
    text = H[body].gsub(%r{https://(?:uat|prod)\.localhost:\d+[^\s<]*}) { %(<a href="#{_1}" target="_blank">#{_1}</a>) }
    "<details><summary>#{H[m.date&.to_time&.then(&JST)]}　#{H[m.from&.first]} → #{H[m.to&.join(', ')]}　<b>#{H[m.subject]}</b></summary><pre>#{text}</pre></details>"
  end.join
end

PAGES = { "/" => [ "見る順番", -> { File.read("#{__dir__}/view_steps.html") } ], "/login" => [ "ログイン", -> { login_page } ],
          "/s3" => [ "S3・KMS", -> { s3_page } ], "/mails" => [ "メール", -> { mail_page } ] }.freeze
STYLE = "body{font:15px/1.7 system-ui,sans-serif;max-width:1200px;margin:1rem auto;padding:0 1rem;color:#212529}nav a{margin-right:1.5rem}" \
        "table{border-collapse:collapse}td,th{border:1px solid #ced4da;padding:.3rem .6rem;text-align:left}code{overflow-wrap:anywhere}" \
        ".otp{font-size:1.3rem;font-weight:700}h1{font-size:1.4rem}h2{font-size:1.1rem}pre{white-space:pre-wrap;background:#f1f3f5;padding:.8rem}"

run(lambda do |env|
  title, page = PAGES[env["PATH_INFO"]]
  next [ 404, { "content-type" => "text/plain" }, [ "Not Found" ] ] unless page && env["HTTP_HOST"] == "aws.localhost:3202"

  nav = PAGES.map { |path, (name)| %(<a href="#{path}">#{name}</a>) }.join
  html = "<!doctype html><html lang=ja><meta charset=utf-8><title>#{title} | 運用の確認</title><style>#{STYLE}</style><nav>#{nav}</nav>#{page.call}"
  [ 200, { "content-type" => "text/html; charset=utf-8", "cache-control" => "no-store" }, [ html ] ]
end)
