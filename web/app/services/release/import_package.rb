# frozen_string_literal: true

module Release
  # 本番の取り込み（DS-11 6 章）。ワーカー（経路 system）が受け取り箱（Release::Inbox）のパッケージを古い順に取り込む:
  #   1. processed/ へ移す（2 つのワーカーが同じものを取り込まない）
  #   2. zip を安全に開き（Release::Package）、manifest.json の署名を信頼する公開鍵で確かめる（Release::Signer。鍵 ID を記録する）
  #   3. manifest の試験 OID の試験に release_import（manifest の形・重複・ハッシュ・試験・承認待ち・移行中・基準と番号・変更の一覧・
  #      移行の可否・影響の集計を DB が確かめ、公開の申請と取り込みの記録・監査証跡 release.import を作る）。本番環境の試験は
  #      本番環境の試験の作成の画面で作る（段階 18。2026-12-19）ため、ない試験は断り、spec の規制の区分・盲検化が試験と違えば断る
  #      （UAT の spec の取り込みと同じ確かめ。StudyBuild::PlanSpec）。同じトランザクションで
  #      パッケージのプロトコルの原本を本番の原本として登録する（ProtocolDocuments::Receive。DS-03 9 章。2026-12-14）
  #   4. 試験の release.approve を持つ人に「承認待ちの公開の申請」をメールで知らせる（ユーザーの決定 2026-12-11）
  # 取り込めなかったものは failed/ へ移して理由を書き、ログと全体の管理者（user.admin）へのメールに出す（申請は作らない）。
  # 署名と置き場所を確かめられたパッケージなら、UAT に「取り込めなかった」結果の知らせも送る（Release::SendResult.import_failed。
  # 2026-12-13。同じパッケージの 2 度目は送らない）。
  # 取り込み済みのパッケージ（RELEASE_DUPLICATE）は processed/ に置いたまま何もしない
  #
  #   Release::ImportPackage.run_inbox!   # => [Outcome, ...]
  #   Release::ImportPackage.import(key)  # => Outcome（別のワーカーが先に移していれば nil）
  module ImportPackage
    Outcome = Data.define(:key, :status, :study_id, :change_request_id, :message)
    IMPORT_SQL = "SELECT release_import($1, $2, $3, $4, $5, $6)"
    APPROVERS_SQL = <<~SQL.squish
      SELECT DISTINCT u.email, u.locale, u.time_zone FROM access_effective_permissions p JOIN users u ON u.id = p.user_id
       WHERE p.study_id = $1 AND p.permission = 'release.approve' AND p.site_id IS NULL AND u.kind = 'human' AND u.email IS NOT NULL
       ORDER BY u.email
    SQL

    class Rejected < StandardError; end

    module_function

    def run_inbox! = Inbox.pending.filter_map { import(_1) }

    def import(key)
      verified = nil
      claimed = Inbox.claim(key) or return nil
      files = Package.parse(Inbox.read(claimed))
      key_id = Signer.verify(files.manifest_text, files.signature) or raise Rejected, I18n.t("release.import.bad_signature")
      oid = manifest_oid(files.manifest_text)
      raise Rejected, I18n.t("release.import.folder_mismatch", oid:) unless claimed.split("/")[1] == oid

      # ここから後に取り込めなければ、UAT に却下の知らせを送る（置き場所の違うものは送らない: 同じパッケージを正しい場所から
      # 取り込んでいることがあるため。同じパッケージの 2 度目の取り込み（RELEASE_DUPLICATE）も送らない）
      verified = [ oid, manifest_package(files.manifest_text) ]

      study_id = study_id_for(oid) or raise Rejected, I18n.t("release.import.no_study", oid:)
      cr_id, received = Db::Scope.write(RequestContext.system, studies: [ study_id ]) do
        id = ApplicationRecord.lease_connection.select_value(IMPORT_SQL, "Release", [ study_id, files.manifest_text, files.spec_yaml,
                                                                                      files.spec_json, key_id, claimed ])
        check_study!(study_id, files.spec_json)
        docs = ProtocolDocuments::Receive.register(study_id:, manifest: JSON.parse(files.manifest_text), protocols: files.protocols)
        Audit.flush!
        queue_notice(study_id, id.to_i, oid)
        [ id.to_i, docs ]
      end
      scan_received(study_id, received)
      Rails.logger.info("[release] #{claimed} を試験 #{oid} の公開の申請 CR-#{cr_id} として取り込みました")
      Outcome.new(key: claimed, status: :imported, study_id:, change_request_id: cr_id, message: nil)
    rescue ActiveRecord::StatementInvalid => e
      se = Db::Errors.service_error(e) or raise
      return duplicate(claimed, study_id) if se.details[:reason_code] == "RELEASE_DUPLICATE"

      failed(claimed, study_id, [ se.details[:reason_code], se.message ].compact.join(": "), verified)
    rescue Rejected, Package::Invalid => e
      failed(claimed, study_id, e.message, verified)
    end

    # 試験の区分と盲検化は spec では変えない（DS-03 7.1。UAT は StudyBuild::PlanSpec が確かめる）。本番環境の試験は画面で作るので、
    # UAT の試験と違う値で作ったものには取り込まない（段階 18。2026-12-19）。spec.json の形・ハッシュ・試験 OID は release_import の後
    def check_study!(study_id, spec_json)
      st = JSON.parse(spec_json).fetch("study")
      study = Study.find(study_id)
      { "regulatory_category" => [ st["regulatory_category"], study.regulatory_category, "categories" ],
        "blinding" => [ StudyBuild::Engine::BLINDING[st["blinding"]], study.blinding, "blindings" ] }.each do |name, (spec, mine, list)|
        next if spec == mine

        raise Rejected, I18n.t("release.import.attribute_mismatch", oid: study.oid, name: I18n.t("studies.fields.#{name}"),
                                                                    spec: I18n.t("studies.#{list}.#{spec}", default: spec.to_s),
                                                                    study: I18n.t("studies.#{list}.#{mine}", default: mine.to_s))
      end
    end

    # 受け取った原本の検査。開発・テストは検査済みにする（ProtocolDocuments::Upload と同じ）。本番は GuardDuty の結果で記録する
    def scan_received(study_id, docs)
      return unless Rails.configuration.x.malware_scan == :stub

      docs.each { ProtocolDocuments::Scan.call(RequestContext.system, document: _1, study: study_id, verdict: "clean") }
    end

    # 署名を確かめた manifest のパッケージ ID（形が違えば nil。取り込めなかった知らせを送らない）
    def manifest_package(text)
      no = JSON.parse(text).then { _1.is_a?(Hash) ? _1["package"] : nil }
      Box::PACKAGE.match?(no.to_s) ? no : nil
    rescue JSON::ParserError
      nil
    end

    def manifest_oid(text)
      oid = JSON.parse(text).then { _1.is_a?(Hash) ? _1.dig("study", "oid") : nil }
      oid.is_a?(String) && Inbox::OID.match?(oid) ? oid : raise(Rejected, I18n.t("release.import.no_oid"))
    rescue JSON::ParserError
      raise Rejected, I18n.t("release.import.no_oid")
    end

    # システムの処理は試験を明示する（RLS）ため、試験の ID の採番の範囲を並べて OID で引く（Checks::Batch.study_ids と同じ）
    def study_id_for(oid)
      conn = ApplicationRecord.lease_connection
      last = conn.select_value("SELECT pg_sequence_last_value(pg_get_serial_sequence('studies', 'id')::regclass)").to_i
      Db::Scope.read(RequestContext.system(global_read: true), studies: (1..last).to_a) { Study.where(oid:).pick(:id) }
    end

    def queue_notice(study_id, cr_id, oid)
      import = ReleaseImport.find_by!(study_id:, change_request_id: cr_id)
      url = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.change_request_path(study_id, cr_id)}"
      ApplicationRecord.lease_connection.select_rows(APPROVERS_SQL, "Release", [ study_id ]).each do |email, locale, tz|
        Notify.mail(ReleaseMailer, :imported, to: email, locale:, time_zone: tz, study: oid, label: import.version_label,
                                              package: import.package_no, requested_by: import.manifest["requested_by"],
                                              at: Time.current.iso8601, url:)
      end
    end

    def duplicate(key, study_id)
      Rails.logger.info("[release] #{key} は取り込み済みのため何もしません")
      Outcome.new(key:, status: :duplicate, study_id:, change_request_id: nil, message: nil)
    end

    # failed/ へ移し、ログと全体の管理者に知らせる（DS-11 6 章: 理由をログと運用通知に出す）
    def failed(key, study_id, message, verified = nil)
      to = Inbox.fail!(key, message) || key
      oid, package_no = verified
      SendResult.import_failed(oid, package_no, message) if oid && package_no
      Rails.logger.error("[release] #{key} を取り込めませんでした: #{message}")
      Notify.deliver([ [ :admins, ReleaseMailer, :import_failed, { key: to, message: message.to_s[0, 500], at: Time.current.iso8601 } ] ])
      Outcome.new(key: to, status: :failed, study_id:, change_request_id: nil, message:)
    end
  end
end
