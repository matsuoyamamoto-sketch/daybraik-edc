# frozen_string_literal: true

# 監査証跡の記録（DS-01 7.4）
#
#   Audit.record(action: "role_assignment.grant", study: study, target: assignment, target_ref: "...",
#                old_value: nil, new_value: { ... }, reason: reason)
#   Audit.flush!   # トランザクションの最後に 1 回。試験 ID の小さい順に、試験ごと 1 回 audit_append を呼ぶ
#
# - record はメモリに積むだけ。Db::Scope.write の中でだけ呼べる（文脈と同じトランザクションに書くため）。
# - 操作（action）は config/audit/actions.yml の一覧にあること（一覧にない操作はエラー）。
# - 連番・時刻・ハッシュ・操作者・経路はアプリが指定できない（DB の関数が付ける。DS-01 7.1）。
# - study: :global は全体の区画（study_id = 0）。
module Audit
  class Error < StandardError; end

  KEYS = %i[target_type target_id target_ref subject_id event_oid form_oid item_oid row_no old_value new_value reason
            origin].freeze
  APPEND_SQL = "SELECT out_seq FROM audit_append($1, $2::jsonb)"

  module_function

  def actions
    @actions ||= action_file.fetch("actions").keys.to_set.freeze
  end

  # 操作の表示の名前（config/audit/actions.yml の actions と、DB が書く操作の db_actions。日本語だけ。英語の画面では操作のコードを出す）
  def action_labels
    @action_labels ||= action_file.fetch("actions").merge(action_file.fetch("db_actions")).freeze
  end

  def action_label(action) = I18n.locale.to_s == "ja" ? action_labels[action] : nil

  # 一覧に出す短い名前（説明の終わりの括弧書き（記録する内容）を除く。パネルは action_label の全文）
  def action_short_label(action) = action_label(action)&.sub(/（[^（）]*）\z/, "")

  def action_file
    @action_file ||= YAML.safe_load_file(Rails.root.join("config/audit/actions.yml")).freeze
  end

  def record(action:, study:, target: nil, **attrs)
    scope = Db::Scope.current or raise Error, "Audit.record は Db::Scope.write の中で呼びます"
    raise Error, "読み取りの処理では記録できません" if scope.read_only
    raise Error, "知らない操作です（config/audit/actions.yml にない）: #{action}" unless actions.include?(action)

    unknown = attrs.keys - KEYS
    raise ArgumentError, "知らない項目です: #{unknown.join(', ')}" if unknown.any?

    event = { action: }
    event.merge!(target_type: target.class.model_name.singular, target_id: target.id) if target
    event.merge!(attrs.compact)
    scope.audit_records << [ study_id_of(study), event ]
    nil
  end

  # 積んだ記録を書き、件数を返す
  def flush!
    scope = Db::Scope.current or raise Error, "Audit.flush! は Db::Scope.write の中で呼びます"
    records = scope.audit_records
    return 0 if records.empty?

    conn = ApplicationRecord.lease_connection
    records.group_by(&:first).sort_by(&:first).each do |study_id, list|
      conn.select_values(APPEND_SQL, "Audit", [ study_id, JSON.generate(list.map(&:last)) ])
    end
    records.size.tap { records.clear }
  end

  def study_id_of(study)
    return Study::GLOBAL_ID if study == :global

    Integer(study.respond_to?(:id) ? study.id : study)
  end
end
