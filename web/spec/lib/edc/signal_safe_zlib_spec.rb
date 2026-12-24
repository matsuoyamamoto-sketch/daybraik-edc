# frozen_string_literal: true

require "rails_helper"

RSpec.describe Edc::SignalSafeZlib do
  let(:bytes) { Random.new(1).bytes(700_000).unpack1("H*") }

  # 短い間隔でシグナル（子プロセスの終了と同じ SIGCHLD）を送りながら
  def under_signals
    stop = false
    sender = Thread.new do
      until stop
        Process.kill("CHLD", Process.pid)
        sleep 0.0005
      end
    end
    yield
  ensure
    stop = true
    sender.join
  end

  it "メインのスレッドの圧縮・展開の最中にシグナルが届いても、正しい結果になる（rubyzip の zip も）" do
    expect(Thread.current).to eq(Thread.main)
    under_signals do
      20.times do
        packed = described_class.run { Zlib.deflate(bytes) }
        expect(described_class.run { Zlib.inflate(packed) }).to eq(bytes)
      end
      10.times do
        io = Zip::OutputStream.write_buffer(StringIO.new) do |zos|
          zos.put_next_entry("a.csv")
          zos.write(bytes)
        end
        expect(described_class.run { Zip::File.open_buffer(io.string).read("a.csv") }).to eq(bytes)
      end
    end
  end

  it "中の例外はそのまま上げる。メインでないスレッドでは、そのスレッドのまま動く" do
    expect { described_class.run { raise ArgumentError, "x" } }.to raise_error(ArgumentError, "x")
    expect(Thread.new { described_class.run { Thread.current } == Thread.current }.value).to be(true)
  end
end
