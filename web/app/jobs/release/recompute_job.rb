# frozen_string_literal: true

module Release
  # 自動計算のやり直し（DS-11 8.3。ユーザーの決定 2026-12-11）。積むところ:
  #   "unlock" … フリーズの解除・ロックの解除の承認のコミットの後（Locks::Release・Locks::Decide）。移行の記録でフリーズ・ロック中だった
  #              recheck のフォームのうち、今はフリーズ・ロックされていないもの
  #   "deploy" … UAT 展開のコミットの後（Release::DeployUat）。前の UAT 版から recheck の変更があったフォーム（oids）
  class RecomputeJob < ApplicationJob
    queue_as :release
    retry_on ActiveRecord::Deadlocked, wait: 10.seconds, attempts: 5

    HELD_SQL = <<~SQL.squish
      SELECT DISTINCT fi.id FROM release_migrations g
        CROSS JOIN LATERAL unnest(g.held_form_ids) h(id)
        JOIN form_instances fi ON fi.study_id = g.study_id AND fi.id = h.id
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
       WHERE g.study_id = $1 AND g.status = 'done' AND g.migration = 'recheck'
         AND edc_lock_level(fi.study_id, ei.subject_id, fi.id) IS NULL
    SQL

    # 解除の後のジョブが展開・再起動で消えたときの拾い直し（OI-B29）。毎晩、この日数の間に解除のあった試験で "unlock" をもう一度流す。
    # 計算の結果が同じ値は書かないので、済んでいれば何も変わらない。日数は、夜の処理が数日止まっても拾えるように長めにする
    RETRY_DAYS = 7
    RELEASED_SQL = "SELECT DISTINCT study_id FROM data_locks WHERE released_at > $1 ORDER BY study_id"

    # => { studies:, forms:, failed: }（forms は値を直したフォームの数）。1 試験の誤りで残りを止めない
    def self.nightly!(now: Time.current)
      result = { studies: 0, forms: 0, failed: 0 }
      released_studies(now - RETRY_DAYS.days).each do |id|
        result[:forms] += new.perform(id, "unlock").changed_forms
        result[:studies] += 1
      rescue StandardError => e
        result[:failed] += 1
        Rails.logger.error("[recompute_nightly] 試験 #{id}: #{e.class}: #{e.message}")
      end
      result
    end

    def self.released_studies(since)
      ids = Checks::Batch.study_ids
      return [] if ids.empty?

      Db::Scope.read(RequestContext.system, studies: ids) do |st|
        st.connection.select_values(RELEASED_SQL, "Release", [ since ]).map(&:to_i)
      end
    end

    def perform(study_id, mode, version_id = nil, oids = [])
      ctx = RequestContext.system
      ids, label = Db::Scope.read(ctx, studies: [ study_id ]) do
        case mode
        when "unlock"
          [ ApplicationRecord.lease_connection.select_values(HELD_SQL, "Release", [ study_id ]).map(&:to_i), nil ]
        when "deploy"
          version = StudyVersion.find_by!(study_id:, id: version_id)
          targets = Array(oids) & Recompute.derived_oids(DataCapture::Definition.for_version(version))
          [ FormInstance.where(study_id:, study_version_id: version.id, form_oid: targets).pluck(:id), version.label ]
        else raise ArgumentError, "mode が違います: #{mode}"
        end
      end
      return Recompute::Summary.zero if ids.empty?

      Recompute.forms(study_id:, form_instance_ids: ids, reason: reason(mode, label))
    end

    def reason(mode, label)
      mode == "unlock" ? I18n.t("release.recompute.reason_unlock", locale: :ja) : I18n.t("release.recompute.reason", label:, locale: :ja)
    end
  end
end
