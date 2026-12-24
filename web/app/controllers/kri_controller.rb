# frozen_string_literal: true

# KRI（DS-12 10 章、URS-AI-007。段階 15 の 15-7）: サイドバーの「KRI」の画面。施設ごとの集計値（症例単位の値・日付は出さない）と
# 試験の中央値を並べる（色は付けない。決定 27）。並べ替えは画面で。2026-12-17 のユーザーの決定（DS-12 決定 31）で、基準日は
# 利用者のタイムゾーンの今日・猶予日数は 7 日に固定し、表はすべての指標、CSV は出力の画面（種類「KRI」）だけから出す。
# 試験全体の kri.read が要る（施設を限った付与は 403。DB の kri_site_stats も断る）
class KriController < InertiaController
  before_action { @nav_active = "kri" }
  before_action { require_permission_or_head("kri.read") }

  def index
    within_read_scope([ study_id ]) do
      next head(:forbidden) unless study_wide?("kri.read")

      @study = Study.find(study_id)
      stats = Kri::Stats.new(study_id)
      render inertia: "Kri/Index", props: {
        study: { id: @study.id, oid: @study.oid },
        ref_date: stats.today.iso8601, grace_days: Kri::Stats::GRACE_DAYS,
        metrics: Kri::Stats::METRICS.map do |key, type|
          { key:, type:, scale: Kri::Stats::SCALE[key], label: t("kri.metrics.#{key}"),
            help: t("kri.help.#{key}", days: Kri::Stats::GRACE_DAYS), median: Kri::Stats::MEDIAN.include?(key) }
        end,
        rows: stats.rows.map { |r| { site_code: r["site_code"], name: site_name(r), values: r.slice(*Kri::Stats::METRICS.keys) } },
        median: stats.median,
        exports_url: (exports_path(study_id) if Exports::Request.allowed_kinds(request_ctx, study_id).include?("kri"))
      }
    end
  end

  private

  def site_name(row) = (I18n.locale == :en && row["name_en"].presence) || row["name_ja"]
end
