# frozen_string_literal: true

require_relative "edc_demo_study"

# 性能の試し（DS-14 11 章）の大きな架空の試験。画面と同じ経路で TEMPLATES 例を作り、その行を SQL で SUBJECTS 例まで増やす。
# 増やすときだけ、管理者の接続（edc:db:rebuild と同じ EDC_DB_ADMIN）でトリガと外部キーの検査を止める。専用の DB edc_perf でだけ動かす
module EdcPerfStudy
  module_function

  TABLES = %w[subjects event_instances form_instances item_group_rows item_data check_results queries].freeze
  REFS = { "subject_id" => "subjects", "event_instance_id" => "event_instances", "form_instance_id" => "form_instances",
           "check_result_id" => "check_results" }.freeze
  TARGETS = %w[subjects event_instances form_instances item_data queries].to_h { [ _1.singularize, _1 ] }.freeze
  LAB_ITEMS = 30
  VISITS = %w[SCR RAND W4].freeze # EOT は開くだけ（保存の時間を測るとき、30 項目のフォームを新しく作るため）

  def guard!
    abort "RAILS_ENV=test・EDC_DB_NAME=edc_perf でだけ使えます" unless Rails.env.test? && ENV["EDC_DB_NAME"] == "edc_perf"
    $stdout.sync = true
    ActiveRecord::Base.logger = nil
    Rails.logger.level = :error
  end

  # 例の spec に、30 項目の検査のフォーム LB を足し、各 Visit に入れる
  def spec
    items = (1..LAB_ITEMS).map do |i|
      "          - {oid: #{format('LBPERF%02d', i)}, label: {ja: 検査 #{i}, en: Test #{i}}, data_type: float, not_submitted: true}\n"
    end
    form = "  - oid: LB\n    name: {ja: 臨床検査（性能）, en: Lab (performance)}\n    domains: [LB]\n    item_groups:\n" \
           "      - oid: LB_MAIN\n        items:\n#{items.join}\n"
    yaml = EdcDemoStudy::SAMPLE_SPEC.read
    yaml = yaml.sub(/^  - oid: VS\n/) { "#{form}#{_1}" }
    [ "[IC, DM, IE, VS, ECOG]", "[VS]", "[VS, ECOG]", "[VS, ECOG, DSEOT]" ].each do |list|
      yaml = yaml.sub("    forms: #{list}\n") { "    forms: #{list.sub(']', ', LB]')}\n" }
    end
    yaml
  end

  # 改訂（DS-11 8 章の試し）: 検査の表示名（relabel）、年齢の自動計算の式（recheck。値が変わる）
  def revised_spec(seq)
    changes = { "検査 1, en: Test 1}" => "検査 1（改訂 #{seq}）, en: Test 1 rev #{seq}}",
                'derivation: "age(DM.BRTHDAT, IC.DSSTDAT)"' => %(derivation: "age(DM.BRTHDAT, IC.DSSTDAT) + #{seq}") }
    changes.inject(spec) do |yaml, (from, to)|
      raise "例の spec に #{from} がありません" unless yaml.include?(from)

      yaml.sub(from) { to }
    end
  end

  # 本番の移行（release_migrate_form）が 1 トランザクションで行う、フォーム 1 種類の付け替えの時間（秒）。測ったら取り消す
  def retarget_times(study_id, oids)
    c = admin
    c.exec("BEGIN")
    c.exec("SET LOCAL ROLE edc_owner")
    c.exec("SELECT set_config('app.study_ids', '{#{study_id}}', true), set_config('app.user_id', '#{User::SYSTEM_ID}', true), " \
           "set_config('app.channel', 'system', true)")
    first = c.exec("SELECT min(id) FROM study_versions WHERE study_id = #{study_id} AND kind = 'uat'").getvalue(0, 0)
    oids.to_h do |oid|
      from = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      c.exec_params("SELECT n FROM edc_release_retarget($1, $2, $3)", [ study_id, first, oid ])
      [ oid, Process.clock_gettime(Process::CLOCK_MONOTONIC) - from ]
    end
  ensure
    c&.exec("ROLLBACK")
  end

  # 要素の多い spec（DS-03 17 章 No.4 の試し）: 40 項目のフォームを FORMS 個足す。mark は改訂ごとに変える 1 項目の表示名
  def big_spec(forms:, mark:)
    oids = (0...forms).map { |n| "LB#{(65 + (n / 26)).chr}#{(65 + (n % 26)).chr}" }
    yaml = oids.map do |oid|
      items = (1..40).map do |i|
        label = oid == "LBAA" && i == 1 ? "検査 #{mark}" : "検査 #{oid} #{i}"
        "          - {oid: #{oid}#{format('%02d', i)}, label: {ja: #{label}, en: Test #{oid} #{i}}, data_type: float, unit: {ja: mg/dL, en: mg/dL}, not_submitted: true}\n"
      end
      "  - oid: #{oid}\n    name: {ja: 検査 #{oid}, en: Lab #{oid}}\n    domains: [LB]\n    item_groups:\n      - oid: #{oid}_MAIN\n        items:\n#{items.join}\n"
    end
    spec.sub(/^  - oid: VS\n/) { "#{yaml.join}#{_1}" }.sub("ECOG, LB]\n") { "ECOG, LB, #{oids.join(', ')}]\n" }
  end

  # 下書きの改訂の行を SQL で TOTAL 件まで写す（トリガと外部キーの検査を止める。改訂ごとの中身は同じ）
  def copy_revisions!(study_id, total)
    c = admin
    c.exec("SET session_replication_role = replica")
    src, seq = c.exec("SELECT id, seq FROM study_versions WHERE study_id = #{study_id} AND kind = 'draft' ORDER BY seq DESC LIMIT 1").values.first
    cols = c.exec("SELECT string_agg(quote_ident(attname), ', ') FROM pg_attribute WHERE attrelid = 'study_versions'::regclass AND attnum > 0 " \
                  "AND NOT attisdropped AND attgenerated = '' AND attname NOT IN ('id', 'seq', 'based_on_id')").getvalue(0, 0)
    ecols = c.exec("SELECT string_agg(quote_ident(attname), ', ') FROM pg_attribute WHERE attrelid = 'spec_elements'::regclass AND attnum > 0 " \
                   "AND NOT attisdropped AND attname <> 'version_id'").getvalue(0, 0)
    prev = src
    ((seq.to_i + 1)..total).each do |n|
      id = c.exec("INSERT INTO study_versions (seq, based_on_id, #{cols}) SELECT #{n}, #{prev}, #{cols} FROM study_versions WHERE id = #{src} RETURNING id").getvalue(0, 0)
      c.exec("INSERT INTO spec_elements (version_id, #{ecols}) SELECT #{id}, #{ecols} FROM spec_elements WHERE study_id = #{study_id} AND version_id = #{src}")
      prev = id
    end
    c.exec("VACUUM ANALYZE spec_elements")
    c.exec("VACUUM ANALYZE study_versions")
  end

  # => [spec_elements のこの試験の区画（索引も）, study_versions（全試験。TOAST も）, 要素の行数]（バイト）
  def spec_sizes(study_id)
    admin.exec("SELECT pg_total_relation_size('spec_elements_s#{study_id}'), pg_total_relation_size('study_versions'), " \
               "(SELECT count(*) FROM spec_elements_s#{study_id})").values.first.map(&:to_i)
  end

  def lab_rows(seed) = row("LB_MAIN", (1..LAB_ITEMS).to_h { |i| [ format("LBPERF%02d", i), (((seed * 7) + (i * 13)) % 900 / 10.0).to_s ] })
  def row(group, values) = { group => [ { "row_no" => 1, "values" => values.transform_values { { "value" => _1 } } } ] }

  def prepare!(subjects:, templates:, sites:)
    demo = EdcDemoStudy
    dm, lead, pi, crc, monitor = %w[dm lead pi crc monitor].map { demo.demo_user!("perf.#{_1}", "性能の試し #{_1}").first }
    study = demo.create_study!(oid: "PERF-001", name: "性能の試しの架空試験", dm:, lead:, yaml: spec)
    demo.grant!(study.id, lead, "LEAD_DM")
    demo.grant!(study.id, monitor, "MONITOR")
    list = Array.new(sites) do |i|
      demo.enrolling_site!(study.id, dm, format("%03d", i + 1), "架空病院 #{i + 1}", pi).tap { demo.grant!(study.id, crc, "CRC", _1.site_id) }
    end
    templates.times { |n| template!(study.id, crc, list.first, n) }
    grow!(study.id, subjects, list.map(&:id))
    study.id
  end

  # 1 例: 同意〜組み入れ、Visit ごとの VS・ECOG・LB、有害事象 5 行。2 例に 1 例は、4 週の血圧を範囲の外にしてシステムクエリを出す
  def template!(study_id, crc, site, n)
    demo = EdcDemoStudy
    day = Date.current.iso8601
    subject = demo.ready_subject!(study_id, crc, site, ecog: (n % 3).to_s, sex: %w[M F][n % 2], birth: "19#{40 + n % 40}-04-01")
    VISITS.each do |oid|
      ev = demo.sys([ study_id ]) { EventInstance.find_by(study_id:, subject_id: subject.id, event_oid: oid) } ||
           demo.open_event!(study_id, crc, subject, oid)
      vs = { "VSDAT" => day, "SYSBP" => (oid == "W4" && n.even? ? 210 : 110 + n).to_s, "DIABP" => (70 + n % 10).to_s, "PULSE" => "72", "WEIGHT" => "60.#{n % 10}" }
      demo.save_form!(study_id, crc, ev, "VS", row("VS_MAIN", vs), complete: true)
      demo.save_form!(study_id, crc, ev, "ECOG", row("ECOG_MAIN", "RSDAT" => day, "ECOG101" => "1"), complete: true) if oid == "W4"
      demo.save_form!(study_id, crc, ev, "LB", lab_rows(n), complete: true)
    end
    demo.open_event!(study_id, crc, subject, "EOT")
    ae = Array.new(5) do |i|
      { "key" => "n#{i + 1}", "values" => { "AETERM" => { "value" => "架空の事象 #{i + 1}" }, "AESTDAT" => { "value" => day },
                                           "AEONGO" => { "value" => "Y" }, "AETOXGR" => { "value" => "1" } } }
    end
    demo.save_form!(study_id, crc, demo.log_event(subject), "AE", { "AE_MAIN" => ae })
  end

  def admin = @admin ||= PG.connect("#{ENV.fetch('EDC_DB_ADMIN', '').sub(/\bdbname=\S+/, '')} dbname=edc_perf".strip)

  # 終了の申請・承認の手順（ロック・クエリの解決・署名）を飛ばして、終了した試験と、作成を待つアーカイブの行を作る
  def close_for_archive!(study_id)
    c = admin
    c.exec("SET session_replication_role = replica")
    c.exec_params("UPDATE studies SET status = 'closed', closed_at = now(), retain_until = current_date + 5500 WHERE id = $1", [ study_id ])
    number = "arc_#{ULID.generate}"
    c.exec_params(<<~SQL, [ study_id, number, Edc::Ids.request_id ]).getvalue(0, 0).to_i
      INSERT INTO study_archives (study_id, number, status, close_request_id, requested_by, requested_audit_seq, request_id, retain_until, object_prefix)
      SELECT s.id, $2, 'requested', 1, 1, 1, $3, s.retain_until, 'archive/' || s.oid || '/' || $2 FROM studies s WHERE s.id = $1 RETURNING id
    SQL
  ensure
    c&.exec("SET session_replication_role = origin")
  end

  def grow!(study_id, subjects, site_ids)
    c = admin
    c.exec("SET session_replication_role = replica")
    # 試験が進んだ形にする（増やす前の元の症例だけ）。どれも今日のままだと、KRI の未入力・期限超過が 0 件になり、その集計の時間を測れない
    c.exec("UPDATE event_instances SET opened_at = opened_at - interval '100 days' WHERE study_id = #{study_id}")
    c.exec("UPDATE subjects SET status = 'randomized', enrolled_on = current_date - 100 - (id % 200)::int, " \
           "randomized_on = current_date - 99 - (id % 200)::int WHERE study_id = #{study_id}")
    span = TABLES.to_h do |t|
      lo, hi, top = c.exec("SELECT min(id) FILTER (WHERE study_id = #{study_id}), max(id) FILTER (WHERE study_id = #{study_id}), max(id) FROM #{t}")
                     .values.first.map(&:to_i)
      [ t, { lo:, size: hi - lo + 1, top: } ]
    end
    base = c.exec("SELECT count(*) FROM subjects WHERE study_id = #{study_id}").getvalue(0, 0).to_i
    copies = (subjects.to_f / base).ceil - 1
    moved = ->(t, col) { "(#{span[t][:top]} + x.#{col} - #{span[t][:lo]} + 1 + (k - 1) * #{span[t][:size]}::bigint)" }
    c.exec("BEGIN")
    TABLES.each { |t| c.exec(copy_sql(c, t, study_id, copies, site_ids, base, moved)) }
    grow_audit!(c, study_id, copies, moved)
    c.exec("COMMIT")
    TABLES.each do |t|
      seq = c.exec("SELECT coalesce(pg_get_serial_sequence('#{t}', 'id'), '#{t}_id_seq')").getvalue(0, 0)
      c.exec("SELECT setval('#{seq}', (SELECT max(id) FROM #{t}))")
    end
    c.exec("SET session_replication_role = origin")
    c.exec("VACUUM ANALYZE") # 運用中の DB（自動の VACUUM が済んだ状態）に合わせる
  end

  def columns(conn, table)
    conn.exec("SELECT attname FROM pg_attribute WHERE attrelid = '#{table}'::regclass AND attnum > 0 AND NOT attisdropped ORDER BY attnum")
        .column_values(0)
  end

  def copy_sql(conn, table, study_id, copies, site_ids, base, moved)
    cols = columns(conn, table)
    nth = "((k * #{base} + dense_rank() OVER (PARTITION BY k ORDER BY x.id)))"
    exprs = cols.map do |col|
      next moved.call(table, "id") if col == "id"
      next moved.call(REFS[col], col) if REFS[col]
      next "'qry_' || left(upper(md5(x.number || k)), 26)" if table == "queries" && col == "number"
      next "'P' || lpad(#{nth}::text, 6, '0')" if table == "subjects" && col == "subject_no"
      next "(ARRAY[#{site_ids.join(',')}]::bigint[])[1 + (#{nth} % #{site_ids.size})]" if table == "subjects" && col.end_with?("study_site_id")

      "x.#{col}"
    end
    "INSERT INTO #{table} (#{cols.join(', ')}) SELECT #{exprs.join(', ')} FROM #{table} x CROSS JOIN generate_series(1, #{copies}) k " \
      "WHERE x.study_id = #{study_id}"
  end

  # 監査証跡。連番と連鎖のハッシュ（DS-01 7.5）は、本物と同じ audit_canonical から計算する
  def grow_audit!(conn, study_id, copies, moved)
    cols = columns(conn, "audit_events")
    last, head = conn.exec("SELECT last_seq, encode(last_hash, 'hex') FROM audit_heads WHERE study_id = #{study_id}").values.first
    target = "CASE x.target_type #{TARGETS.map { |type, t| "WHEN '#{type}' THEN #{moved.call(t, 'target_id')}" }.join(' ')} ELSE x.target_id END"
    exprs = cols.map do |col|
      { "seq" => "#{last} + row_number() OVER (ORDER BY k, x.seq)", "subject_id" => moved.call("subjects", "subject_id"), "target_id" => target,
        "prev_hash" => "'\\x00'::bytea", "hash" => "'\\x00'::bytea" }.fetch(col, "x.#{col}")
    end
    conn.exec("CREATE FUNCTION pg_temp.link(bytea, text) RETURNS bytea LANGUAGE sql IMMUTABLE AS " \
              "$$ SELECT sha256($1 || convert_to($2, 'UTF8')) $$")
    conn.exec("CREATE AGGREGATE pg_temp.chain(text) (sfunc = pg_temp.link, stype = bytea, initcond = '\\x#{head}')")
    conn.exec("CREATE TEMP TABLE grown ON COMMIT DROP AS SELECT #{cols.zip(exprs).map { |col, e| "#{e} AS #{col}" }.join(', ')} " \
              "FROM audit_events x CROSS JOIN generate_series(1, #{copies}) k WHERE x.study_id = #{study_id} AND x.subject_id IS NOT NULL")
    rest = (cols - %w[prev_hash hash]).map { "g.#{_1}" }.join(", ")
    conn.exec(<<~SQL)
      INSERT INTO audit_events (#{(cols - %w[prev_hash hash]).join(', ')}, prev_hash, hash)
      SELECT #{rest}, coalesce(lag(h) OVER (ORDER BY seq), '\\x#{head}'::bytea), h
        FROM (SELECT g.*, pg_temp.chain(audit_canonical(ROW(#{cols.map { "g.#{_1}" }.join(', ')})::audit_events)) OVER (ORDER BY g.seq) AS h FROM grown g) g
    SQL
    conn.exec("UPDATE audit_heads SET (last_seq, last_hash) = (SELECT seq, hash FROM audit_events WHERE study_id = #{study_id} " \
              "ORDER BY seq DESC LIMIT 1) WHERE study_id = #{study_id}")
  end
end
