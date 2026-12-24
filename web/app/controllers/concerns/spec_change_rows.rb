# frozen_string_literal: true

# 差分の表（取り込みの plan と版の画面。DS-03 6 章・7 章）の画面の値。行は StudyBuild::Plan#change_rows か
# EdcSpec::Diff::Change#to_h の形（文字のキー）
module SpecChangeRows
  private

  def change_rows_props(rows)
    rows.map do |c|
      { path: c["path"], op: t("study_build.changes.ops.#{c['op']}"), summary: c["summary"],
        migration: c["migration"] && t("study_build.migrations.#{c['migration']}"), breaking: c["breaking"] == true,
        notes: Array(c["notes"]).join(" / ") }
    end
  end

  def creator_label(user) = user && "#{user.display_name}（#{user.login}）"
end
