# frozen_string_literal: true

require "rails_helper"

# Excel を LibreOffice で PDF にする（Documents::OfficePdf。DS-03 23 章。CRF 仕様書の提出用の PDF）。開発・テストは WSL の soffice
RSpec.describe Documents::OfficePdf do
  def pages(pdf) = pdf.b.scan(%r{/Type\s*/Page\b}).size

  def xlsx
    package = Axlsx::Package.new
    meiryo = package.workbook.styles.add_style(font_name: "Meiryo UI", sz: 10)
    package.workbook.add_worksheet(name: "表紙") { |ws| ws.add_row([ "CRF 仕様書", "日本語の表紙" ], style: meiryo) }
    package.workbook.add_worksheet(name: "表") do |ws|
      ws.add_row(%w[列1 列2])
      ws.page_setup.set(orientation: :landscape, paper_size: 9)
    end
    package.to_stream.read
  end

  def script(dir, body)
    path = File.join(dir, "soffice")
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, path)
    path
  end

  it "Excel を PDF にする（シートごとのページ・Meiryo UI は Noto Sans CJK JP で描く）" do
    pdf = described_class.convert(xlsx)
    expect(pdf).to start_with("%PDF-")
    expect(pages(pdf)).to eq(2)
    expect(pdf.b).to match(/NotoSansCJKjp-Regular/) # CRF 仕様書の字体（Meiryo UI）
  end

  it "LibreOffice がない・動かせないときは Unavailable、失敗・時間切れは Failed（時間切れはプロセスごと止める）" do
    Dir.mktmpdir do |dir|
      stub_const("ENV", ENV.to_h.merge("EDC_SOFFICE_PATH" => File.join(dir, "none")))
      expect { described_class.convert(xlsx) }.to raise_error(described_class::Unavailable)
      plain = File.join(dir, "plain")
      File.write(plain, "")
      stub_const("ENV", ENV.to_h.merge("EDC_SOFFICE_PATH" => plain))
      expect { described_class.convert(xlsx) }.to raise_error(described_class::Unavailable)

      stub_const("ENV", ENV.to_h.merge("EDC_SOFFICE_PATH" => script(dir, "echo broken >&2; exit 3")))
      expect { described_class.convert(xlsx) }.to raise_error(described_class::Failed, /終了コード 3.*broken/m)
      stub_const("ENV", ENV.to_h.merge("EDC_SOFFICE_PATH" => script(dir, "exit 0")))
      expect { described_class.convert(xlsx) }.to raise_error(described_class::Failed, /PDF ができませんでした/)

      marker = File.join(dir, "still-running")
      stub_const("ENV", ENV.to_h.merge("EDC_SOFFICE_PATH" => script(dir, "(sleep 3; touch #{marker}) & sleep 5")))
      stub_const("#{described_class}::TIMEOUT", 1)
      expect { described_class.convert(xlsx) }.to raise_error(described_class::Failed, /1 秒で終わりませんでした/)
      sleep 3.5
      expect(File).not_to exist(marker) # 子のプロセスも止めた
    end
  end
end
