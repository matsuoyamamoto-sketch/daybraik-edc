# frozen_string_literal: true

module Release
  # 承認の後の既存フォームの移行（DS-11 8 章）。経路 system で、フォーム（OID）ごとに 1 トランザクションで release_migrate_form を
  # 呼ぶ（付け替え・移行の記録 done・監査証跡 release.migrate_form は DB）。すべての OID が終わったら（8.3）:
  #   - recheck の OID の、フリーズ・ロック中でないフォームの自動計算をやり直す（Release::Recompute）
  #   - recheck・constraint があれば publish_recheck の全例バッチを依頼する（DS-06 7 章）
  #   - 承認者に「移行の完了」をメールで知らせる（自動計算をやり直していないフォームの数。ユーザーの決定 2026-12-11）
  # フリーズ・ロック中のフォーム（held_form_ids）は、解除の後に Release::RecomputeJob が自動でやり直す（ユーザーの決定 2026-12-11）
  #
  # 途中でワーカーが止まったものは、定期処理（StalledWork。edc:jobs:resume）が run か finish で続ける。処理の間は Db::WorkerLock を持つ
  #
  #   Release::Migrate.run(study_id, version_id)   # => { migrated:, forms:, recompute: Recompute::Summary } か nil（何もしなかった）
  module Migrate
    MIGRATE_SQL = "SELECT release_migrate_form($1, $2, $3)"
    SIGNER_SQL = <<~SQL.squish
      SELECT u.email, u.locale, u.time_zone FROM release_approvals a JOIN users u ON u.id = a.signer_id
       WHERE a.study_id = $1 AND a.version_id = $2 AND u.kind = 'human' AND u.email IS NOT NULL
    SQL

    module_function

    def run(study_id, version_id) = hold(study_id, version_id) { migrate(study_id, version_id) }

    # 付け替えは済んだが、後の処理の前に止まった版の、後の処理だけを行う（何度流しても同じ値になる。承認者へのメールは 2 通になることがある）
    def finish(study_id, version_id)
      hold(study_id, version_id) do
        ctx = RequestContext.system
        after_migration(ctx, study_id, version_id, migrated: 0, forms: 0) if finished?(ctx, study_id, version_id)
      end
    end

    def hold(study_id, version_id, &) = Db::WorkerLock.hold("release.migrate.#{study_id}.#{version_id}", &)

    def migrate(study_id, version_id)
      ctx = RequestContext.system
      pending = Db::Scope.read(ctx, studies: [ study_id ]) do
        ReleaseMigration.where(study_id:, version_id:, status: "pending").order(:form_oid).pluck(:form_oid)
      end
      first = pending.any? || Db::Scope.read(ctx, studies: [ study_id ]) { !ReleaseMigration.exists?(study_id:, version_id:) }
      forms = pending.sum { migrate_form(ctx, study_id, version_id, _1) }
      return nil unless first && finished?(ctx, study_id, version_id) # 別のワーカーが進めている・後処理は済んでいる

      after_migration(ctx, study_id, version_id, migrated: pending.size, forms:)
    end

    def migrate_form(ctx, study_id, version_id, oid)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        ApplicationRecord.lease_connection.select_value(MIGRATE_SQL, "Release", [ study_id, version_id, oid ]).to_i
      end
    rescue ActiveRecord::StatementInvalid => e
      raise unless Db::Errors.sqlstate(e) == "55000" # 別のワーカーが先に終えた

      0
    end

    def finished?(ctx, study_id, version_id)
      Db::Scope.read(ctx, studies: [ study_id ]) { !ReleaseMigration.exists?(study_id:, version_id:, status: "pending") }
    end

    def after_migration(ctx, study_id, version_id, migrated:, forms:)
      version, rows, oids, targets = Db::Scope.read(ctx, studies: [ study_id ]) do
        version = StudyVersion.find_by!(study_id:, id: version_id)
        rows = ReleaseMigration.where(study_id:, version_id:).pluck(:form_oid, :migration, :held_form_ids)
        oids = rows.select { _1[1] == "recheck" }.map(&:first) & Recompute.derived_oids(DataCapture::Definition.for_version(version))
        [ version, rows, oids, FormInstance.where(study_id:, study_version_id: version_id, form_oid: oids).pluck(:id) ]
      end
      held = rows.select { oids.include?(_1[0]) }.flat_map { Array(_1[2]) } # 自動計算の項目がある recheck の OID のフリーズ・ロック中のフォーム
      summary = Recompute.forms(study_id:, form_instance_ids: targets - held,
                                reason: I18n.t("release.recompute.reason", label: version.label, locale: :ja))
      # 依頼の記録（check_runs）をその場で残す。記録がなければ、StalledWork が後の処理の前に止まったと見て finish を呼ぶ
      Checks::RequestJob.perform_now(study_id, "publish_recheck") if rows.any? { %w[recheck constraint].include?(_1[1]) }
      notify_signer(ctx, study_id, version, forms: rows.size, held: held.size + summary.held.size)
      { migrated:, forms:, recompute: summary }
    end

    def notify_signer(ctx, study_id, version, forms:, held:)
      Db::Scope.write(ctx, studies: [ study_id ]) do
        oid = Study.find(study_id).oid
        url = "#{Mcp::Settings.base_url}#{Rails.application.routes.url_helpers.release_path(study_id)}"
        ApplicationRecord.lease_connection.select_rows(SIGNER_SQL, "Release", [ study_id, version.id ]).each do |email, locale, tz|
          Notify.mail(ReleaseMailer, :migrated, to: email, locale:, time_zone: tz, study: oid, label: version.label, oids: forms, held:,
                                                at: Time.current.iso8601, url:)
        end
      end
    end
  end
end
