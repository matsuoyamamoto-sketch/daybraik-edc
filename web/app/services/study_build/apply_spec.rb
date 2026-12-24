# frozen_string_literal: true

module StudyBuild
  # 取り込みの適用（DS-03 4.1）。下書きの新しい改訂（seq = 基準 + 1）と要素を作り、監査証跡に記録する
  #
  #   StudyBuild::ApplySpec.call(ctx, study:, spec_yaml:, base_revision:, change_reason:, source_documents: [], plan_digest:)
  #   # => Result(value: StudyVersion)
  #
  # - 同じ入力から plan を計算し直し、plan_digest が確かめたものと同じであること（違えば STALE_OBJECT）
  # - エラーのある plan は適用できない（INVALID_INPUT。details[:errors] に一覧）
  # - 同じ改訂番号がすでにあれば一意制約で失敗する（STALE_OBJECT。楽観ロック。DS-03 3.2）
  # - 記録者・経路・要求 ID は DB がセッションの文脈から入れる。AI 支援・変更者は要素のトリガが決める（8.1。書くのは VersionWriter）
  class ApplySpec < ApplicationService
    def initialize(ctx, study:, spec_yaml:, base_revision:, change_reason:, plan_digest:, source_documents: [])
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @args = { spec_yaml:, base_revision:, change_reason:, source_documents: }
      @digest = plan_digest.to_s
    end

    private

    def target_study_ids = [ @study_id ]

    def authorize! = Access::Policy.authorize!(ctx, "spec.define", study: @study_id)

    def validate!
      raise ServiceError.new(:REASON_REQUIRED) if @args[:change_reason].to_s.strip.empty?
    end

    def perform
      plan = PlanSpec.build(ctx, study: @study_id, **@args)
      raise ServiceError.new(:STALE_OBJECT) if plan.stale?
      raise ServiceError.new(:INVALID_INPUT, I18n.t("study_build.apply.has_errors"), { errors: plan.errors.map(&:to_h) }) unless plan.applicable?
      raise ServiceError.new(:STALE_OBJECT, I18n.t("study_build.apply.digest_mismatch")) if plan.digest != @digest

      version = VersionWriter.write!(plan)
      Audit.record(action: "spec_version.create", study: plan.study, target: version, target_ref: "#{plan.study.oid}/r#{version.seq}",
                   new_value: { revision: version.seq, json_sha256: plan.json_sha256.unpack1("H*"), changes: plan.summary,
                                unreviewed: plan.unreviewed },
                   reason: plan.change_reason)
      version.reload # 記録者・経路・origin は DB のトリガが入れる
    end
  end
end
