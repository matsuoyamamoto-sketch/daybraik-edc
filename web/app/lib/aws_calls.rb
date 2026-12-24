# frozen_string_literal: true

# AWS の呼び出しの共通の部分（DS-01 10.7）。SDK は使うときに読み込み、失敗は AwsCalls::Error にそろえる。
# 資格情報・リージョンは SDK の標準の決まり（本番は ECS のタスクのロール）で決まり、アプリの設定には鍵を置かない
module AwsCalls
  class Error < StandardError; end
  class Conflict < Error; end   # 同じキーがすでにある
  class Missing < Error; end    # ない
  class Forbidden < Error; end  # 権限がない（IAM・バケットのポリシー・保持期限）

  module_function

  def s3
    require "aws-sdk-s3"
    @s3 ||= Aws::S3::Client.new
  end

  def kms
    require "aws-sdk-kms"
    @kms ||= Aws::KMS::Client.new
  end

  def wrap(what)
    require "aws-sdk-s3" # 下の rescue が S3 の誤りの種類を見る
    yield
  rescue Aws::S3::Errors::PreconditionFailed, Aws::S3::Errors::ConditionalRequestConflict => e
    raise Conflict, "#{what}: #{e.class}"
  rescue Aws::S3::Errors::NotFound, Aws::S3::Errors::NoSuchKey => e
    raise Missing, "#{what}: #{e.class}"
  rescue Aws::S3::Errors::Forbidden, Aws::S3::Errors::AccessDenied => e
    raise Forbidden, "#{what}: #{e.class}: #{e.message}"
  rescue Aws::Errors::ServiceError, Aws::Errors::MissingCredentialsError, Aws::Errors::MissingRegionError,
         Seahorse::Client::NetworkingError, Aws::S3::MultipartUploadError => e
    raise Error, "#{what}: #{e.class}: #{e.message}"
  end
end
