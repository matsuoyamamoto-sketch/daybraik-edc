# frozen_string_literal: true

# 画面での症例の閲覧の記録（DS-01 8 章。2026-12-22 のユーザーの決定。前は残さなかった）: 1 例ずつ開く画面（症例の詳細・フォーム・
# 値の履歴・クエリのやりとり・クエリの下書き）とクエリの CSV を、アクセスログの data_read（経路 web）に残す。一覧の画面は残さない。
# 値は書かない（症例の ID と「Visit/フォーム」だけ。形は MCP の読み取りと同じ）。
#
# - 応答を組み立てた後、返す前に書く（書けなければ例外になり、画面は出ない）。読み取りの Db::Scope の外で呼ぶ。
# - 開くたびに残す。操作（保存・入力完了・署名など）の直後に同じ画面を表示し直すときだけ残さない（操作は監査証跡に残る）。
#   省くのは、操作の直後で、かつ直前に記録した画面と同じときだけ。操作を挟んで別の症例を記録なしに見ることはできない。
module ViewLog
  extend ActiveSupport::Concern

  private

  # 操作（GET でない要求）の後の移り先は「操作の直後」。JSON で受ける操作は after_view_action を自分で呼ぶ
  def redirect_to(...)
    after_view_action unless request.get? || request.head?
    super
  end

  def after_view_action = flash[:after_view_action] = true

  # クエリのやりとりのパネルは、発行・追記の後に画面とは別に読み直す（画面の表示が flash を使うため、印を別に持つ）
  def after_thread_action = remember_view("thread_again", true)

  # tool: audit.tools の名前。key: 同じ画面かを見分ける値。forms: "Visit/フォーム"
  def log_view(tool, key:, subject_ids:, forms: [], filters: {})
    page = "#{tool}:#{key}"
    write_view(tool, subject_ids:, forms:, filters:) unless flash[:after_view_action] && last_view("page") == page
    remember_view("page", page)
  end

  def log_thread_view(key:, subject_ids:, forms:, filters:)
    again = last_view("thread_again") && last_view("thread") == key
    write_view("query_view", subject_ids:, forms:, filters:) if subject_ids.any? && !again
    remember_view("thread_again", nil)
    remember_view("thread", key)
  end

  def write_view(tool, subject_ids:, forms: [], filters: {})
    Db::Scope.write(request_ctx, studies: [ study_id ]) do
      AccessLog.write(request_ctx, event: "data_read", study_id:, tool:, filters: filters.compact.presence,
                                   returned: { subject_ids: subject_ids.map(&:to_i).uniq.sort, forms: forms.uniq.sort })
    end
  end

  # 直前に記録した画面（ログインのセッションと試験ごと。違えば見ない）
  def view_owner = "#{Current.user_session.id}/#{study_id}"
  def last_view(name) = session[:view_log].is_a?(Hash) && session[:view_log]["owner"] == view_owner ? session[:view_log][name] : nil

  def remember_view(name, value)
    current = session[:view_log].is_a?(Hash) && session[:view_log]["owner"] == view_owner ? session[:view_log] : { "owner" => view_owner }
    session[:view_log] = current.merge(name => value).compact
  end
end
