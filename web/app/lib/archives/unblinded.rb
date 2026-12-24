# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tmpdir"

module Archives
  # 非盲検の部分（DS-13 決定 14・7.6）: 盲検の部分ができた（built）後に、非盲検の接続（edc_unblinded）の REPEATABLE READ で割付群などの
  # 表の行を読み、db_unblinded/<表>.jsonl と db_unblinded/manifest.json（形式 edc-archive-unblinded/1）を置く。コミットの後に
  # READ COMMITTED の別のトランザクションで unblinded.archive_unblinded_finish（DB が要約値を計算し直して照合し、unblinded.archive_parts に
  # だけ残す。監査証跡には表・行・ファイルの数だけ）。表の一覧は主の接続で登録（edc_archive_tables）から読む
  #
  #   Unblinded.build(ctx, archive)
  module Unblinded
    FORMAT = "edc-archive-unblinded/1"
    TABLES_SQL = "SELECT table_name FROM edc_archive_tables WHERE schema_name = 'unblinded' AND class = 'data' ORDER BY table_name"
    ROWS_SQL = "SELECT line FROM unblinded.archive_unblinded_rows($1, $2) ORDER BY n"
    FINISH_SQL = "SELECT unblinded.archive_unblinded_finish($1, $2::jsonb, $3, $4::jsonb)"

    module_function

    def build(ctx, archive)
      study_id = archive["study_id"].to_i
      tables = Db::Scope.read(ctx, studies: [ study_id ]) { |st| st.connection.select_values(TABLES_SQL, "Archives") }
      Dir.mktmpdir("edc-archive-u-") do |tmp|
        dir = Pathname(tmp)
        files = []
        digests = {}
        Db::Scope.unblinded(ctx, studies: [ study_id ], isolation: :repeatable_read) do |st|
          Build.extend_time!(st.connection)
          tables.each do |t|
            name = "db_unblinded/#{t}.jsonl"
            digests[t], = LineFile.write(st.connection, ROWS_SQL, [ archive["id"], t ], dir.join(name))
            files << entry(dir, name, digests[t]["rows"])
          end
        end
        manifest = { "format" => FORMAT, "archive" => archive["number"],
                     "tables" => tables.to_h { [ _1, digests[_1].merge("file" => "db_unblinded/#{_1}.jsonl") ] }, "files" => files }
        File.binwrite(dir.join("db_unblinded/manifest.json"), EdcSpec::Jcs.dump(manifest))
        man = entry(dir, "db_unblinded/manifest.json", 0)
        Store.place(archive["object_prefix"], dir)
        Db::Scope.unblinded(ctx, studies: [ study_id ]) do |st|
          Build.extend_time!(st.connection)
          st.connection.select_value(FINISH_SQL, "Archives", [ archive["id"], (files + [ man ]).to_json, man["sha256"], digests.to_json ])
        end
      end
    end

    def entry(dir, name, rows)
      path = dir.join(name)
      { "name" => name, "rows" => rows, "bytes" => File.size(path), "sha256" => ::Digest::SHA256.file(path).hexdigest }
    end
  end
end
