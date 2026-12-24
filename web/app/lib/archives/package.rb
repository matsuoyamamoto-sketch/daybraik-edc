# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module Archives
  # 盲検の部分のファイル（DS-13 7.1・7.2）を一時のフォルダに書く。Build が 2 段で使う:
  #
  #   pkg = Package.new(archive:, dir:, spool:)   # spool: 症例 PDF の材料を置く一時のフォルダ（dir の外。finish が消す）
  #   pkg.collect(conn)   # 作成のトランザクション（REPEATABLE READ）の中で: archive_start（区切り）→ 表の行（db/<表>.jsonl・利用者の一覧
  #                       # db/users.jsonl）と監査証跡の連鎖（audit/audit_chain.tsv）→ data/ → 文書（documents/）・割付のシミュレーションの報告（rand_simulations/）。
  #                       # CRF と症例 PDF の材料も読む（症例 PDF の材料は spool に置く）
  #   pkg.finish          # コミットの後に: crf/・casebooks/・tools/verify_archive.py・manifest.json（JCS）
  #   # => { markers:, files: [{name, rows, bytes, sha256}]（manifest.json を含む）, manifest_sha256:, digests: {表: {rows, sha256}} }
  #
  # 行は DB が返す文字列をそのまま 1 行ずつ（LF）書き、要約値（7.3）も計算して manifest と archive_finish に渡す（DB が計算し直して照合する）
  class Package
    FORMAT = "edc-archive/1"
    START_SQL = "SELECT archive_start($1)::text"
    ROWS_SQL = "SELECT line FROM archive_table_rows($1, $2, $3::jsonb) ORDER BY n"
    STUDY_SQL = "SELECT oid, name_ja FROM studies WHERE id = $1"
    SPEC_SQL = "SELECT spec_json::text FROM study_versions WHERE study_id = $1 AND id = $2"
    DOCUMENTS_SQL = <<~SQL.squish
      SELECT id, doc_kind, protocol_version, file_name, content_type, encode(sha256, 'hex') AS sha256, storage_key,
             withdrawn_at IS NOT NULL AS withdrawn
        FROM protocol_documents WHERE study_id = $1 ORDER BY id
    SQL
    # 割付のシミュレーションの報告（DS-09 11 章。実際の割付・群を含まないため盲検の部分。DS-13 7.1）
    SIMULATIONS_SQL = <<~SQL.squish
      SELECT id, rand_id, study_version_id, report_ref, report_sha256 FROM rand_simulations
       WHERE study_id = $1 AND status = 'done' ORDER BY id
    SQL
    EXT = { "application/pdf" => "pdf", "application/vnd.openxmlformats-officedocument.wordprocessingml.document" => "docx" }.freeze
    COUNTED = /\.(jsonl|tsv)\z/

    attr_reader :casebooks

    def initialize(archive:, dir:, spool:)
      @archive = archive
      @spool = Spool.new(spool)
      @dir = Pathname(dir)
      @rows = {}
      @digests = {}
      @tables = {}
    end

    def collect(conn)
      start = JSON.parse(conn.select_value(START_SQL, "Archives", [ @archive["id"] ]))
      @markers = start["markers"]
      @oid, @study_name = conn.select_rows(STUDY_SQL, "Archives", [ study_id ]).first
      start["tables"].each { |t| @tables[t] = write_rows(conn, t, "db/#{t}.jsonl") }
      @chain = write_rows(conn, "audit_chain", "audit/audit_chain.tsv")
      data = DataPackage.new(conn, archive: @archive, study_oid: @oid, version_id: @markers["study_version_id"], snapshot: @markers["snapshot_at"])
      data.write_data(@dir.join("data")).each { |f| @rows["data/#{f[:path]}"] = f[:rows] }
      @key_open = data.key_open?
      @documents = write_documents(conn)
      @simulations = write_simulations(conn)
      spec = JSON.parse(conn.select_value(SPEC_SQL, "Archives", [ study_id, @markers["study_version_id"] ]))
      @crf = CrfPdfs.new(version_id: @markers["study_version_id"], study_oid: @oid, at: snapshot_time).collect
      @casebooks = Casebooks.new(archive: @archive, study_oid: @oid, study_name: @study_name, snapshot: @markers["snapshot_at"],
                                 sites: start["sites"], spool: @spool).collect(conn, spec)
      self
    end

    def finish
      @crf.render(@dir.join("crf"))
      @casebooks.render(@dir.join("casebooks"))
      @spool.clear
      FileUtils.mkdir_p(@dir.join("tools"))
      FileUtils.cp(Settings::VERIFIER, @dir.join("tools/verify_archive.py"))
      files = file_list
      text = EdcSpec::Jcs.dump(manifest(files))
      File.binwrite(@dir.join("manifest.json"), text)
      entry = { "name" => "manifest.json", "rows" => 0, "bytes" => text.bytesize, "sha256" => ::Digest::SHA256.hexdigest(text) }
      { markers: @markers, files: files + [ entry ], manifest_sha256: entry["sha256"], digests: @digests }
    end

    private

    def study_id = @archive["study_id"]
    def snapshot_time = Time.zone.parse(@markers["snapshot_at"]).in_time_zone("Asia/Tokyo")

    # 表の行（db/）・利用者の一覧・監査証跡の連鎖（audit/）。=> {rows, sha256, file}（連鎖は last_hash も）
    def write_rows(conn, table, name)
      @digests[table], last = LineFile.write(conn, ROWS_SQL, [ @archive["id"], table, @markers.to_json ], @dir.join(name))
      @rows[name] = @digests[table]["rows"]
      out = @digests[table].merge("file" => name)
      table == "audit_chain" ? out.merge("last_hash" => last&.split("\t", 2)&.first) : out
    end

    # 試験の文書（プロトコルの原本など。DS-03 9 章）。取り下げたものも入れる。保存したバイト列の SHA-256 を DB の記録と照合する
    def write_documents(conn)
      conn.select_all(DOCUMENTS_SQL, "Archives", [ study_id ]).map do |d|
        bytes = FileStore.read(d["storage_key"])
        raise Error, "文書 #{d['id']} の SHA-256 が記録と違います" unless ::Digest::SHA256.hexdigest(bytes) == d["sha256"]

        name = "documents/#{d['id']}_#{d['doc_kind']}_#{d['protocol_version'].gsub(/[^A-Za-z0-9_-]/, '_')}.#{EXT.fetch(d['content_type'])}"
        FileUtils.mkdir_p(@dir.join("documents"))
        File.binwrite(@dir.join(name), bytes)
        { "file" => name, "file_name" => d["file_name"], "doc_kind" => d["doc_kind"], "protocol_version" => d["protocol_version"],
          "sha256" => d["sha256"], "withdrawn" => d["withdrawn"] == true }
      end
    end

    # 割付のシミュレーションの報告（R の HTML）。保存したバイト列の SHA-256 を DB の記録と照合する。行は db/rand_simulations.jsonl
    def write_simulations(conn)
      conn.select_all(SIMULATIONS_SQL, "Archives", [ study_id ]).map do |r|
        bytes = FileStore.read(r["report_ref"])
        raise Error, "シミュレーション #{r['id']} の報告の SHA-256 が記録と違います" unless ::Digest::SHA256.hexdigest(bytes) == r["report_sha256"]

        name = "rand_simulations/#{r['id']}_#{r['rand_id'].gsub(/[^A-Za-z0-9_-]/, '_')}.html"
        FileUtils.mkdir_p(@dir.join("rand_simulations"))
        File.binwrite(@dir.join(name), bytes)
        { "file" => name, "id" => r["id"], "rand_id" => r["rand_id"], "study_version_id" => r["study_version_id"], "sha256" => r["report_sha256"] }
      end
    end

    # すべてのファイル（manifest.json はこの後に書くので入らない）。行数は .jsonl・.tsv（検証ツールが数える）と data/ の CSV
    def file_list
      @dir.glob("**/*").select(&:file?).map { _1.relative_path_from(@dir).to_s }.sort.map do |name|
        path = @dir.join(name)
        { "name" => name, "rows" => @rows.fetch(name, 0), "bytes" => File.size(path), "sha256" => ::Digest::SHA256.file(path).hexdigest }
      end
    end

    def manifest(files)
      { "format" => FORMAT, "archive" => @archive["number"], "study" => @oid, "study_name" => @study_name, "markers" => @markers,
        "retain_until" => @archive["retain_until"].to_s,
        "tables" => @tables, "audit_chain" => @chain, "files" => files, "documents" => @documents,
        "rand_simulations" => @simulations,
        "data" => DataPackage::OPTIONS.merge("include_identifiable" => true, "key_open" => @key_open),
        "casebooks" => Casebooks::CONTENTS.merge("sites" => @casebooks.sites),
        "generated_at" => Time.now.utc.iso8601, "tool" => Settings::TOOL }
    end

    class Error < StandardError; end
  end
end
