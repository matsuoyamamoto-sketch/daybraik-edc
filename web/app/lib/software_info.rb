# frozen_string_literal: true

# 動いているソフトの版と、そのソースの入手先（AGPLv3 の 13 条。design/open_items.md OI-D16）。画面の枠（AppLayout・AuthLayout）に出す。
#
#   EDC_VERSION    … リリースの名前（例: v1.0.0）。なければコミットの短い番号だけ
#   EDC_REVISION   … 動いているコミット（配置のときに入れる）。開発・テストではなければ git から読む
#   EDC_SOURCE_URL … この版のソースを誰でも取れる URL。{revision} をコミットに置き換える（例: https://github.com/…/tree/{revision}）。
#                    なければリンクもライセンスの名前も出さない（公開する前の今）。改変して動かす人は、改変したソースの URL を入れる
module SoftwareInfo
  LICENSE_NAME = "AGPLv3"

  module_function

  def props = @props ||= build(ENV, git: Rails.env.local?)

  def build(env, git: false)
    revision = env["EDC_REVISION"].presence || (git_revision if git)
    raise ArgumentError, "EDC_REVISION はコミットの番号（16 進の 7〜40 文字）で指定します" unless revision.nil? || revision.match?(/\A\h{7,40}\z/)

    source = source_url(env["EDC_SOURCE_URL"].presence, revision)
    { version: [ env["EDC_VERSION"].presence, revision&.first(7) ].compact.join(" · ").presence, source_url: source,
      license: (LICENSE_NAME if source) }.freeze
  end

  def source_url(url, revision)
    return if url.nil?
    raise ArgumentError, "EDC_SOURCE_URL は http(s) の URL で指定します" unless url.match?(%r{\Ahttps?://[^\s<>"]+\z})
    raise ArgumentError, "EDC_SOURCE_URL の {revision} には EDC_REVISION が要ります" if url.include?("{revision}") && revision.nil?

    url.gsub("{revision}", revision.to_s)
  end

  def git_revision
    out, status = Open3.capture2e("git", "rev-parse", "HEAD", chdir: Rails.root.to_s)
    out.strip if status.success?
  rescue SystemCallError
    nil # git がない
  end
end
