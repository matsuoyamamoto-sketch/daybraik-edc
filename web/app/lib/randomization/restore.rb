# frozen_string_literal: true

require "digest"
require "json"

module Randomization
  # 失った割付の入れ直し（DS-09 5.8・決定 25。OI-B26）。DB を前の時刻に戻した後に、元の割付を割付順に入れる管理タスク
  # edc:rand:restore_file・edc:rand:restore（lib/tasks/edc_rand.rake）だけが使う。接続は edc_migrator（SET ROLE edc_owner）。
  # DB の関数 rand_restore_allocation が、割付と同じ計算を元の乱数値で行い、元の記録と 1 つでも違えば断る。
  #
  #   Restore.dump(conn, oid: "EX-001")          # => 記録の行（JSON Lines。群を含む）。壊れた DB で流す。割付群の出力の zip にも同じ行が入る
  #   Restore.run(conn, oid:, text:, performed_by:, confirmed_by:, reason:, sha256: nil)
  #   # => { study_id:, sha256:, applied:, existing:, rows: [{ seq:, allocation_no:, subject_no:, subject_id:, rand_id: }] }
  #   sha256 がなければ試すだけ（すべて取り消す）。あれば、ファイルと同じことを確かめて入れる。すべて入れるか、1 件も入れない
  #
  # 表示・例外に群は書かない
  module Restore
    class Refused < StandardError; end

    ROWS_SQL = "SELECT line::text FROM unblinded.rand_restore_rows($1) ORDER BY seq"
    RESTORE_SQL = "SELECT out_seq, out_allocation_no, out_subject_id FROM rand_restore_allocation($1, $2::jsonb, $3, $4, $5, $6)"
    # DB にもう（まだ）ある割付が、ファイルと同じ割付かを比べる項目（割付をした人のログイン ID は後で変わりうるため比べない）
    SAME = %w[seq allocation_no site_code subject_no stage rand_id design_digest allocated_on stratum levels arm u v list_seq].freeze

    module_function

    def dump(conn, oid:)
      conn.select_values(ROWS_SQL, "Randomization", [ scope!(conn, oid) ])
    end

    def run(conn, oid:, text:, performed_by:, confirmed_by:, reason:, sha256: nil)
      digest = Digest::SHA256.hexdigest(text)
      raise Refused, "ファイルの SHA-256 が、試したときの値と違います" if sha256 && sha256 != digest

      rows = parse(text)
      result = nil
      conn.transaction do
        study_id = scope!(conn, oid)
        present = conn.select_values(ROWS_SQL, "Randomization", [ study_id ]).map { JSON.parse(_1) }
        lost = lost_rows(rows, present)
        done = lost.map { |r| restore!(conn, study_id, r, performed_by, confirmed_by, reason, digest) }
        result = { study_id:, sha256: digest, applied: !sha256.nil?, existing: present.size, rows: done }
        raise ActiveRecord::Rollback unless sha256
      end
      result
    end

    # 割付順に 1 から抜けなく並ぶ JSON Lines
    def parse(text)
      rows = text.dup.force_encoding(Encoding::UTF_8).each_line(chomp: true).reject(&:empty?).map { JSON.parse(_1) }
      raise Refused, "ファイルに割付の記録がありません" if rows.empty? || !rows.all?(Hash)
      raise Refused, "割付順が 1 から抜けなく並んでいません" unless rows.map { _1["seq"] } == (1..rows.size).to_a

      rows
    rescue JSON::ParserError, ArgumentError
      raise Refused, "ファイルが JSON Lines の形ではありません"
    end

    # DB にある割付がファイルの先頭と同じことを確かめ、残り（失った割付）を返す。戻した後に新しく割り付けていれば、ここで止まる
    def lost_rows(rows, present)
      present.each do |have|
        row = rows[have["seq"] - 1]
        next if row && have.values_at(*SAME) == row.values_at(*SAME)

        raise Refused, "割付順 #{have['seq']}（#{have['allocation_no']}）が、DB とファイルで違います。戻した後に割り付けた症例がないか、試験と" \
                       "ファイルの組が正しいかを確かめてください"
      end
      rows.drop(present.size)
    end

    def restore!(conn, study_id, row, performed_by, confirmed_by, reason, digest)
      got = conn.select_one(RESTORE_SQL, "Randomization", [ study_id, row.to_json, performed_by, confirmed_by, reason, digest ])
      { seq: got["out_seq"], allocation_no: got["out_allocation_no"], subject_no: row["subject_no"], subject_id: got["out_subject_id"],
        rand_id: row["rand_id"] }
    rescue ActiveRecord::StatementInvalid => e
      message = e.cause&.message.to_s.lines.first.to_s.strip.delete_prefix("ERROR:").strip
      raise Refused, "割付順 #{row['seq']}（#{row['allocation_no']}、症例 #{row['subject_no']}）: #{message}"
    end

    # OID から試験を引き、その試験だけの文脈（経路 system・操作者はシステム）にする
    def scope!(conn, oid)
      ids = (1..conn.select_value(Archives::Purge::LAST_ID_SQL).to_i).to_a
      Archives::Purge.context!(conn, ids)
      study_id, = conn.select_rows(Archives::Purge::STUDY_SQL, "Randomization", [ oid.to_s ]).first
      raise Refused, "試験 #{oid} がありません" unless study_id

      Archives::Purge.context!(conn, [ study_id ])
      study_id.to_i
    end
  end
end
