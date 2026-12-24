# frozen_string_literal: true

require "rails_helper"

RSpec.describe Archives::Settings do
  around do |example|
    before = ENV.fetch("EDC_ARCHIVE_PDF_WORKERS", nil)
    example.run
  ensure
    ENV["EDC_ARCHIVE_PDF_WORKERS"] = before
  end

  it "症例 PDF を並べて描く数は環境変数で決め（1〜16）、なければ CPU の数（4 まで）。範囲の外は止める" do
    ENV["EDC_ARCHIVE_PDF_WORKERS"] = nil
    allow(Etc).to receive(:nprocessors).and_return(2, 32)
    expect(Array.new(2) { described_class.pdf_workers }).to eq([ 2, 4 ])
    ENV["EDC_ARCHIVE_PDF_WORKERS"] = "8"
    expect(described_class.pdf_workers).to eq(8)
    %w[0 17 4x].each do |v|
      ENV["EDC_ARCHIVE_PDF_WORKERS"] = v
      expect { described_class.pdf_workers }.to raise_error(ArgumentError, /EDC_ARCHIVE_PDF_WORKERS/)
    end
  end
end
