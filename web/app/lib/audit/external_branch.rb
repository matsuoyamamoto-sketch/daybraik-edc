# frozen_string_literal: true

require "digest"
require "json"
require "zlib"

module Audit
  # 復元で外れた外部保管の登録（DS-01 7.7、手順書 OP-02 4.2。OI-B28。2026-12-22 のユーザーの決定）。DB を前の時刻に戻すと、その後に書いた
  # 外部保管のオブジェクトが、DB の記録（audit_exports）にないまま残る。それを探して中身を確かめ、「外れた」という記録を外部保管の中に置く。
  # 管理タスク edc:audit:branch（lib/tasks/edc_audit.rake）だけが使う。
  #
  #   audit/<試験 OID>/_restore/<登録の時刻 UTC>.json
  #     {study_oid, study_id, branch_seq, branch_hash, objects: [{object, from_seq, to_seq, prev_hash, last_hash, object_sha256}],
  #      reinstated: [object], reason, performed_by, confirmed_by, registered_at, request_id}
  #
  # - 記録を DB でなく外部保管に置くのは、DB をもう一度戻しても失わず、DB を使わない検証ツール（audit_verify.py）が読めるようにするため。
  #   DB の監査証跡にも audit.export_branch（ファイルの SHA-256 付き）を残す。
  # - branch_seq は、外れたオブジェクトの行のうち DB と同じ最後の連番（分かれた時点）。流した人が、戻した直後の末尾と同じことを確かめる。
  # - 外れたと登録したものが、また DB の記録にある（後の時刻に戻し直した）ときは、reinstated に入れて取り消す。
  # - オブジェクトは消さず、書き換えない。
  #
  #   ExternalBranch.run(performed_by:, confirmed_by:, reason:, sha256: nil)
  #   # => { applied:, sha256:, studies: [{ study_id:, oid:, db_last_seq:, branch_seq:, branch_hash:, objects:, reinstated: }], unknown: [フォルダ] }
  #   sha256 がなければ探すだけ。あれば、探したときと同じことを確かめて登録する
  module ExternalBranch
    class Refused < StandardError; end

    EXPORTS_SQL = "SELECT object_key, object_sha256 FROM audit_exports WHERE study_id = $1"
    HASHES_SQL = "SELECT seq, encode(hash, 'hex') FROM audit_events WHERE study_id = $1 AND seq BETWEEN $2 AND $3"
    OBJECT_KEYS = %w[object from_seq to_seq prev_hash last_hash object_sha256].freeze

    module_function

    def run(performed_by:, confirmed_by:, reason:, sha256: nil)
      performed_by, confirmed_by, reason = [ performed_by, confirmed_by, reason ].map { _1.to_s.strip }
      raise Refused, "流す人と確かめる人は、別の人にしてください" if [ performed_by, confirmed_by ].any?(&:empty?) || performed_by == confirmed_by
      raise Refused, "理由は 5〜1000 文字で書いてください" unless reason.length.between?(5, 1000)

      plans = (ChainVerify.study_ids + [ 0 ]).filter_map { |id| read(id) { |conn| plan(conn, id) } }
      digest = ::Digest::SHA256.hexdigest(JSON.generate(plans.map { _1.except(:db_last_seq) }))
      raise Refused, "外れたオブジェクトが、探したときと違います。もう一度探してください" if sha256 && sha256 != digest

      plans.each { register!(_1, performed_by:, confirmed_by:, reason:) } if sha256
      { applied: !sha256.nil?, sha256: digest, studies: plans, unknown: unknown_folders }
    end

    # 1 つの試験の外れたオブジェクト。なければ nil
    def plan(conn, study_id)
      oid = oid_of(conn, study_id)
      recorded = conn.select_rows(EXPORTS_SQL, "Audit", [ study_id ]).to_h
      registered = registered_objects(oid)
      manifests = ExternalStore.object_keys(oid).map { [ _1, JSON.parse(ExternalStore.read(ExternalStore.manifest_key(_1))) ] }
      known = manifests.select { |key, m| recorded[key] == m["object_sha256"] }.map { |key, _| ExternalStore.relative(key) }
      reinstated = (registered & known).sort
      lost = manifests.reject { |key, _| (known + registered).include?(ExternalStore.relative(key)) }.sort_by { |key, m| [ m["from_seq"], key ] }
      return if lost.empty? && reinstated.empty?

      last = conn.select_value(ExternalExport::MAX_SQL, "Audit", [ study_id ]).to_i
      seq, hash = check!(conn, study_id, oid, lost)
      { study_id:, oid:, db_last_seq: last, branch_seq: seq, branch_hash: hash, reinstated:,
        objects: lost.map { |key, m| m.merge("object" => ExternalStore.relative(key)).slice(*OBJECT_KEYS) } }
    end

    # 外れたオブジェクトの中身（SHA-256・行の連鎖）と、DB か外れたオブジェクトから続くことを確かめ、DB と同じ最後の行 [連番, hash] を返す
    def check!(conn, study_id, oid, lost)
      ends = [ [ 0, ExternalExport::ZERO ] ]
      common = nil
      lost.each do |key, m|
        name = "#{oid || '全体'} の #{ExternalStore.relative(key)}"
        hashes = row_hashes(key, m) or raise Refused, "#{name}: 中身が manifest と合いません。登録せず、手順書 OP-03 で調べてください"
        start = [ m["from_seq"] - 1, m["prev_hash"] ]
        ours = conn.select_rows(HASHES_SQL, "Audit", [ study_id, start[0], m["to_seq"] ]).to_h { |s, h| [ s.to_i, h ] }
        # DB から削除した試験は、切り離した末尾の次から続く
        cut = conn.select_rows(ExternalExport::CUT_SQL, "Audit", [ study_id ]).first
        ends << [ cut[0].to_i, cut[1] ] if cut
        unless ends.include?(start) || ours[start[0]] == start[1]
          raise Refused, "#{name}: 前の行（連番 #{start[0]}）が DB とつながりません。登録せず、手順書 OP-03 で調べてください"
        end

        ends << [ m["to_seq"], m["last_hash"] ]
        same = hashes.select { |s, h| ours[s] == h }.max_by(&:first)
        same ||= start if ours[start[0]] == start[1] || start[0].zero? || (cut && start == [ cut[0].to_i, cut[1] ])
        common = same if same && (common.nil? || same[0] > common[0])
      end
      common || [ nil, nil ]
    end

    # { 連番 => hash }。SHA-256・行の連鎖・範囲が manifest と合わなければ nil
    def row_hashes(key, manifest)
      bytes = ExternalStore.read(key)
      return unless ::Digest::SHA256.hexdigest(bytes) == manifest["object_sha256"]

      prev = manifest["prev_hash"]
      rows = Zlib.gunzip(bytes).force_encoding(Encoding::UTF_8).each_line(chomp: true).with_index(manifest["from_seq"]).to_h do |line, seq|
        hash, canonical = line.split("\t", 2)
        return nil unless canonical && ::Digest::SHA256.hexdigest([ prev ].pack("H*") + canonical.b) == hash && JSON.parse(canonical)["seq"] == seq

        [ seq, prev = hash ]
      end
      rows if rows.size == manifest["rows"] && rows.keys.last == manifest["to_seq"] && prev == manifest["last_hash"]
    end

    # いま外れたと登録されているもの（登録の順に足し、取り消しを引く）
    def registered_objects(oid)
      ExternalStore.branch_keys(oid).map { JSON.parse(ExternalStore.read(_1)) }.reduce([]) do |list, r|
        (list | r["objects"].map { _1["object"] }) - r["reinstated"]
      end
    end

    def register!(plan, performed_by:, confirmed_by:, reason:)
      ctx = RequestContext.system(global_read: plan[:study_id].zero?)
      now = Time.now.utc
      body = { "study_oid" => plan[:oid], "study_id" => plan[:study_id], "branch_seq" => plan[:branch_seq], "branch_hash" => plan[:branch_hash],
               "objects" => plan[:objects], "reinstated" => plan[:reinstated], "reason" => reason, "performed_by" => performed_by,
               "confirmed_by" => confirmed_by, "registered_at" => now.iso8601(6), "request_id" => ctx.request_id }
      key = ExternalStore.branch_key(plan[:oid], now)
      bytes = JSON.generate(body)
      placed = false
      Db::Scope.write(ctx, studies: plan[:study_id].zero? ? [] : [ plan[:study_id] ]) do
        Audit.record(action: "audit.export_branch", study: plan[:study_id].zero? ? :global : plan[:study_id], reason:,
                     new_value: { file: ExternalStore.relative(key), sha256: ::Digest::SHA256.hexdigest(bytes), branch_seq: plan[:branch_seq],
                                  objects: plan[:objects].size, reinstated: plan[:reinstated].size, performed_by:, confirmed_by: })
        Audit.flush!
        ExternalStore.put(key, bytes)
        placed = true
      end
    rescue StandardError
      ExternalStore.remove(key) if placed
      raise
    end

    # 外部保管にあって、戻した DB にない試験のフォルダ（戻した時刻の後に作った試験）。登録はできないので、知らせるだけ
    def unknown_folders
      ids = ChainVerify.study_ids
      oids = Db::Scope.read(RequestContext.system(global_read: true), studies: ids) { Study.pluck(:oid) }
      ExternalStore.folders - oids - [ "_global" ]
    end

    def oid_of(conn, study_id)
      study_id.zero? ? nil : conn.select_rows(ExternalExport::STUDY_SQL, "Audit", [ study_id ]).first.first
    end

    def read(study_id)
      Db::Scope.read(RequestContext.system(global_read: study_id.zero?), studies: study_id.zero? ? [] : [ study_id ]) do
        yield ApplicationRecord.lease_connection
      end
    end
  end
end
