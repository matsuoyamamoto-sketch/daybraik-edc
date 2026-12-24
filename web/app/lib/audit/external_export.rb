# frozen_string_literal: true

require "digest"
require "json"
require "stringio"
require "zlib"

module Audit
  # 監査証跡の外部保管（DS-01 7.7、URS-REC-005。段階 16 の 16-4。2026-12-18 のユーザーの選択「16-4 で 2 つとも作る」）。毎日の定期処理
  # （edc:jobs:audit_export）が、試験ごと（全体の区画 0 も）に、前回の続き（audit_exports の最後の to_seq の次）からその時点の末尾までの
  # 監査証跡を書き出し、範囲・最後のハッシュ・オブジェクトの SHA-256 とバージョン ID を audit_exports（追記のみ）に記録する。
  #
  #   1 行 = <hash の 16 進> TAB <canonical 文字列>（audit_canonical。DB の文字列をそのまま）。gzip（mtime 0）で .jsonl.gz に、
  #   同じ名前の .manifest.json に {study_oid, study_id, from_seq, to_seq, prev_hash, last_hash, rows, object_sha256, exported_at, request_id}
  #
  # - 1 つのオブジェクトは 100,000 行まで（多ければ続けて次のオブジェクトに）。
  # - 書き出す前に、最初の行の prev_hash が前回の最後のハッシュと、各行の prev_hash が前の行の hash と続くことを確かめる（続かなければ
  #   書き出さずにログに残す。連鎖の検証（ChainVerify）が知らせる）。
  # - DB から削除した試験（DS-13 9 章）は、切り離した監査証跡の末尾（purge_audit_seq・hash）の次から続ける（その間は追補に入っている）。
  #   削除の途中（purging）の試験は飛ばす（区画を切り離している間は行が見えない）。
  # - 保持期限（S3 の Object Lock）は、試験の満了日があればその日、なければ今日（日本時間）+ 保存期間（年数）。全体の区画は 25 年
  #   （URS-REC-002 の上限）。確定の後に満了日まで延ばす（DS-13 7.5。Archives::ObjectLock）。満了日を過ぎた後の行（満了前の通知・
  #   廃棄の申請と記録など。DS-13 11 章）は、過ぎた満了日ではなく今日 + 保存期間（段階 16 の 16-5。廃棄の記録を残すため）。
  # - 監査証跡に audit.export は書かない（記録は audit_exports に残る。書き出すたびに連鎖に 1 行増え、書き出しが終わらなくなるため）。
  #
  #   ExternalExport.run(study_id)   # => 書き出したオブジェクトの数（飛ばした試験は 0）
  #   ExternalExport.run_all!        # => { studies:, objects:, failed: }
  module ExternalExport
    class Error < StandardError; end

    ROWS_PER_OBJECT = 100_000
    GLOBAL_YEARS = 25
    ZERO = "0" * 64
    STUDY_SQL = "SELECT oid, retain_until, retention_years FROM studies WHERE id = $1"
    LAST_SQL = "SELECT to_seq, encode(last_hash, 'hex') FROM audit_exports WHERE study_id = $1 ORDER BY to_seq DESC LIMIT 1"
    CUT_SQL = <<~SQL.squish
      SELECT purge_audit_seq, encode(purge_audit_hash, 'hex') FROM study_archives
       WHERE study_id = $1 AND purge_audit_seq IS NOT NULL ORDER BY id DESC LIMIT 1
    SQL
    PURGING_SQL = "SELECT count(*) FROM study_archives WHERE study_id = $1 AND status = 'purging'"
    MAX_SQL = "SELECT max(seq) FROM audit_events WHERE study_id = $1"
    ROWS_SQL = <<~SQL.squish
      SELECT e.seq, encode(e.prev_hash, 'hex'), encode(e.hash, 'hex'), audit_canonical(e) FROM audit_events e
       WHERE e.study_id = $1 AND e.seq > $2 AND e.seq <= $3 ORDER BY e.seq LIMIT $4
    SQL
    INSERT_SQL = <<~SQL.squish
      INSERT INTO audit_exports (study_id, from_seq, to_seq, prev_hash, last_hash, object_key, object_version_id, object_sha256,
                                 retain_until, request_id)
      VALUES ($1, $2, $3, decode($4, 'hex'), decode($5, 'hex'), $6, $7, $8, $9, $10)
    SQL

    module_function

    def run(study_id, today: Time.current.in_time_zone("Asia/Tokyo").to_date)
      ctx = RequestContext.system(global_read: study_id.zero?)
      objects = 0
      loop do
        done = Db::Scope.write(ctx, studies: study_id.zero? ? [] : [ study_id ]) { |st| export_one(st.connection, ctx, study_id, today) }
        break unless done

        objects += 1
      end
      objects
    end

    def run_all!
      ids = ChainVerify.study_ids + [ 0 ]
      errors = {}
      counts = ids.map do |id|
        run(id)
      rescue StandardError => e
        errors[id] = e
        Rails.logger.error("[audit_export] 試験 #{id} の外部保管に失敗しました: #{e.class}: #{e.message}")
        nil
      end
      JobAlert.failed("audit_export", errors)
      { studies: ids.size, objects: counts.compact.sum, failed: errors.size }
    end

    # 1 つのオブジェクトを書き出して記録する。書き出すものがなければ false
    def export_one(conn, ctx, study_id, today)
      return false if conn.select_value(PURGING_SQL, "Audit", [ study_id ]).to_i.positive?

      from, prev = start_point(conn, study_id)
      upto = conn.select_value(MAX_SQL, "Audit", [ study_id ]).to_i
      return false if upto <= from

      rows = conn.select_rows(ROWS_SQL, "Audit", [ study_id, from, upto, ROWS_PER_OBJECT ]).map { |seq, *rest| [ seq.to_i, *rest ] }
      check_chain!(rows, from, prev)
      oid, retain = retention(conn, study_id, today)
      key = ExternalStore.free_key(ExternalStore.key(oid, today, rows.first[0], rows.last[0]))
      bytes = gzip(rows.map { "#{_1[2]}\t#{_1[3]}\n" }.join)
      sha = ::Digest::SHA256.hexdigest(bytes)
      version = ExternalStore.put(key, bytes)
      manifest = { "study_oid" => oid, "study_id" => study_id, "from_seq" => rows.first[0], "to_seq" => rows.last[0], "prev_hash" => prev,
                   "last_hash" => rows.last[2], "rows" => rows.size, "object_sha256" => sha, "exported_at" => Time.now.utc.iso8601,
                   "request_id" => ctx.request_id }
      ExternalStore.put(ExternalStore.manifest_key(key), JSON.generate(manifest))
      begin
        conn.exec_query(INSERT_SQL, "Audit", [ study_id, rows.first[0], rows.last[0], prev, rows.last[2], key, version, sha, retain,
                                               ctx.request_id ])
      rescue StandardError
        ExternalStore.remove(key)
        ExternalStore.remove(ExternalStore.manifest_key(key))
        raise
      end
      true
    end

    # 前回の続き（to_seq の次と最後のハッシュ）。DB から削除した試験は、切り離した末尾の次から
    def start_point(conn, study_id)
      to_seq, last = conn.select_rows(LAST_SQL, "Audit", [ study_id ]).first
      cut_seq, cut_hash = conn.select_rows(CUT_SQL, "Audit", [ study_id ]).first
      return [ cut_seq.to_i, cut_hash ] if cut_seq && cut_seq.to_i > to_seq.to_i

      to_seq ? [ to_seq.to_i, last ] : [ 0, ZERO ]
    end

    def check_chain!(rows, from, prev)
      expect_seq = from + 1
      rows.each do |seq, prev_hash, hash, _|
        raise Error, "監査証跡の連鎖が続きません（試験の連番 #{seq}）" unless seq == expect_seq && prev_hash == prev

        expect_seq += 1
        prev = hash
      end
    end

    # [試験 OID（全体は nil）, 保持期限]
    def retention(conn, study_id, today)
      return [ nil, today + GLOBAL_YEARS.years ] if study_id.zero?

      oid, retain_until, years = conn.select_rows(STUDY_SQL, "Audit", [ study_id ]).first
      [ oid, retain_until.present? && retain_until.to_date > today ? retain_until : today + years.to_i.years ]
    end

    def gzip(text)
      io = StringIO.new(+"", "wb")
      gz = Zlib::GzipWriter.new(io, Zlib::BEST_COMPRESSION)
      gz.mtime = 0
      gz.write(text)
      gz.close
      io.string
    end
  end
end
