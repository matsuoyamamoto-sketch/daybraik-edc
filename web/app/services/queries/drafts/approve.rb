# frozen_string_literal: true

module Queries
  module Drafts
    # 下書きの承認（DS-07 7.2、決定 3・8）。画面・人・試験の query.approve_draft。クエリを origin = ai_draft・approved_draft_id 付きで
    # 出す（DB が下書きを、文面がそのままなら approved、直していれば edited_approved にする）。直した文面には 8 章の検査をかけ、
    # 相対日・盲検語は確かめてから出す（警告の種類は query.confirm_warnings）。
    # 根拠の値が変わった・対象の行を削除した・施設が終了したときは、承認せずに下書きを期限切れにしてコミットする（value の expired）
    #
    #   Queries::Drafts::Approve.call(ctx, study:, draft:, text: { "ja" => "…" }, confirm_warnings: false)
    #   # => Result(value: { query: Query, draft: QueryDraft }) か Result(value: { expired: "evidence_changed", draft: QueryDraft })
    class Approve < ApplicationService
      include Db::Connection

      TEXT_MIN = 2
      TEXT_MAX = 2000
      INSERT_SQL = <<~SQL.squish
        INSERT INTO queries (study_id, number, origin, approved_draft_id, form_instance_id, group_oid, row_no, item_oid, text)
        VALUES ($1, $2, 'ai_draft', $3, $4, $5, $6, $7, $8::jsonb) RETURNING id
      SQL

      def initialize(ctx, study:, draft:, text: nil, confirm_warnings: false)
        super(ctx)
        @study_id = Integer(study.respond_to?(:id) ? study.id : study)
        @draft_id = Integer(draft.respond_to?(:id) ? draft.id : draft.to_s, exception: false)
        @text = text && normalize(text.to_h.transform_keys(&:to_s).slice("ja", "en"))
        @confirm = ActiveModel::Type::Boolean.new.cast(confirm_warnings) == true
      end

      private

      def target_study_ids = [ @study_id ]
      def authorize! = ::Access::Policy.authorize!(ctx, "query.approve_draft", study: @study_id)
      def audited_by_db? = true

      def validate!
        raise ServiceError.new(:NOT_FOUND) if @draft_id.nil?
        return if @text.nil? || (@text.any? && @text.values.all? { _1.length.between?(TEXT_MIN, TEXT_MAX) })

        raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.text_length", min: TEXT_MIN, max: TEXT_MAX))
      end

      def perform
        draft = QueryDraft.find_by(study_id: @study_id, id: @draft_id) or raise ServiceError.new(:NOT_FOUND)
        raise ServiceError.new(:STATE_CONFLICT, I18n.t("queries.drafts.errors.decided")) unless draft.pending?

        if (reason = Expire.reason_for(draft))
          Expire.expire!(draft, reason)
          return { expired: reason, draft: draft.reload }
        end
        site = Subject.includes(:study_site).find_by!(study_id: @study_id, id: draft.subject_id).study_site
        unless Permissions::ENTRY_SITE_STATUSES.include?(site.status)
          raise ServiceError.new(:STATE_CONFLICT, I18n.t("queries.errors.site_closed"))
        end

        text, warnings = final_text(draft)
        query = Query.find(conn.select_value(INSERT_SQL, "Queries::Drafts", [
          @study_id, "qry_#{ULID.generate}", draft.id, draft.form_instance_id, draft.group_oid, draft.row_no, draft.item_oid,
          JSON.generate(text)
        ]).to_i)
        if warnings.any?
          Audit.record(action: "query.confirm_warnings", study: @study_id, target: query, target_ref: query.number,
                       subject_id: draft.subject_id, item_oid: draft.item_oid, row_no: draft.row_no, new_value: { warnings: })
        end
        { query:, draft: draft.reload }
      end

      # 直していなければ下書きの文面そのもの（DB が approved にする）。直した文面だけを確かめる
      def final_text(draft)
        return [ draft.text, [] ] if @text.nil? || @text == normalize(draft.text)

        study = Study.find(@study_id)
        defn = DataCapture::Definition.for_version(DataCapture::Definition.current_version(@study_id))
        warnings = @text.values.flat_map { TextCheck.warnings(study, defn, _1) }.uniq
        raise ServiceError.new(:INVALID_INPUT, I18n.t("queries.errors.confirm_warnings"), { warnings: }) if warnings.any? && !@confirm

        [ @text, warnings ]
      end

      def normalize(text) = text.transform_values { _1.to_s.strip }.reject { _2.empty? }
    end
  end
end
