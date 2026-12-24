# frozen_string_literal: true

require "base64"

module Release
  # 本番の結果の知らせ（.edcres。DS-11 9 章。2026-12-13 のユーザーの選択で決定 10 を変更）。本番が承認・却下したとき（署名を
  # 確かめられたパッケージを取り込めなかったときも）に作り、UAT の結果の受け取り箱（Release::ResultBox）に置く。中身は JSON:
  #   { "format": "edcres/1", "body": <本文の JCS の文字列>, "signature": <本文の署名の Base64>, "key_id": <署名した鍵の ID> }
  # 本文: format・package・study.oid・result（published / rejected）・label（published だけ）・comment（rejected は 5 文字以上）・
  #       decided_at（UTC）・decided_by（本番で決めた人のログイン ID。取り込めなかったときはなし）・source（approve / reject / import_failed）
  # 署名は本番の鍵（Release::Signer の production）。UAT は本番の公開鍵で確かめる。症例のデータは入れない
  #
  #   bytes, body_text, key_id = Release::ResultNotice.build(body)
  #   parsed = Release::ResultNotice.parse(bytes)   # => Parsed。不正なら Release::ResultNotice::Invalid
  #   Release::ResultNotice.verify(parsed)          # => 信頼する本番の鍵の ID か nil
  module ResultNotice
    class Invalid < StandardError; end

    FORMAT = "edcres/1"
    MAX_BYTES = 64 * 1024
    ENVELOPE_KEYS = %w[body format key_id signature].freeze
    BODY_KEYS = %w[comment decided_at decided_by format label package result source study].freeze
    SOURCES = { "approve" => "published", "reject" => "rejected", "import_failed" => "rejected" }.freeze
    LABEL = /\Av[0-9]{1,3}\.[0-9]{1,3}\z/
    LOGIN = /\A[A-Za-z0-9][A-Za-z0-9._@-]{2,63}\z/
    TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/

    Parsed = Data.define(:body_text, :body, :signature)

    module_function

    def build(body)
      body = body.compact
      check_body!(body)
      body_text = EdcSpec::Jcs.dump(body)
      signature, key_id = Signer.sign(body_text, as: :production)
      envelope = { "format" => FORMAT, "body" => body_text, "signature" => Base64.strict_encode64(signature), "key_id" => key_id }
      bytes = EdcSpec::Jcs.dump(envelope)
      raise Invalid, "結果の知らせが大きすぎます" if bytes.bytesize > MAX_BYTES

      [ bytes, body_text, key_id ]
    end

    def parse(bytes)
      raise Invalid, "結果の知らせが空か大きすぎます" if bytes.nil? || bytes.empty? || bytes.bytesize > MAX_BYTES

      envelope = JSON.parse(bytes.dup.force_encoding(Encoding::UTF_8))
      unless envelope.is_a?(Hash) && envelope.keys.sort == ENVELOPE_KEYS && envelope["format"] == FORMAT &&
             envelope.values_at("body", "signature", "key_id").all?(String)
        raise Invalid, "結果の知らせの形が違います"
      end
      signature = Base64.strict_decode64(envelope["signature"])
      body = JSON.parse(envelope["body"])
      raise Invalid, "結果の知らせの本文の形が違います" unless body.is_a?(Hash)

      check_body!(body)
      Parsed.new(body_text: envelope["body"], body:, signature:)
    rescue JSON::ParserError, ArgumentError, EncodingError
      raise Invalid, "結果の知らせを読めません"
    end

    def verify(parsed) = Signer.verify(parsed.body_text, parsed.signature, from: :production)

    def check_body!(b)
      problems = []
      problems << "キー" unless (b.keys - BODY_KEYS).empty?
      problems << "format" unless b["format"] == FORMAT
      problems << "package" unless Box::PACKAGE.match?(b["package"].to_s)
      problems << "study" unless b["study"].is_a?(Hash) && b["study"].keys == [ "oid" ] && Box::OID.match?(b.dig("study", "oid").to_s)
      problems << "source・result" unless SOURCES[b["source"]] && SOURCES[b["source"]] == b["result"]
      if b["result"] == "published"
        problems << "label" unless LABEL.match?(b["label"].to_s)
      else
        problems << "label" unless b["label"].nil?
        problems << "comment" unless (5..1000).cover?(b["comment"].to_s.strip.length)
      end
      problems << "comment" if b["comment"] && !(b["comment"].is_a?(String) && b["comment"].length <= 1000)
      problems << "decided_at" unless TIME.match?(b["decided_at"].to_s)
      problems << "decided_by" unless b["source"] == "import_failed" ? b["decided_by"].nil? : LOGIN.match?(b["decided_by"].to_s)
      raise Invalid, "結果の知らせの本文が不正です（#{problems.uniq.join('・')}）" if problems.any?
    end
  end
end
