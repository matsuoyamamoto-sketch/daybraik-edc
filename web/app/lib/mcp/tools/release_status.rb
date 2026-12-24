# frozen_string_literal: true

module Mcp
  module Tools
    # リリースの状況（DS-11 12 章）: 最新の下書きと AI 支援要素の未レビュー・レビュー、最新の UAT 版と最後の試行、最新の公開版と
    # 承認者・日時（UAT では結果の記録。本番の結果の知らせで記録したものは本番で決めた人も）、公開の申請の一覧（UAT はパッケージ、
    # 本番は公開の申請）。UAT・本番の両方で読める
    module ReleaseStatus
      REQUEST_STATUS = { nil => "pending", "published" => "approved", "rejected" => "rejected" }.freeze

      module_function

      def call(call)
        study_id = call.study.id
        body = Tools.read(call) do
          { "draft" => draft(study_id), "uat" => uat(study_id), "published" => published(study_id),
            "requests" => Settings.env == "production" ? publish_requests(study_id) : packages(study_id) }
        end
        [ body, I18n.t("mcp.tools.release_status", study: call.study.oid, uat: body.dig("uat", "version") || "-",
                                                    published: body.dig("published", "version") || "-",
                                                    pending: body["requests"].count { _1["status"] == "pending" }) ]
      end

      def draft(study_id)
        d = StudyVersion.latest_draft(study_id) or return {}
        reviews = SpecReview.where(study_id:, version_id: d.id).includes(:reviewer).order(:reviewed_at, :id).map do |r|
          { "reviewer" => r.reviewer&.login, "at" => r.reviewed_at.utc.iso8601, "result" => r.result }
        end
        { "revision" => d.seq, "ai_elements_unreviewed" => SpecElementReviewStatus.where(study_id:, version_id: d.id, needs_review: true).count,
          "reviews" => reviews }
      end

      def uat(study_id)
        u = StudyVersion.where(study_id:, kind: "uat").order(seq: :desc).first
        out = { "version" => u&.label, "from_revision" => u&.based_on&.seq }
        run = u && ApplicationRecord.lease_connection.select_rows(<<~SQL.squish, "Mcp", [ study_id, u.id ]).first
          SELECT finished_at, mismatches FROM check_runs
           WHERE study_id = $1 AND kind = 'uat_trial' AND status = 'done' AND study_version_id = $2 ORDER BY finished_at DESC, id DESC LIMIT 1
        SQL
        out["last_check_run"] = { "at" => time(run[0]), "mismatches" => run[1].to_i } if run
        out
      end

      def published(study_id)
        v = StudyVersion.latest_published(study_id) or return { "version" => nil }
        approval = ReleaseApproval.find_by(study_id:, version_id: v.id)
        out = { "version" => v.label }
        if approval
          out.merge!("signed_by" => approval.signer_login, "at" => approval.signed_at.utc.iso8601)
        elsif (pkg = ReleasePackage.find_by(study_id:, published_version_id: v.id))
          out["at"] = pkg.result_at.utc.iso8601 # UAT は本番の結果を記録した日時（署名の記録は本番にだけある）
          out["signed_by"] = pkg.result_decided_by if pkg.result_decided_by # 本番の結果の知らせの、本番で承認した人
        end
        out
      end

      def packages(study_id)
        ReleasePackage.where(study_id:).order(created_at: :desc).limit(20).map do |p|
          { "id" => p.package_no, "kind" => "publish", "status" => REQUEST_STATUS.fetch(p.result), "requested_by" => p.manifest["requested_by"],
            "approver" => (p.result_decided_by if p.result == "published") }
        end
      end

      def publish_requests(study_id)
        ChangeRequest.where(study_id:, kind: "publish").order(id: :desc).limit(20).map do |r|
          approval = ReleaseApproval.find_by(study_id:, change_request_id: r.id)
          { "id" => r.summary["package"] || r.label, "kind" => "publish", "status" => r.status, "requested_by" => r.summary["requested_by"],
            "approver" => approval&.signer_login }
        end
      end

      def time(value) = (value.is_a?(String) ? Time.zone.parse(value) : value)&.utc&.iso8601
    end
  end
end
