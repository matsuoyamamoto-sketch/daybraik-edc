# frozen_string_literal: true

require "zlib"
require "zip"

module Edc
  # Ruby の zlib（3.2.3 で確かめた）は、圧縮・展開の最中にそのスレッドへ割り込みがあると、正しいデータでも Zlib::BufError
  # （buffer error）になることがある。割り込みになるのはシグナル（子プロセスの終了の SIGCHLD など）で、届くのはメインのスレッド。
  # 管理タスク（rake）はメインのスレッドで動き、PDF のブラウザなどの子プロセスも終わるので、大きな出力・アーカイブがまれに落ちる
  # （2026-12-23 に、症例 PDF を並べて描く計測で見つけた。DS-13 20.9）。メインのスレッドのときだけ、処理を別のスレッドで行う
  #
  #   Edc::SignalSafeZlib.run { Zlib.deflate(bytes) }
  #
  # rubyzip で書く zip（出力・アーカイブ・公開のパッケージ）は、圧縮の部品（Zip::Deflater）に組み込む（config/initializers/signal_safe_zlib.rb）
  module SignalSafeZlib
    module_function

    def run(&)
      return yield unless Thread.current == Thread.main

      Thread.new(&).tap { _1.report_on_exception = false }.value
    end

    # Zip::Deflater に prepend する
    module ZipDeflater
      def initialize(...)
        super
        @zlib_deflater = Stream.new(@zlib_deflater)
      end
    end

    # Zlib::Deflate のうち、Zip::Deflater が使うもの
    class Stream
      def initialize(zlib) = @zlib = zlib
      def deflate(*args) = SignalSafeZlib.run { @zlib.deflate(*args) }
      def finish = SignalSafeZlib.run { @zlib.finish }
      def close = @zlib.close
    end
  end
end
