# frozen_string_literal: true

require "digest"

module Identity
  # よく使われるパスワードの一覧（DS-02 2 章の禁止語。出典は config/identity.yml）。
  # 取得したままのファイルを置き、読み込むときに SHA-256 を確かめる（手で書き換えていないこと）。
  # パスワードの規則に合いうるもの（長さの範囲内・ASCII の表示可能文字）だけを、小文字にして持つ
  module CommonPasswords
    class Error < StandardError; end

    module_function

    def include?(password) = set.include?(password.to_s.downcase)

    def set
      @set ||= begin
        path = Settings.common_passwords_file
        bytes = File.binread(path)
        actual = Digest::SHA256.hexdigest(bytes)
        unless actual == Settings.common_passwords_sha256
          raise Error, "#{path.basename} の SHA-256 が設定と違います（#{actual}）"
        end

        range = Settings.password_min_length..Settings.password_max_length
        bytes.force_encoding(Encoding::UTF_8).each_line(chomp: true)
             .select { |w| range.cover?(w.length) && w.match?(PasswordPolicy::ALLOWED) }
             .to_set { _1.downcase }.freeze
      end
    end
  end
end
