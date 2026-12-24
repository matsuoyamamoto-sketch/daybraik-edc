# frozen_string_literal: true

module Access
  # 文の中の権限のコード（spec.review など）を、ロールの画面と同じ権限の名前に置き換える（2026-12-12 のユーザーの要望。
  # コードは画面を使う人には分かりにくい）。DB のエラーの文（日本語）を画面と MCP に返すときに使う（Db::Errors）。
  #
  #   PermissionText.humanize("施設の移動には試験の site.manage が要ります")
  #   # => "施設の移動には試験の「参加施設を登録・変更し、症例の施設を移す」の権限が要ります"
  #
  # 名前は DB の文に合わせて日本語。「権限 user.admin」「user.admin の権限」の「権限」は 1 つにまとめる
  module PermissionText
    module_function

    def humanize(message)
      return message if message.blank?

      message.gsub(pattern) { "「#{I18n.t("access.permissions.#{Regexp.last_match(1)}", locale: :ja)}」の権限" }
    end

    def pattern
      @pattern ||= begin
        codes = Rules.permissions.keys.sort_by { -_1.length }.map { Regexp.escape(_1) }.join("|")
        /(?:権限 ?)? ?(?<![\w.])(#{codes})(?![\w.])(?: ?の権限)? ?/
      end
    end
  end
end
