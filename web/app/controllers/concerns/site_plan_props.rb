# frozen_string_literal: true

# 施設の一括の plan（差分・エラー・警告・件数。DS-04 6 章）の画面の値。取り込みの確認と申請の内容で使う。利用者の一括も同じ形（user_plan_props）。
# line_offset があれば rows/N をファイルの行に読み替える（見出しの行と 1 始まりの分）。row_sites があれば施設番号に読み替える
# （施設一覧の入力の形。2026-12-16）
module SitePlanProps
  private

  def site_plan_props(plan, line_offset: nil, row_sites: nil)
    where = lambda do |path|
      next path unless (line_offset || row_sites) && path =~ %r{\Arows/(\d+)(/.*)?\z}

      i = Regexp.last_match(1).to_i
      rest = Regexp.last_match(2).to_s.delete_prefix("/")
      next t("sites.list_edit.row_path", site: row_sites[i], rest:) if row_sites

      t("sites.import.row_path", line: i + line_offset, rest:)
    end
    { summary: plan.summary.map { |k, n| "#{t("sites.summary.#{k}")} #{n}" }.join(t("sites.list_separator")),
      errors: plan.errors.map { { path: where.call(_1.path), message: _1.message } },
      warnings: plan.warnings.map { { path: where.call(_1.path), message: _1.message } },
      changes: plan.changes.map { |c| { kind: t("sites.summary.#{c['kind']}"), path: plan.path(c), summary: plan.describe(c) } } }
  end

  # 利用者の一括の plan（Users::Plan。DS-02 9 章）。施設の一括と同じ形（本番の申請の内容。2026-12-19）
  def user_plan_props(plan)
    { summary: plan.summary.select { |_, n| n.positive? }
                   .map { |k, n| "#{t("users.summary.#{k}")} #{n}" }.join(t("sites.list_separator")),
      errors: plan.errors.map { { path: _1.path, message: _1.message } },
      warnings: plan.warnings.map { { path: _1.path, message: _1.message } },
      changes: plan.changes.map { |c| { kind: t("users.summary.#{c['kind']}"), path: plan.path(c), summary: plan.describe(c) } } }
  end
end
