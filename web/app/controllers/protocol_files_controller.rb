# frozen_string_literal: true

require "digest"

# プロトコル原本の取り出し（DS-03 9 章。2026-12-14）。MCP の protocol_get が返した 5 分・1 回かぎりの URL で、ログインなし（URL が
# トークン）。Claude Code が手元に落とす。トークンの SHA-256 で持ち主と試験を引き、その利用者の MCP の文脈で protocol_download_redeem
# を呼ぶ（使った印・アクセスログ protocol_download・study.read と原本の状態の確かめ）。原本を読めなければトランザクションごと戻す（URL は使える）
class ProtocolFilesController < ActionController::API
  include ServiceResponses

  def show
    cache_no_store
    digest = Digest::SHA256.hexdigest(params[:token].to_s)
    user_id, study_id = Db::Scope.read(RequestContext.system(channel: "web", request_id: request.request_id), studies: []) do
      ProtocolDocuments::Download.lookup(digest)
    end
    user = user_id && User.find_by(id: user_id)
    return failure(:not_found, I18n.t("protocol_files.invalid")) unless user

    ctx = RequestContext.mcp(actor: user, request_id: request.request_id, client_ip: request.remote_ip, user_agent: request.user_agent)
    file, bytes = Db::Scope.write(ctx, studies: [ study_id ]) do
      row = ProtocolDocuments::Download.redeem(digest)
      [ row, FileStore.read(row["storage_key"]) ]
    end
    response.headers["X-Content-SHA256"] = file["sha256"]
    send_data bytes, type: file["content_type"], filename: file["file_name"], disposition: "attachment"
  rescue ActiveRecord::StatementInvalid => e
    se = Db::Errors.service_error(e) or raise
    failure(denied_status(se.code), se.message)
  end

  private

  def failure(status, message)
    render status:, json: { error: { code: status.to_s.upcase, message:, request_id: request.request_id } }
  end
end
