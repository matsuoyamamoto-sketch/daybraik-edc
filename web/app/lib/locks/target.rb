# frozen_string_literal: true

module Locks
  # フリーズ・ロックの対象（DS-10 6 章。単位は study・subject・form）。対象の症例・施設を引く。Db::Scope の中で呼ぶ
  #
  #   t = Locks::Target.resolve(study_id, "form", form_instance_id)   # => Target か nil
  #   Locks::Target.authorize!(ctx, study_id, t)                      # form.lock（試験の単位は全施設の付与）
  module Target
    SCOPES = %w[study subject form].freeze
    LEVELS = %w[freeze lock].freeze

    Info = Data.define(:scope, :target_id, :subject_id, :form_instance_id, :site_id, :study_site_id)

    SUBJECT_SQL = <<~SQL.squish
      SELECT s.id, ss.site_id, ss.id FROM subjects s JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE s.study_id = $1 AND s.id = $2
    SQL
    FORM_SQL = <<~SQL.squish
      SELECT s.id, ss.site_id, ss.id FROM form_instances fi
        JOIN event_instances ei ON ei.study_id = fi.study_id AND ei.id = fi.event_instance_id
        JOIN subjects s ON s.study_id = ei.study_id AND s.id = ei.subject_id
        JOIN study_sites ss ON ss.study_id = s.study_id AND ss.id = s.study_site_id
       WHERE fi.study_id = $1 AND fi.id = $2
    SQL

    module_function

    def resolve(study_id, scope, target_id)
      case scope
      when "study" then Info.new(scope:, target_id: nil, subject_id: nil, form_instance_id: nil, site_id: nil, study_site_id: nil)
      when "subject", "form"
        id = Integer(target_id.to_s, exception: false) or return nil
        row = ApplicationRecord.lease_connection.select_rows(scope == "subject" ? SUBJECT_SQL : FORM_SQL, "Locks", [ study_id, id ]).first
        row && Info.new(scope:, target_id: id, subject_id: row[0].to_i, form_instance_id: scope == "form" ? id : nil,
                        site_id: row[1].to_i, study_site_id: row[2].to_i)
      end
    end

    def allowed?(ctx, study_id, target)
      if target.scope == "study"
        Sites::Visibility.all_sites?(ctx, study_id, "form.lock")
      else
        Access::Policy.allowed?(ctx, "form.lock", study: study_id, site: target.site_id)
      end
    end

    def authorize!(ctx, study_id, target)
      raise ServiceError.new(:PERMISSION_DENIED) unless allowed?(ctx, study_id, target)
    end
  end
end
