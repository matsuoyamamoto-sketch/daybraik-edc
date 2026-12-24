# frozen_string_literal: true

require "digest"
require "zip"

module Release
  # 公開のパッケージ（.edcpkg。DS-11 5.2）: manifest.json（manifest の JCS）・signature.bin（manifest.json の署名）・
  # spec.yaml（UAT 版の原文）・spec.json（UAT 版の spec の JCS）の 4 つと、プロトコルの原本（protocol/<SHA-256>。manifest の
  # protocol_document.documents の本文。2 つまで。2026-12-14 に足した。DS-03 9 章）を入れた zip。
  # 読むときは、決まった名前のものだけ・各 1 回だけ・大きさの上限までを、ディスクに書かずにメモリに読む（パス・zip 爆弾を拒む）。
  # 原本は名前の SHA-256 と中身が合うこと（manifest と合うかは取り込みが確かめる）
  #
  #   bytes = Release::Package.build(manifest_text:, signature:, spec_yaml:, spec_json:, protocols: { sha256_hex => bytes })
  #   files = Release::Package.parse(bytes)   # => Files。不正なら Release::Package::Invalid
  module Package
    class Invalid < StandardError; end

    LIMITS = { "manifest.json" => 4 * 1024 * 1024, "signature.bin" => 1024, "spec.yaml" => 2 * 1024 * 1024,
               "spec.json" => 8 * 1024 * 1024 }.freeze
    PROTOCOL = %r{\Aprotocol/([0-9a-f]{64})\z}
    PROTOCOL_MAX = 2 # 1 つの版の本文は PDF と Word の 2 つまで（DB の protocol_documents_current）
    PROTOCOL_BYTES = 100 * 1024 * 1024 # 原本の上限（ProtocolDocument::MAX_BYTES と同じ）
    MAX_BYTES = (32 * 1024 * 1024) + (PROTOCOL_MAX * PROTOCOL_BYTES)
    TEXT = %w[manifest.json spec.yaml spec.json].freeze

    Files = Data.define(:manifest_text, :signature, :spec_yaml, :spec_json, :protocols)

    module_function

    def build(manifest_text:, signature:, spec_yaml:, spec_json:, protocols: {})
      contents = { "manifest.json" => manifest_text, "signature.bin" => signature, "spec.yaml" => spec_yaml, "spec.json" => spec_json }
      contents.each { |name, data| raise Invalid, "#{name} が大きすぎます" if data.bytesize > LIMITS.fetch(name) }
      raise Invalid, "原本が #{PROTOCOL_MAX} つを超えます" if protocols.size > PROTOCOL_MAX

      protocols.each do |sha, data|
        raise Invalid, "原本の SHA-256 が合いません" unless Digest::SHA256.hexdigest(data) == sha
        raise Invalid, "原本が大きすぎます" if data.bytesize > PROTOCOL_BYTES

        contents["protocol/#{sha}"] = data
      end
      Zip::OutputStream.write_buffer(StringIO.new) do |zos|
        contents.each do |name, data|
          zos.put_next_entry(name)
          zos.write(data.b)
        end
      end.string
    end

    def parse(bytes)
      raise Invalid, "パッケージが空か大きすぎます" if bytes.nil? || bytes.empty? || bytes.bytesize > MAX_BYTES

      found = {}
      protocols = {}
      Zip::InputStream.open(StringIO.new(bytes.b)) do |io|
        while (entry = io.get_next_entry)
          name = entry.name
          sha = name[PROTOCOL, 1]
          raise Invalid, "パッケージに想定外のファイルがあります: #{name.inspect[0, 80]}" unless (LIMITS.key?(name) || sha) && entry.file?
          raise Invalid, "パッケージに #{name} が 2 つあります" if found.key?(name) || protocols.key?(sha)

          limit = sha ? PROTOCOL_BYTES : LIMITS.fetch(name)
          data = io.read(limit + 1) || "".b
          raise Invalid, "#{name} が大きすぎます" if data.bytesize > limit
          if sha.nil?
            found[name] = data
            next
          end
          raise Invalid, "パッケージの原本が #{PROTOCOL_MAX} つを超えます" if protocols.size >= PROTOCOL_MAX
          raise Invalid, "原本 #{name} の SHA-256 が中身と合いません" unless Digest::SHA256.hexdigest(data) == sha

          protocols[sha] = data
        end
      end
      missing = LIMITS.keys - found.keys
      raise Invalid, "パッケージに #{missing.join('・')} がありません" if missing.any?

      TEXT.each do |name|
        found[name] = found[name].dup.force_encoding(Encoding::UTF_8)
        raise Invalid, "#{name} が UTF-8 ではありません" unless found[name].valid_encoding?
      end
      Files.new(manifest_text: found["manifest.json"], signature: found["signature.bin"], spec_yaml: found["spec.yaml"],
                spec_json: found["spec.json"], protocols:)
    rescue Zip::Error, Zlib::Error, EOFError => e
      raise Invalid, "パッケージを zip として読めません（#{e.class}）"
    end
  end
end
