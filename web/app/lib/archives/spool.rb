# frozen_string_literal: true

require "fileutils"
require "zlib"
require "active_support/message_pack"

module Archives
  # 症例 PDF の材料（値・変更の履歴・クエリ・署名）を、症例ごとに取り出せる形で一時のファイルに置く。材料は作成のトランザクションの中で
  # 読み、PDF はコミットの後に描くため、その間をメモリでなくディスクに置く（DS-13 20.8。2026-12-23）
  #
  #   spool = Spool.new(dir)
  #   spool.write(:items, rows)                    # rows は each で順に読む。続いた同じ症例の行を 1 つの塊にして書く
  #   spool.read(:items, [ "11", "11-001" ])       # => その症例の行（読んだ順。なければ []）
  #   spool.clear
  #
  # 塊は MessagePack（日時などの型を変えない。決まった型の値しか復元しない）を圧縮したもの。このプロセスが書いたファイルだけを読む
  class Spool
    KEY = %w[site_code subject_no].freeze

    def initialize(dir)
      @dir = Pathname(dir)
      @index = {}
    end

    def write(kind, rows)
      FileUtils.mkdir_p(@dir, mode: 0o700)
      index = @index[kind] = Hash.new { |h, k| h[k] = [] }
      File.open(path(kind), "wb", 0o600) do |io|
        rows.chunk_while { |a, b| a.values_at(*KEY) == b.values_at(*KEY) }.each do |chunk|
          index[chunk.first.values_at(*KEY)] << [ io.pos, io.write(pack(chunk)) ]
        end
      end
      index.default_proc = nil
    end

    def read(kind, key)
      Array(@index.fetch(kind)[key]).flat_map { |pos, size| unpack(File.binread(path(kind), size, pos)) }
    end

    def clear = FileUtils.rm_rf(@dir)

    private

    def pack(chunk) = Edc::SignalSafeZlib.run { Zlib.deflate(ActiveSupport::MessagePack.dump(chunk), Zlib::BEST_SPEED) }
    def unpack(bytes) = ActiveSupport::MessagePack.load(Edc::SignalSafeZlib.run { Zlib.inflate(bytes) })
    def path(kind) = @dir.join("#{kind}.bin")
  end
end
