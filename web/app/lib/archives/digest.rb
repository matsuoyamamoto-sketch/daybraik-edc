# frozen_string_literal: true

require "digest"

module Archives
  # 表の要約値（DS-13 7.3）: 行を 10,000 行ずつの塊に分け、塊ごとに「行 + LF」をつないだ UTF-8 の SHA-256 を求め、塊の SHA-256 を順に
  # つないだバイト列の SHA-256。行がなければ空のバイト列の SHA-256。DB（edc_archive_digest）と検証ツールと同じ規則
  #
  #   d = Digest.new; d << line ...; d.result   # => { "rows" => n, "sha256" => "..." }
  class Digest
    CHUNK = 10_000

    def initialize
      @parts = +"".b
      @chunk = ::Digest::SHA256.new
      @in_chunk = 0
      @rows = 0
    end

    def <<(line)
      @chunk << line << "\n"
      @in_chunk += 1
      @rows += 1
      flush if @in_chunk == CHUNK
      self
    end

    def result
      flush if @in_chunk.positive?
      { "rows" => @rows, "sha256" => ::Digest::SHA256.hexdigest(@parts) }
    end

    private

    def flush
      @parts << @chunk.digest
      @chunk = ::Digest::SHA256.new
      @in_chunk = 0
    end
  end
end
