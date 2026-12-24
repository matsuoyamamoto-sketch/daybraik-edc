// KRI の画面（DS-12 10 章。15-7）の props（KriController#index）
export type KriMetricType = "integer" | "rate" | "decimal"

// scale: 小数の桁（DB の丸めと同じ。整数の指標は null）。median: 試験の中央値を出す指標か（kri_study_median）
export type KriMetric = { key: string; type: KriMetricType; scale: number | null; label: string; help: string; median: boolean }

// values: 指標ごとの値（値がないものは null。期待が 0 の未入力率、回答のないクエリの日数など）
export type KriRow = { site_code: string; name: string; values: Record<string, number | null> }

export type KriProps = {
  study: { id: number; oid: string }
  ref_date: string
  grace_days: number
  metrics: KriMetric[]
  rows: KriRow[]
  median: Record<string, number>
  exports_url: string | null
}
