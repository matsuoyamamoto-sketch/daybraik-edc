# frozen_string_literal: true

require "digest"
require "fileutils"

module Exports
  # 割付群の出力（15-8。DS-12 7.5・決定 9）の CSV: csv/rand/ALLOCATIONS.csv（1 行 = 1 割付。割り付けた順）。
  # 行は unblinded.export_assignment_rows（割付群の出力のワーカーが非盲検の接続 edc_unblinded で読む）。
  # 列は施設・症例・割付番号・割付日・層・水準・群（7.5）で、名前はキーオープンの後のデータの出力の SUBJECTS にそろえる（決定 29）。
  # 群の名前（ARM）と因子の名前は、出力に使う版の spec の日本語の欄（ja。文字列だけの名前はその文字列）をそのまま書く
  # （英数字だけの名前もある。条件は文字コードだけで、ラベルの言語は選ばない。2026-12-17 のユーザーの決定）。
  # 群ごとの割付（DS-09 決定 22。cohorts: true）は割付番号の後に割付の ID・段・群（群の項目の値）の列を足す。同じ症例の再割付
  # （決定 23。stage_arms: に 2 段目からの段ごとの群）は割付の ID・段の列を足し、1 症例が段ごとに行を持つ（群の名前は段の群から）。
  # 水準は層の列の並び（割付・段をまたぐ。Package が置く）
  #
  #   w = Assignments.new(dir:, study_oid:, arms: [{ code:, label: }], factors: [[ja, en], ...], encoding:, cohorts: false,
  #                       stage_arms: { 2 => [{ code:, label: }] })
  #   w.write(rows)   # => [{ path: "csv/rand/ALLOCATIONS.csv", rows:, bytes:, sha256: }]、警告は #warnings、SAS の読込プログラムは #layout
  class Assignments
    PATH = "csv/rand/ALLOCATIONS.csv"
    DATASET = "ALLOCATIONS"
    # DB を前の時刻に戻したときに、失った割付を入れ直すための記録（DS-09 5.8。管理タスク edc:rand:restore が読む。文字コードは常に UTF-8）
    RESTORE_PATH = "restore/ALLOCATIONS.jsonl"
    RESTORE_SQL = "SELECT r.line::text FROM export_jobs j CROSS JOIN LATERAL unblinded.rand_restore_rows(j.study_id) r WHERE j.id = $1 ORDER BY r.seq"
    ROWS_SQL = <<~SQL.squish
      SELECT site_code, subject_no, allocation_no, allocated_on::text AS allocated_on, stratum, array_to_json(levels)::text AS levels, arm,
             rand_id, cohort, stage
        FROM unblinded.export_assignment_rows($1)
    SQL
    # [名前, ラベル, SAS の長さ（バイト。nil は値から決める）]。すべて文字
    HEAD = [ [ "STUDYID", "試験 ID", nil ], [ "SITEID", "施設番号", 20 ], [ "SUBJID", "症例番号", 20 ], [ "RANDNO", "割付番号", 20 ],
             [ "RANDDT", "割付日", 10 ], [ "STRATUM", "層", nil ] ].freeze
    TAIL = [ [ "ARMCD", "群のコード", nil ], [ "ARM", "群", nil ] ].freeze
    RAND_ID = [ [ "RANDID", "割付の ID", 8 ], [ "RANDSTG", "割付の段", 2 ] ].freeze
    COHORT = [ "COHORT", "群（群の項目の値）", nil ].freeze
    STRAT_LABEL = "割付因子の水準: %s"

    attr_reader :warnings

    def self.rows(conn, job_id) = conn.select_all(ROWS_SQL, "Exports", [ job_id ]).to_a

    # 行数は ALLOCATIONS.csv と同じ割付なので、出力の行数に二重に数えない（0 とする）
    def self.write_restore(conn, job_id, dir)
      text = conn.select_values(RESTORE_SQL, "Exports", [ job_id ]).map { "#{_1}\n" }.join
      full = Pathname(dir).join(RESTORE_PATH)
      FileUtils.mkdir_p(full.dirname)
      File.binwrite(full, text)
      { path: RESTORE_PATH, rows: 0, bytes: text.bytesize, sha256: Digest::SHA256.hexdigest(text) }
    end

    def initialize(dir:, study_oid:, arms:, factors:, encoding:, cohorts: false, stage_arms: {})
      @cohorts = cohorts
      @stages = stage_arms.any?
      @dir = Pathname(dir)
      @study_oid = study_oid
      @names = { 1 => Array(arms).to_h { [ _1[:code], _1[:label] ] } }.merge(stage_arms.to_h { |k, list| [ k, list.to_h { [ _1[:code], _1[:label] ] } ] })
      @factors = Array(factors)
      @encoding = encoding
      @values = Hash.new { |h, k| h[k] = [] }
      @warnings = []
    end

    def write(rows)
      full = @dir.join(PATH)
      FileUtils.mkdir_p(full.dirname)
      w = CsvWriter.new(full, columns.map(&:first), encoding: @encoding)
      rows.each do |r|
        values = line(r)
        columns.each_with_index { |(name, _label, _len), i| @values[name] << values[i] }
        w << values
      end
      result = w.close
      w.unmappable.each { |col, n| @warnings << { "kind" => "csv_unmappable", "file" => PATH, "column" => col, "count" => n } }
      [ { path: PATH, **result } ]
    end

    # SAS の読込プログラム（4.6）に渡す構造（DataFiles#layout と同じ形）。長さは書いた値から（write の後に呼ぶ）
    def layout
      cols = columns.map { |(name, label, len)| { name:, label:, type: "char", length: len || length_of(name), format: nil } }
      [ { name: DATASET, path: PATH, label: "割付群", columns: cols } ]
    end

    def columns
      @columns ||= HEAD.take(4) + (@cohorts || @stages ? RAND_ID : []) + (@cohorts ? [ COHORT ] : []) + HEAD.drop(4) +
                   @factors.each_with_index.map { |(ja, _en), i| [ "STRAT#{i + 1}", format(STRAT_LABEL, ja), nil ] } + TAIL
    end

    private

    def line(r)
      levels = JSON.parse(r["levels"] || "[]")
      names = @names.fetch((r["stage"] || 1).to_i, {})
      [ @study_oid, r["site_code"], r["subject_no"], r["allocation_no"], *(@cohorts || @stages ? [ r["rand_id"], r["stage"]&.to_s ] : []),
        *(@cohorts ? [ r["cohort"] ] : []), r["allocated_on"], r["stratum"], *@factors.each_index.map { levels[_1] }, r["arm"],
        names.fetch(r["arm"], r["arm"]) ]
    end

    # 値から決める長さ（バイト。依頼の文字コードで数える）。群は spec のすべての群も数える（使っていない群があっても同じ長さ）
    def length_of(name)
      values = @values[name]
      values += [ @study_oid ] if name == "STUDYID"
      values += @names.values.flat_map(&:keys) if name == "ARMCD"
      values += @names.values.flat_map(&:values) if name == "ARM"
      [ values.map { CsvWriter.encoded(_1.to_s, @encoding).bytesize }.max.to_i, 1 ].max
    end
  end
end
