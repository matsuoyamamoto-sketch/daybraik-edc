# frozen_string_literal: true

module Checks
  # 判定からクエリへ（DS-06 6 章）。評価単位ごとに check_results を更新し、システムクエリを発行・自動で閉じる。
  # Db::Scope.write の中で、症例ごとに呼ぶ（症例のアドバイザリロックで、保存とバッチの同じ症例の評価を直列にする）
  #
  #   counts = Checks::Reconcile.new(study_id:, subject:, run_kind: "entry", check_run_id: nil).call(units, version_id:, index:)
  #
  # | 新しい判定 | 対象のフォーム | 未解決のシステムクエリ | 処理 |
  # | fail      | 入力完了       | なし                   | 抑止の指紋がない・今の指紋と違えば発行（決定 2） |
  #   （行ごとに入力完了にするフォームは、対象の行が入力完了のとき。DS-05 決定 12）
  # | fail      | 入力中         | なし                   | 何もしない（画面の警告だけ。決定 1） |
  # | pass・void | —             | あり                   | 自動で閉じる |
  # | fail・skip | —             | あり                   | 何もしない |
  class Reconcile
    include Db::Connection

    LOCK_SQL = "SELECT count(*) FROM pg_advisory_xact_lock(hashtextextended('edc.checks.' || $1::text, 0))"
    RESULTS_SQL = <<~SQL.squish
      SELECT id, check_oid, form_instance_id, row_no, outcome, encode(refs_digest, 'hex'), encode(suppress_digest, 'hex'), study_version_id
        FROM check_results WHERE study_id = $1 AND subject_id = $2
    SQL
    OPEN_SQL = <<~SQL.squish
      SELECT check_result_id, id FROM queries
       WHERE study_id = $1 AND subject_id = $2 AND check_result_id IS NOT NULL AND status IN ('open', 'answered')
    SQL
    INSERT_SQL = <<~SQL.squish
      INSERT INTO check_results (study_id, check_oid, form_instance_id, row_no, outcome, refs_digest, study_version_id, run_kind, check_run_id)
      VALUES ($1, $2, $3, $4, $5, decode($6, 'hex'), $7, $8, $9) RETURNING id
    SQL
    UPDATE_SQL = <<~SQL.squish
      UPDATE check_results SET outcome = $1, refs_digest = decode($2, 'hex'), study_version_id = $3, run_kind = $4, check_run_id = $5
       WHERE study_id = $6 AND id = $7 RETURNING id
    SQL
    QUERY_SQL = "INSERT INTO queries (study_id, number, origin, check_result_id, text) VALUES ($1, $2, 'system', $3, $4::jsonb) RETURNING id"
    CLOSE_SQL = "INSERT INTO query_messages (study_id, query_id, kind, close_kind, body) VALUES ($1, $2, 'close', 'auto', $3) RETURNING id"
    ISSUABLE_SQL = <<~SQL.squish
      SELECT study_site_allows(s.study_site_id, 'entry') AND st.status NOT IN ('closed', 'archived')
        FROM subjects s JOIN studies st ON st.id = s.study_id WHERE s.study_id = $1 AND s.id = $2
    SQL

    # 施設が入力を受け付けない（終了など）・試験が終了した症例には発行しない（判定は書く）。判定が変わらなければ判定の行は書かない。
    # ロック中のフォームの評価単位は評価から外す（判定・クエリを書かない。DS-10 6.1）。外した数は skipped_locked（check_runs に記録）
    LOCKED_SQL = <<~SQL.squish
      SELECT fi.id FROM form_instances fi JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE fi.study_id = $1 AND ei.subject_id = $2 AND edc_lock_level($1, $2, fi.id) = 'lock'
    SQL

    Counts = Struct.new(:evaluated, :fails, :issued, :closed, :skipped_locked) do
      def add(o) = Counts.new(evaluated + o.evaluated, fails + o.fails, issued + o.issued, closed + o.closed,
                              skipped_locked.to_i + o.skipped_locked.to_i)
      def self.zero = new(0, 0, 0, 0, 0)
    end
    Existing = Data.define(:id, :outcome, :digest, :suppress, :version_id)

    def self.lock!(subject_id) = ApplicationRecord.lease_connection.select_value(LOCK_SQL, "Checks", [ subject_id ])

    def initialize(study_id:, subject:, run_kind:, check_run_id: nil)
      @study_id = study_id
      @subject = subject
      @run_kind = run_kind
      @check_run_id = check_run_id
    end

    # units: 評価した単位。index: 評価に使った版の索引（クエリの文面）。stale: 無効・定義にないチェックの判定を void にするか（バッチ）
    def call(units, index:, stale: false)
      load_existing
      counts = Counts.zero
      units.each do |unit|
        next counts.skipped_locked += 1 if @locked.include?(unit.form.id)

        counts = counts.add(apply(unit, index))
      end
      counts = counts.add(void_stale(index)) if stale
      counts
    end

    private

    def load_existing
      @existing = conn.select_rows(RESULTS_SQL, "Checks", [ @study_id, @subject.id ]).to_h do |id, oid, fi, n, outcome, digest, supp, ver|
        [ [ oid, fi.to_i, n.to_i ], Existing.new(id: id.to_i, outcome:, digest:, suppress: supp, version_id: ver.to_i) ]
      end
      @open = conn.select_rows(OPEN_SQL, "Checks", [ @study_id, @subject.id ]).to_h { [ _1.to_i, _2.to_i ] }
      @locked = conn.select_values(LOCKED_SQL, "Checks", [ @study_id, @subject.id ]).to_set(&:to_i)
    end

    def apply(unit, index)
      check = index.check(unit.check_oid)
      digest = unit.digest&.unpack1("H*")
      old = @existing[unit.key]
      counts = Counts.new(unit.outcome == "void" ? 0 : 1, unit.outcome == "fail" ? 1 : 0, 0, 0, 0)
      return counts if old.nil? && unit.outcome == "void" # 判定のない単位は void を記録しない

      id = write(old, unit.check_oid, unit.form.id, unit.row_no, unit.outcome, digest, index.defn.version_id)
      query = @open[id]
      if query && %w[pass void].include?(unit.outcome)
        close!(query, unit.outcome == "pass" ? "resolved" : unit.void_reason)
        counts.closed = 1
      elsif query.nil? && unit.outcome == "fail" && unit.form.complete_at?(check.target_group, unit.row_no) && (old&.suppress.nil? || old.suppress != digest) && issuable?
        issue!(id, check.message)
        counts.issued = 1
      end
      counts
    end

    # 判定が変わったときだけ書く（変わらなければ前の判定の行のまま）
    def write(old, oid, form_id, row_no, outcome, digest, version_id)
      run_id = @run_kind == "batch" ? @check_run_id : nil
      if old.nil?
        return conn.select_value(INSERT_SQL, "Checks", [ @study_id, oid, form_id, row_no, outcome, digest, version_id, @run_kind, run_id ]).to_i
      end
      return old.id if [ old.outcome, old.digest, old.version_id ] == [ outcome, digest, version_id ]

      conn.select_value(UPDATE_SQL, "Checks", [ outcome, digest, version_id, @run_kind, run_id, @study_id, old.id ])
      old.id
    end

    # 無効にした・定義からなくなったチェックの判定（DS-06 7 章）。定義にないチェックは、判定を記録した版のまま void にする
    def void_stale(index)
      counts = Reconcile::Counts.zero
      @existing.each do |(oid, fi, _n), old|
        next if old.outcome == "void" || @locked.include?(fi)

        check = index.check(oid)
        next if check&.active

        version_id = check ? index.defn.version_id : old.version_id
        conn.select_value(UPDATE_SQL, "Checks", [ "void", nil, version_id, @run_kind, @run_kind == "batch" ? @check_run_id : nil,
                                                  @study_id, old.id ])
        if (query = @open[old.id])
          close!(query, check ? "check_inactive" : "check_removed")
          counts.closed += 1
        end
      end
      counts
    end

    def issuable?
      return @issuable unless @issuable.nil?

      @issuable = conn.select_value(ISSUABLE_SQL, "Checks", [ @study_id, @subject.id ]) == true
    end

    def issue!(result_id, message)
      text = (message || {}).slice("ja", "en").compact
      id = conn.select_value(QUERY_SQL, "Checks", [ @study_id, "qry_#{ULID.generate}", result_id, JSON.generate(text) ]).to_i
      @open[result_id] = id
    end

    def close!(query_id, reason)
      conn.select_value(CLOSE_SQL, "Checks", [ @study_id, query_id, I18n.t("checks.auto_close.#{reason}", locale: :ja) ])
      @open.delete(@open.key(query_id))
    end
  end
end
