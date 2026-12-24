# frozen_string_literal: true

# OAuth のクライアントの事前登録（DS-02 11.2。動的クライアント登録（DCR）はしない）
#
#   bin/rails edc:oauth:register_client
#
# config/mcp.yml の oauth.claude_code（client_id・名前・リダイレクト URI）で、公開クライアント（シークレットなし）を登録する。
# スコープは policy.json のすべて（利用者に付けるのは同意の画面で、ロールで使えるものだけに絞る）。
# 既にあれば、名前・リダイレクト URI・スコープが違うときだけ更新する。監査証跡 oauth_client.create / oauth_client.update（全体）
namespace :edc do
  namespace :oauth do
    desc "Claude Code の OAuth クライアントを登録する（config/mcp.yml の oauth.claude_code）"
    task register_client: :environment do
      conf = Mcp::Settings.claude_code
      attrs = { name: conf.fetch(:name), redirect_uri: conf.fetch(:redirect_uri), scopes: Mcp::Policy.scopes.join(" ") }
      ctx = RequestContext.system(channel: "system")
      message = Db::Scope.write(ctx, studies: []) do
        app = OauthApplication.find_by(uid: conf.fetch(:uid))
        if app.nil?
          app = OauthApplication.create!(uid: conf.fetch(:uid), confidential: false, **attrs)
          Audit.record(action: "oauth_client.create", study: :global, target: app, target_ref: app.uid,
                       new_value: attrs.merge(uid: app.uid), reason: "OAuth クライアントの事前登録（edc:oauth:register_client）")
          "登録しました"
        elsif attrs.any? { |k, v| app.public_send(k) != v } || !app.active
          old = attrs.keys.to_h { [ _1, app.public_send(_1) ] }.merge(active: app.active)
          app.update!(**attrs, active: true)
          Audit.record(action: "oauth_client.update", study: :global, target: app, target_ref: app.uid,
                       old_value: old, new_value: attrs.merge(active: true), reason: "OAuth クライアントの登録の更新（edc:oauth:register_client）")
          "更新しました"
        else
          "変更はありません"
        end.tap { Audit.flush! }
      end
      puts "OAuth クライアント #{conf.fetch(:uid)}: #{message}（リダイレクト URI #{attrs[:redirect_uri]}、MCP #{Mcp::Settings.resource}）"
    end
  end
end
