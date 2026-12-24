# frozen_string_literal: true

module Randomization
  # 症例ごとの割付を待つ Visit（DS-09 決定 22・23）。入力するフォームのない割付の Visit を「割付待ち」にするか（症例一覧の Subjects::Grid・
  # Visit の予定の Subjects::Schedule）を、その症例の次の割付（DB の edc_subject_rand_next。割付と同じ選び方）の trigger_event で決める。
  # Db::Scope の中で呼ぶ
  #   次の割付の対象（design）: その割付の Visit
  #   群・対象が決まらない（pending）: その段のどの割付の Visit も割付待ち
  #   割付のない群・対象でない・2 つ以上の対象に当たる・次の段がない（割付済み・治療終了の後）: どれも割付待ちにしない
  #
  #   targets = Randomization::VisitTargets.new(study_id:, defn:, subject_ids:)
  #   targets.waiting?(subject_id, "RAND")   # => true / false
  class VisitTargets
    include Db::Connection

    SQL = <<~SQL.squish
      SELECT s.id, t.stage, t.kind, t.rand_id FROM unnest($2::bigint[]) s(id) CROSS JOIN LATERAL edc_subject_rand_next($1, s.id) t
    SQL

    def initialize(study_id:, defn:, subject_ids:)
      @designs = EdcSpec::Randomizations.designs(defn&.spec)
      @rows = if @designs.any? && subject_ids.any?
                conn.select_rows(SQL, "Randomization", [ study_id, "{#{subject_ids.join(',')}}" ]).to_h { [ _1[0].to_i, _1[1..] ] }
      else
                {}
      end
    end

    def waiting?(subject_id, event_oid) = events_of(subject_id).include?(event_oid)

    private

    def events_of(subject_id)
      stage, kind, rand_id = @rows[subject_id]
      case kind
      when "design" then [ @designs.find { _1.id == rand_id }&.trigger_event ].compact
      when "pending" then @designs.select { _1.stage == stage.to_i }.map(&:trigger_event).uniq
      else []
      end
    end
  end
end
