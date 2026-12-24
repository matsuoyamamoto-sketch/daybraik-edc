# frozen_string_literal: true

module Randomization
  # 割付（DS-09 5 章）。症例の施設の rand.allocate。前提条件の確認・群の選択・記録・症例の状態と割付日・監査証跡は
  # DB の関数 rand_allocate（SECURITY DEFINER）がすべて行い、群は返さない（決定 5）。経路は画面だけ（決定 11）。
  # 割付の後、割付日（SYS.RANDDT）を使うエディットチェックを評価し直す（DS-06 5 章）
  #
  #   Randomization::Allocate.call(ctx, study:, subject:)   # => Result(value: { allocation_no:, seq:, randomized_on: })
  #   前提条件を満たさなければ STATE_CONFLICT など（details[:reason_code] は DS-09 14 章のコード）
  class Allocate < ApplicationService
    def initialize(ctx, study:, subject:)
      super(ctx)
      @study_id = Integer(study.respond_to?(:id) ? study.id : study)
      @subject_id = Integer(subject.respond_to?(:id) ? subject.id : subject, exception: false)
    end

    private

    def target_study_ids = [ @study_id ]
    def authorize! = nil
    def audited_by_db? = true

    def perform
      subject = Subject.includes(:study_site).find_by(study_id: @study_id, id: @subject_id) or raise ServiceError.new(:NOT_FOUND)
      Access::Policy.authorize!(ctx, "data.view", study: @study_id, site: subject.study_site.site_id)
      Access::Policy.authorize!(ctx, "rand.allocate", study: @study_id, site: subject.study_site.site_id)
      row = ApplicationRecord.lease_connection.select_one("SELECT * FROM rand_allocate($1, $2)", "Randomization", [ @study_id, subject.id ])
      # 割付日が入ったので、割付日を使うエディットチェックを同じトランザクションで評価し直す（DS-06 5 章）
      Checks::Engine.after_randomization(study_id: @study_id, subject: subject.reload)
      { allocation_no: row["out_allocation_no"], seq: row["out_seq"], randomized_on: row["out_randomized_on"].to_s, subject_no: subject.subject_no }
    end
  end
end
