# frozen_string_literal: true

require "ferrum"

module Documents
  # HTML をサーバで PDF にする（DS-12 4.7。ヘッドレス Chromium を Ferrum で操作する）。CRF 見本・aCRF（DS-03 決定 11）が使う。
  #
  #   Documents::Pdf.render(html)                                    # スクリプトのない文書
  #   Documents::Pdf.render(html, assets: { "/assets/inertia-…js" => "…/inertia.js", … }, ready: "[data-crf-ready]")
  #     # 画面（React）の文書: 文書が読むスクリプト・CSS を assets（URL かパス → ファイル）で渡し、ready の要素が出るまで待つ
  #   # => PDF のバイト列。ブラウザがなければ Unavailable、文書が描けなければ Failed
  #
  # - 文書は外のネットワークにつながない: 要求をすべて横取りし、文書（document.html）・assets のファイル・同梱のフォント（Noto Sans JP、
  #   vendor/fonts/noto-sans-jp。OFL 1.1）だけを返し、ほかは断る（画面のスクリプトが API を呼んでも届かない）。文書には CSP を付け、
  #   スクリプトは assets のものだけ動かす（assets にスクリプトがなければ動かさない）。横取りの外の接続（iframe の先読みなど。
  #   テストで見つけた）も出ないよう、つながらないプロキシ（127.0.0.1:9。ループバックも通す）を指定する。
  # - フォントは同梱のものを使う（2026-12-13 のユーザーの選択。サーバに日本語のフォントがなくても、どのサーバでも同じ字形）。
  #   HTML の <head> の終わりに、すべての要素とページの下の欄（@page）をこのフォントにする CSS を足す（FONT_CSS）。
  # - ページの大きさ・余白・ページ番号は文書の CSS（@page）に従う。背景の色も出す。
  # - ブラウザ: 環境変数 EDC_CHROME_PATH、なければ（本番以外）Playwright の Chromium（~/.cache/ms-playwright）、なければ Ferrum が探す
  #   （PATH の chrome・chromium）。コンテナで root のまま動かすときだけ EDC_CHROME_NO_SANDBOX=1（サンドボックスを外す）。
  # - 同時に動かすブラウザは 2 つまで（メモリを食うため。症例 PDF を並べて描く PdfPool は、枠を 1 つ使って中で数を決める）。1 件の上限は 60 秒（描き終わりを待つのは 20 秒まで）。
  module Pdf
    class Error < StandardError; end
    class Unavailable < Error; end
    class Failed < Error; end

    ORIGIN = "https://edc-pdf.invalid"
    DOCUMENT = "#{ORIGIN}/document.html".freeze
    FONT_URL = "#{ORIGIN}/NotoSansJP.ttf".freeze
    FONT_PATH = Rails.root.join("vendor/fonts/noto-sans-jp/NotoSansJP.ttf")
    FONT_CSS = "<style>@font-face{font-family:\"EDC Noto Sans JP\";src:url(\"#{FONT_URL}\") format(\"truetype\");font-weight:100 900}" \
               ':root{--mantine-font-family:"EDC Noto Sans JP",sans-serif !important;' \
               '--mantine-font-family-headings:"EDC Noto Sans JP",sans-serif !important}' \
               '@page{font-family:"EDC Noto Sans JP",sans-serif}*{font-family:"EDC Noto Sans JP",sans-serif !important}</style>'
    TYPES = { ".js" => "text/javascript; charset=utf-8", ".css" => "text/css; charset=utf-8", ".ttf" => "font/ttf",
              ".woff2" => "font/woff2" }.freeze
    TIMEOUT = 60
    READY_MS = 20_000
    SLOTS = Concurrent::Semaphore.new(2)

    module_function

    def render(html, assets: {}, ready: nil)
      out = nil
      render_each([ html ], assets:, ready:) { out = _1 }
      out
    end

    # 1 つのブラウザで、文書を順に PDF にして渡す（アーカイブの CRF。DS-13 7.2。ブラウザの起動を 1 回にする。症例 PDF は PdfPool）
    def render_each(htmls, assets: {}, ready: nil)
      files = assets.to_h { |url, file| [ asset_key(url), file.to_s ] }
      errors = [] # 文書の中の例外（描けないときの理由に入れる）
      SLOTS.acquire
      browser = nil
      begin
        browser = launch
        htmls.each do |html|
          errors.clear
          page = browser.create_page
          page.on("Runtime.exceptionThrown") { |params| errors << params.dig("exceptionDetails", "exception", "description").to_s[0, 300] }
          load(page, html, files:, ready:)
          pdf = print(page)
          page.close
          yield pdf
        end
      rescue Ferrum::BinaryNotFoundError, Ferrum::ProcessTimeoutError, SystemCallError => e
        raise Unavailable, e.message
      rescue Ferrum::JavaScriptError, Ferrum::TimeoutError => e
        raise Failed, [ e.message, *errors.first(3) ].join(" / ")
      ensure
        browser&.quit
        SLOTS.release
      end
    end

    def launch
      path = browser_path
      raise Unavailable, "ブラウザがありません: #{path}" if path && !File.executable?(path)

      Ferrum::Browser.new(browser_path: path, timeout: TIMEOUT, process_timeout: 30, browser_options: browser_options)
    end

    # 文書を開き、描き終わり（ready の要素）とフォントを待つ（Ferrum は Promise を待つ）
    def load(page, html, files: {}, ready: nil)
      serve(page, html.sub("</head>", "#{FONT_CSS}</head>"), files)
      page.go_to(DOCUMENT)
      page.evaluate(wait_script(ready))
    end

    def print(page) = page.pdf(encoding: :binary, prefer_css_page_size: true, print_background: true, timeout: TIMEOUT)

    # 文書・assets・フォントだけを返し、ほかの要求は断る
    def serve(page, html, files)
      font = File.binread(FONT_PATH)
      csp = csp(files)
      page.network.intercept
      page.on(:request) do |req|
        key = asset_key(req.url)
        if req.url == DOCUMENT
          req.respond(body: html.b, responseHeaders: { "Content-Type" => "text/html; charset=utf-8", "Content-Security-Policy" => csp })
        elsif req.url == FONT_URL
          req.respond(body: font, responseHeaders: { "Content-Type" => "font/ttf" })
        elsif files.key?(key)
          file = files[key]
          req.respond(body: File.binread(file), responseHeaders: { "Content-Type" => TYPES.fetch(File.extname(file), "application/octet-stream") })
        else
          req.abort
        end
      end
    end

    # assets の照合の鍵（オリジンと パス）。パスだけなら文書のオリジン
    def asset_key(url)
      u = URI.join("#{ORIGIN}/", url.to_s)
      "#{u.scheme}://#{u.host}#{":#{u.port}" unless [ 80, 443 ].include?(u.port)}#{u.path}"
    rescue URI::Error
      nil
    end

    # スクリプトは assets にあるときだけ、assets のオリジンから動かす。画面がつくる <style>・style 属性は許す
    def csp(files)
      origins = ([ ORIGIN ] + files.keys.map { _1[%r{\Ahttps?://[^/]+}] }).uniq.join(" ")
      scripts = files.values.any? { File.extname(_1) == ".js" } ? "script-src #{origins}; " : ""
      "default-src 'none'; #{scripts}style-src #{origins} 'unsafe-inline'; font-src #{origins} data:; img-src #{origins} data:; " \
        "connect-src 'none'; frame-src 'none'"
    end

    def wait_script(ready)
      return "document.fonts.ready.then(() => true)" unless ready

      <<~JS
        new Promise((resolve, reject) => {
          const until = Date.now() + #{READY_MS}
          const poll = () => document.querySelector(#{JSON.generate(ready)}) ? document.fonts.ready.then(() => resolve(true))
            : Date.now() > until ? reject(new Error("描き終わりの印が出ない: " + #{JSON.generate(ready)})) : setTimeout(poll, 50)
          poll()
        })
      JS
    end

    def browser_options
      opts = { "proxy-server" => "127.0.0.1:9", "proxy-bypass-list" => "<-loopback>", "dns-prefetch-disable" => nil }
      ENV["EDC_CHROME_NO_SANDBOX"] == "1" ? opts.merge("no-sandbox" => nil) : opts
    end

    def browser_path
      return ENV["EDC_CHROME_PATH"] if ENV["EDC_CHROME_PATH"].present?
      return nil if Rails.env.production?

      Dir.glob(File.expand_path("~/.cache/ms-playwright/chromium-*/chrome-linux*/chrome")).max_by { _1[/chromium-(\d+)/, 1].to_i }
    end
  end
end
