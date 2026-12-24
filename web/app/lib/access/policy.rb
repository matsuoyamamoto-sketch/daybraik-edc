# frozen_string_literal: true

module Access
  # 権限の判定（DS-01 5.3）
  #
  #   Access::Policy.allowed?(ctx, "data.entry", study: study, site: site)   # => true / false
  #   Access::Policy.authorize!(ctx, "data.entry", study: study, site: site) # 不可なら ServiceError
  #
  # 判定の 1〜4（利用者が有効・ロックなし、取り消されていない付与、有効なロールの権限。教育訓練は EDC の外。2026-12-19）は
  # DB のビュー access_effective_permissions から読む（規則を Ruby と SQL の二重に持たない）。
  # 4（施設）はここで見る: 付与の site_id が null か、対象の施設と一致する。対象が施設を持たなければ施設を問わない。
  # 5（MCP のトークンのスコープ）は MCP を作るときに足す。
  # 判定は要求の中でだけ覚える（Current。要求をまたいでキャッシュしない。権限の取り消しを即時に効かせるため）。
  module Policy
    extend Db::Connection

    GLOBAL_READ_PERMISSIONS = %w[user.admin audit.read_global].freeze
    # 全体のアーカイブの画面（DS-13 8 章。段階 16 の 16-5）の人。その画面（Db::Scope の archives: true）でだけ全体の読み取りの文脈にする
    ARCHIVE_PERMISSIONS = %w[archive.manage archive.approve].freeze

    EFFECTIVE_SQL = <<~SQL.squish
      SELECT EXISTS (SELECT 1 FROM access_effective_permissions
                      WHERE user_id = $1 AND permission = $2 AND study_id IS NOT DISTINCT FROM $3::bigint
                        AND ($4::bigint IS NULL OR site_id IS NULL OR site_id = $4::bigint))
    SQL
    GLOBAL_READER_SQL = <<~SQL.squish
      SELECT EXISTS (SELECT 1 FROM access_effective_permissions
                      WHERE user_id = $1 AND study_id IS NULL AND permission = ANY ($2::text[]))
    SQL

    module_function

    def allowed?(ctx, permission, study: nil, site: nil) = decide(ctx, permission, study:, site:) == :allowed

    # 不可のとき: 試験そのものに付与がなければ NOT_FOUND（存在を推測させない）、あれば PERMISSION_DENIED（DS-01 3.2）
    def authorize!(ctx, permission, study: nil, site: nil)
      case decide(ctx, permission, study:, site:)
      when :allowed then true
      when :not_found then raise ServiceError.new(:NOT_FOUND)
      else raise ServiceError.new(:PERMISSION_DENIED)
      end
    end

    # 全体の記録を読めるか（Db::Scope が app.global_read を決める。app.user_id を設定した後に呼ぶ）
    def global_reader?(actor)
      conn.select_value(GLOBAL_READER_SQL, "Access::Policy", [ actor.id, "{#{GLOBAL_READ_PERMISSIONS.join(',')}}" ])
    end

    # 全体のアーカイブの管理か承認を持つか（Db::Scope の archives: true。app.user_id を設定した後に呼ぶ。テスト用の役では持たない）
    def archive_reader?(actor)
      conn.select_value(GLOBAL_READER_SQL, "Access::Policy", [ actor.id, "{#{ARCHIVE_PERMISSIONS.join(',')}}" ])
    end

    def decide(ctx, permission, study:, site:)
      Rules.check_target!(permission, study:)
      study_id = id_of(study)
      site_id = id_of(site)
      key = [ ctx.request_id, ctx.actor.id, ctx.test_assignment_id, permission, study_id, site_id ]
      cache = (Current.policy_cache ||= {})
      return cache[key] if cache.key?(key)

      cache[key] = within_scope(ctx, study_id) { query(ctx.actor, permission, study_id, site_id) }
    end

    def query(actor, permission, study_id, site_id)
      return :denied if actor.system?
      return :allowed if conn.select_value(EFFECTIVE_SQL, "Access::Policy", [ actor.id, permission, study_id, site_id ])
      return :not_found if study_id && !Access::Scope.study_ids(actor).include?(study_id)

      :denied
    end

    # 判定は試験スコープの中で行う（ロール・付与の行は RLS で試験スコープの中だけ見える）
    def within_scope(ctx, study_id, &)
      if Db::Scope.active?
        yield
      else
        Db::Scope.read(ctx, studies: [ study_id ].compact) { yield }
      end
    end

    def id_of(obj) = obj.respond_to?(:id) ? obj.id : obj
  end
end
