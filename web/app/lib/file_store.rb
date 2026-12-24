# frozen_string_literal: true

require "fileutils"
require "securerandom"

# 原本ファイルの保存（DS-03 9 章）。DB には保存場所（キー）だけを記録する。
#   本番・UAT … S3（DS-01 10.7）。プロトコルの原本は EDC_DOCUMENTS_BUCKET、割付の検証とシミュレーションの報告（群を含みうる。rand_ で
#               始まるもの）は、別のバケット EDC_UNBLINDED_BUCKET
#   開発・テスト … 手元のフォルダ（config.x.file_store_root。既定は storage/）
#
#   key = FileStore.put("protocol_documents/12", bytes)   # => "protocol_documents/12/<UUID>"
#   FileStore.read(key)   # => バイト列
module FileStore
  class Error < StandardError; end

  KEY_FORMAT = %r{\A[a-z_]+/[0-9]+/[0-9a-f-]{36}\z}
  UNBLINDED = /\Arand_/

  module_function

  # RAILS_ENV=production では、指定がなければ止める（コンテナの中のフォルダに置くと、再起動で消える）
  def root
    given = Rails.configuration.x.file_store_root
    raise KeyError, "EDC_DOCUMENTS_BUCKET を設定してください" if given.blank? && Rails.env.production?

    Pathname(given || Rails.root.join("storage"))
  end

  # キーの置き場所のバケット（手元のフォルダなら nil）。片方だけの指定は誤り（非盲検の報告が別の場所に入らないようにする）
  def bucket(key)
    documents, unblinded = %w[EDC_DOCUMENTS_BUCKET EDC_UNBLINDED_BUCKET].map { S3Bucket.from_env(_1) }
    return nil if documents.nil? && unblinded.nil?
    if documents.nil? || unblinded.nil? || documents.name == unblinded.name
      raise KeyError, "EDC_DOCUMENTS_BUCKET と EDC_UNBLINDED_BUCKET に、別のバケットを設定してください"
    end

    UNBLINDED.match?(key) ? unblinded : documents
  end

  def put(prefix, bytes)
    key = check!("#{prefix}/#{SecureRandom.uuid}")
    if (b = bucket(key))
      b.create(key, bytes)
      return key
    end

    path = root.join(key)
    FileUtils.mkdir_p(path.dirname)
    File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o440) { _1.binmode.write(bytes) }
    key
  end

  def read(key)
    check!(key)
    (b = bucket(key)) ? b.read(key) : File.binread(root.join(key))
  end

  def check!(key)
    raise Error, "保存場所の形が違います: #{key}" unless KEY_FORMAT.match?(key)

    key
  end
end
