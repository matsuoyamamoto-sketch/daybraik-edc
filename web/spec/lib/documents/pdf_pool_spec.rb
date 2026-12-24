# frozen_string_literal: true

require "rails_helper"

# 複数のブラウザで並べて PDF にする部品（アーカイブの症例 PDF。DS-13 20.9）。ヘッドレス Chromium を動かす
RSpec.describe Documents::PdfPool do
  def doc(title, body) = %(<!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><title>#{title}</title></head><body>#{body}</body></html>\n)

  def pages(pdf) = pdf.b.scan(%r{/Type\s*/Page\b}).size

  # 描くたびに変わるもの（作成日時・タグの内部の番号）を除いた PDF
  def stable(pdf) = pdf.b.gsub(/D:\d{14}/, "").gsub(/node\d{8}/, "")

  def render(htmls, workers: 2)
    out = []
    described_class.open(workers:) { |pool| pool.render_each(htmls) { out << _1 } }
    out
  end

  it "文書の順に PDF を渡し、中身は 1 件ずつ描いたもの（Documents::Pdf）と同じ。前の文書は残らない" do
    long = "<p>日本語の長い文書</p><p style='break-before:page'>2</p><p style='break-before:page'>3</p>"
    htmls = Array.new(7) { |i| doc("症例 #{i}", i.even? ? "<h1>症例 #{i}</h1>#{long}" : "<table><tr><th>値</th><td>#{i}</td></tr></table>") }
    out = render(htmls.lazy)
    expect(out.map { pages(_1) }).to eq([ 3, 1, 3, 1, 3, 1, 3 ])
    expected = []
    Documents::Pdf.render_each(htmls) { expected << _1 }
    expect(out.map { stable(_1) }).to eq(expected.map { stable(_1) })
  end

  it "先に読む文書は並べる数の 2 倍まで。読むのもブロックも呼び出したスレッドで" do
    read = 0
    ahead = []
    threads = []
    htmls = (1..9).lazy.map do |i|
      read += 1
      threads << Thread.current
      doc(i, i)
    end
    done = 0
    described_class.open(workers: 2) do |pool|
      pool.render_each(htmls) do
        ahead << (read - done)
        done += 1
        threads << Thread.current
      end
    end
    expect(done).to eq(9)
    expect(ahead.max).to be <= 4
    expect(threads.uniq).to eq([ Thread.current ])
  end

  it "決めた件数ごとにブラウザを新しくし、途中で落ちたら新しいブラウザで描き直す" do
    stub_const("#{described_class}::RECYCLE", 2)
    browsers = []
    allow(Documents::Pdf).to receive(:launch).and_wrap_original { |m| m.call.tap { browsers << _1 } }
    out = []
    described_class.open(workers: 1) do |pool|
      pool.render_each(Array.new(5) { doc(_1, _1) }) { out << _1 }
      expect(browsers.size).to eq(3)
      Process.kill("KILL", browsers.last.process.pid)
      pool.render_each([ doc("後", "後") ]) { out << _1 }
    end
    expect(browsers.size).to eq(4)
    expect(out).to all(start_with("%PDF-"))
    expect(out.size).to eq(6)
  end

  it "描けない文書・起動できないブラウザは例外にし、枠とブラウザを残さない。文書の中のスクリプトと外への要求は動かない" do
    slots = Documents::Pdf::SLOTS.available_permits
    allow(Documents::Pdf).to receive(:print).and_raise(Ferrum::TimeoutError)
    expect { render([ doc(1, 1), doc(2, 2) ]) }.to raise_error(Documents::Pdf::Failed)
    allow(Documents::Pdf).to receive(:print).and_call_original
    expect { render([ "html ではない" ]) }.to raise_error(Documents::Pdf::Failed, /<html>/)
    allow(Documents::Pdf).to receive(:browser_path).and_return("/nonexistent/chrome")
    expect { render([ doc(1, 1) ]) }.to raise_error(Documents::Pdf::Unavailable)
    allow(Documents::Pdf).to receive(:browser_path).and_call_original
    expect(Documents::Pdf::SLOTS.available_permits).to eq(slots)

    server = TCPServer.new("127.0.0.1", 0)
    hits = []
    thread = Thread.new { loop { hits << server.accept.tap(&:close) } }
    add = "document.body.insertAdjacentHTML('beforeend', '<p style=break-before:page>2</p>')"
    bad = %(<img src="http://127.0.0.1:#{server.addr[1]}/x.png" onerror="#{add}"><script>#{add}</script>)
    expect(render([ doc(1, "1"), doc(2, bad) ], workers: 1).map { pages(_1) }).to eq([ 1, 1 ])
    expect(hits).to be_empty
  ensure
    thread&.kill
    server&.close
  end
end
