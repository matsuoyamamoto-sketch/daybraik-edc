# frozen_string_literal: true

module Release
  # パッケージの送付（DS-11 5.2）: manifest を JCS にして署名し（Release::Signer）、spec.yaml・spec.json と、manifest の
  # protocol_document.documents のプロトコルの原本（本番でも閲覧・MCP の protocol_get で渡す。DS-03 9 章。2026-12-14）と合わせた
  # .edcpkg を本番の受け取り箱（Release::Inbox）に置き、release_package_sent で送付を記録する（manifest.json の SHA-256・鍵 ID・保存キー）。
  # 置く処理は DB のトランザクションの外（ファイルを置いてから記録する。置けなければ記録しない）。
  # 同じパッケージがすでに置いてあれば（前の送付が記録の前に失敗した）、置き直さず、置いてあるものの値を記録する
  #
  #   Release::SendPackage.call(ctx, study:, package_no:)   # => Result(value: 保存キー)
  #
  # ctx は画面（release.request）か、BuildPackage の後のシステムの処理
  module SendPackage
    SENT_SQL = "SELECT 1 FROM release_package_sent($1, $2, $3, $4, $5)" # 戻り値のない関数（void）

    module_function

    def call(ctx, study:, package_no:)
      study_id = Integer(study.respond_to?(:id) ? study.id : study)
      Access::Policy.authorize!(ctx, "release.request", study: study_id) unless ctx.actor.system?
      oid, manifest, uat, originals = Db::Scope.read(ctx, studies: [ study_id ]) do
        pkg = ReleasePackage.find_by(study_id:, package_no: package_no.to_s) or raise ServiceError.new(:NOT_FOUND)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("release.errors.already_sent")) if pkg.sent_at || pkg.result

        [ Study.find(study_id).oid, pkg.manifest, StudyVersion.find_by!(study_id:, id: pkg.uat_version_id), originals(study_id, pkg.manifest) ]
      end
      files = existing(oid, package_no) || place(oid, package_no, manifest, uat, originals)
      sha = Digest::SHA256.hexdigest(files[:manifest_text])
      Db::Scope.write(ctx, studies: [ study_id ]) do
        ApplicationRecord.lease_connection.select_value(SENT_SQL, "Release", [ study_id, package_no, sha, files[:key_id], files[:key] ])
      end
      Result.success(files[:key])
    rescue ServiceError => e
      Result.failure(e.code, e.message, e.details)
    rescue ActiveRecord::StatementInvalid => e
      Db::Errors.failure(e)
    rescue Package::Invalid, Inbox::Error, SystemCallError, AwsCalls::Error, OpenSSL::PKey::PKeyError => e
      Rails.logger.error("[release] パッケージ #{package_no} を送れませんでした: #{e.class}: #{e.message}")
      Result.failure(:STATE_CONFLICT, I18n.t("release.errors.send_failed"), { reason_code: "RELEASE_SEND_FAILED" })
    end

    # 置いてあるもの（前の送付の途中で止まった）。署名を確かめ、その値を記録する
    def existing(oid, package_no)
      key = Inbox.key_for(oid, package_no)
      return nil unless Inbox.exist?(key)

      parsed = Package.parse(Inbox.read(key))
      key_id = Signer.verify(parsed.manifest_text, parsed.signature) or raise Package::Invalid, "置いてあるパッケージの署名を確かめられません"

      { key:, key_id:, manifest_text: parsed.manifest_text }
    end

    # manifest の原本（本文）の保存場所（SHA-256 => 保存キー）。使用可の原本に同じ SHA-256 がなければ送らない（取り下げた後など）
    def originals(study_id, manifest)
      docs = Array(manifest.dig("protocol_document", "documents"))
      rows = ProtocolDocument.current.where(study_id:, doc_kind: "protocol", scan_status: "clean",
                                            protocol_version: manifest.dig("protocol_document", "version").to_s).to_a
      docs.to_h do |d|
        row = rows.find { _1.sha256_hex == d["sha256"] } or raise Package::Invalid, "原本 #{d['file_name']} が使用可の原本にありません"
        [ d["sha256"], row.storage_key ]
      end
    end

    def place(oid, package_no, manifest, uat, originals)
      manifest_text = EdcSpec::Jcs.dump(manifest)
      spec_json = EdcSpec::Jcs.dump(uat.spec_json)
      # 本番の取り込みは、受け取ったバイト列の SHA-256 を manifest（= UAT 版の値）と照合する。ここで同じことを確かめる
      unless Digest::SHA256.digest(uat.spec_yaml) == uat.yaml_sha256 && Digest::SHA256.digest(spec_json) == uat.json_sha256
        raise Package::Invalid, "UAT 版の spec のハッシュが合いません（#{uat.label}）"
      end

      signature, key_id = Signer.sign(manifest_text)
      protocols = originals.transform_values { FileStore.read(_1) }
      bytes = Package.build(manifest_text:, signature:, spec_yaml: uat.spec_yaml, spec_json:, protocols:)
      { key: Inbox.put(oid, package_no, bytes), key_id:, manifest_text: }
    end
  end
end
