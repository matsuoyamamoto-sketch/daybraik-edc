# frozen_string_literal: true

require "rails_helper"
require "socket"

# サーバで PDF を作る（Documents::Pdf。DS-12 4.7）。ヘッドレス Chromium（開発・テストは Playwright の Chromium）を動かす
RSpec.describe Documents::Pdf do
  def pages(pdf) = pdf.b.scan(%r{/Type\s*/Page\b}).size

  it "HTML を PDF にし、文書の外への要求はすべて断る（同梱のフォントだけ読む）。assets のないスクリプトは動かさない" do
    server = TCPServer.new("127.0.0.1", 0)
    hits = []
    thread = Thread.new { loop { hits << server.accept.tap(&:close) } }
    port = server.addr[1]
    html = %(<!doctype html><html><head><meta charset="utf-8"><link rel="stylesheet" href="http://127.0.0.1:#{port}/x.css"></head>) +
           %(<body><h1>日本語の見出し</h1><img src="http://127.0.0.1:#{port}/x.png"><iframe src="http://127.0.0.1:#{port}/"></iframe>) +
           %(<script>document.body.insertAdjacentHTML("beforeend", "<div style='break-before:page'>2</div>")</script></body></html>)
    pdf = described_class.render(html)
    expect(pdf).to start_with("%PDF-")
    expect(pages(pdf)).to eq(1) # 文書の中のスクリプトは動かない（動けば 2 ページ）
    expect(hits).to be_empty
  ensure
    thread&.kill
    server&.close
  end

  it "画面（スクリプトで描く文書）は、assets のスクリプトを渡し、ready の要素が出るまで待つ。出なければ Failed" do
    Dir.mktmpdir do |dir|
      js = File.join(dir, "app.js")
      File.write(js, <<~JS)
        setTimeout(() => {
          document.body.insertAdjacentHTML("beforeend", "<p>1</p><p style='break-before:page'>2</p>")
          document.documentElement.setAttribute("data-ready", "1")
        }, 300)
      JS
      html = %(<!doctype html><html><head><meta charset="utf-8"><script src="/assets/app-1.js" defer></script></head><body></body></html>)
      expect(pages(described_class.render(html, assets: { "/assets/app-1.js" => js }, ready: "[data-ready]"))).to eq(2)

      stub_const("#{described_class}::READY_MS", 500)
      expect { described_class.render(html, assets: {}, ready: "[data-ready]") }.to raise_error(described_class::Failed)
    end
  end

  it "ブラウザがない・起動できなければ Unavailable" do
    allow(described_class).to receive(:browser_path).and_return("/nonexistent/chrome")
    expect { described_class.render("<html><head></head><body>x</body></html>") }.to raise_error(described_class::Unavailable)

    Tempfile.create("chrome") do |f| # 実行の印はあるが、プログラムでないファイル（起動の誤り）
      f.write("not a program")
      f.close
      File.chmod(0o755, f.path)
      allow(described_class).to receive(:browser_path).and_return(f.path)
      expect { described_class.render("<html><head></head><body>x</body></html>") }.to raise_error(described_class::Unavailable)
    end
  end
end
