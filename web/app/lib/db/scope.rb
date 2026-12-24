# frozen_string_literal: true

module Db
  # トランザクションと DB のセッション変数（DS-01 4.3）
  #
  #   Db::Scope.write(ctx, studies: [study.id]) { ... }   # 書き込み（主 DB）
  #   Db::Scope.read(ctx, studies: :all) { ... }           # 読み取り（READ ONLY。終わったら取り消す）
  #   Db::Scope.unblinded(ctx, studies: [study.id]) { |s| s.connection.select_rows(...) }   # 非盲検の接続（DS-09 3 章）
  #   Db::Scope.write(ctx, studies: [id], isolation: :repeatable_read) { ... }   # 出力のワーカー（DS-12 5 章。全ファイルを同じ抽出時点に）
  #   Db::Scope.unblinded(ctx, studies: [id], isolation: :repeatable_read) { ... } # 割付群の出力のワーカー（DS-12 7.5。15-8）
  #
  # - セッション変数は set_config(…, true) でトランザクションの中だけ有効にする。値はバインド変数で渡す。
  # - 試験スコープ = 要求した試験 ∩ 本人の取り消されていない付与がある試験（Access::Scope）。:all は付与のある全試験。
  # - 全体の読み取り（app.global_read）は、人の操作では全体の権限 user.admin・audit.read_global があるときだけ on。
  # - archives: true（全体のアーカイブの画面。DS-13 8 章。段階 16 の 16-5）: 全体の archive.manage・archive.approve を持つ人は、
  #   アーカイブのある試験も試験スコープに入れ、全体の読み取りを on にする（DB から削除した後は試験のロールと付与が残らないため）。
  #   持たない人は何も足さない。この画面と、その申請・承認・ダウンロードでだけ使う
  # - 入れ子にしない（1 つの要求・ジョブの処理で 1 つ）。
  # - Audit.record で積んだ記録が Audit.flush! されずに残っていたらエラーにして取り消す（書き忘れの検出）。
  # - Notify で積んだ通知メールは、コミットの後に送る（取り消されたら送らない）。
  # - 外側にトランザクションがあるとき（テスト）は、終わりにセッション変数を空に戻す（次の処理に残さない）。
  # - 試験の作成（Studies::Create）だけは、まだ付与のない新しい試験を書き込みのスコープに入れる（creating_study:）。
  #   入れられるのは、全体の study.create を持つ人が、この接続で採番したばかり（currval）の ID だけ。
  # - テスト用の役（ctx.test_assignment_id。DS-01 5.7）は app.test_assignment に入れる。権限のビューはその役の権限だけを返し、
  #   監査証跡に印が付く。試験スコープは本人のふだんの付与で決める（テスト用の役の試験はふだんの付与の試験と同じ）。
  # - 経路が mcp なら statement_timeout をこのトランザクションに入れる（DS-08 9 章。既定 30 秒）。
  # - 中ではクエリキャッシュを使わない（Rails の executor が画面の要求・ジョブ・runner で有効にする）。同じ文・同じ値の set_config が
  #   キャッシュから返って実行されず試験スコープが空になる、見える試験が違うほかのスコープの結果が返る、select_value で書いた
  #   UPDATE … RETURNING が実行されない、を防ぐ（DS-01 15 章、2026-12-08）。
  # - 非盲検（unblinded）: 試験スコープは主の接続で決め（edc_unblinded は付与の表を読めない）、非盲検の接続（edc_unblinded）の
  #   トランザクションに同じセッション変数を入れる。中では state.connection だけを使う（主の接続の表・Access::Policy は使わない。
  #   権限は入る前に確かめる）。RSpec は config.x.unblinded_via_set_role で主の接続のまま SET LOCAL ROLE edc_unblinded にする
  #   （テストのトランザクションの中のデータを見るため。database.yml）
  # - isolation（:repeatable_read）: 分離レベルを指定して始める（出力のワーカー。DS-12 5 章）。外側にトランザクションがあるとき（テスト）は
  #   指定できないため、外側の分離レベルが同じかを確かめる（RSpec は例の最初の文で SET TRANSACTION ISOLATION LEVEL を流す。
  #   spec/support/repeatable_read.rb）。違えばエラー
  class Scope
    class Error < StandardError; end

    State = Struct.new(:ctx, :study_ids, :global_read, :read_only, :audit_records, :outbox, :connection, :unblinded,
                       keyword_init: true)

    SET_SQL = <<~SQL.squish
      SELECT set_config('app.study_ids', $1, true), set_config('app.channel', $2, true),
             set_config('app.origin', $3, true), set_config('app.request_id', $4, true),
             set_config('app.mcp_plan_id', $5, true), set_config('app.tz', $6, true),
             set_config('app.global_read', $7, true)
    SQL
    VARIABLES = %w[app.user_id app.test_assignment app.study_ids app.channel app.origin app.request_id app.mcp_plan_id app.tz
                   app.global_read app.reason].freeze
    # 本人とテスト用の役（DS-01 5.7）。試験スコープ・全体の読み取りを決める前に入れる（テスト用の役では管理者権限が効かない）
    USER_SQL = "SELECT set_config('app.user_id', $1, true), set_config('app.test_assignment', $2, true)"
    RESET_SQL = "SELECT #{VARIABLES.map { |v| "set_config('#{v}', '', true)" }.join(', ')}".freeze
    STATE_KEY = :edc_db_scope
    TIMEOUT_SQL = "SELECT set_config('statement_timeout', $1, true)"
    ISOLATION_NAMES = { repeatable_read: "repeatable read", serializable: "serializable" }.freeze

    class << self
      def write(ctx, studies:, creating_study: nil, isolation: nil, archives: false, &)
        run(ctx, studies, read_only: false, creating_study:, isolation:, archives:, &)
      end

      def read(ctx, studies:, archives: false, &) = run(ctx, studies, read_only: true, archives:, &)

      # 非盲検の接続。read_only: true なら READ ONLY で、終わったら取り消す。rollback: true なら書けるが、終わったら取り消す
      # （割付表の確認の画面で、登録の関数の確かめだけを使う。DS-09 7 章）。isolation は write と同じ（割付群の出力のワーカー。15-8）
      def unblinded(ctx, studies:, read_only: false, rollback: false, isolation: nil, archives: false, &)
        raise Error, "Db::Scope は入れ子にできません" if active?
        raise ArgumentError, "ctx は RequestContext で渡します" unless ctx.is_a?(RequestContext)
        raise ArgumentError, "isolation は #{ISOLATION_NAMES.keys.join('・')} です" if isolation && !ISOLATION_NAMES.key?(isolation)

        ids, global = run(ctx, studies, read_only: true, archives:) { |st| [ st.study_ids, st.global_read ] }
        run_unblinded(ctx, ids, global, read_only:, rollback:, isolation:, &)
      end

      def current = ActiveSupport::IsolatedExecutionState[STATE_KEY]
      def active? = !current.nil?

      private

      def run(ctx, studies, read_only:, creating_study: nil, isolation: nil, archives: false)
        raise Error, "Db::Scope は入れ子にできません" if active?
        raise ArgumentError, "ctx は RequestContext で渡します" unless ctx.is_a?(RequestContext)
        raise ArgumentError, "isolation は #{ISOLATION_NAMES.keys.join('・')} です" if isolation && !ISOLATION_NAMES.key?(isolation)

        result = nil
        state = nil
        timeout_before = nil
        outer = ApplicationRecord.lease_connection.transaction_open?
        ApplicationRecord.uncached do
          ApplicationRecord.transaction(requires_new: true, **(isolation && !outer ? { isolation: } : {})) do
            conn = ApplicationRecord.lease_connection
            nested = conn.open_transactions > 1
            if isolation && outer && conn.select_value("SELECT current_setting('transaction_isolation')", "Db::Scope") != ISOLATION_NAMES[isolation]
              raise Error, "外側のトランザクションの分離レベルが #{ISOLATION_NAMES[isolation]} ではありません"
            end
            conn.execute("SET TRANSACTION READ ONLY") if read_only
            conn.select_value(USER_SQL, "Db::Scope", [ ctx.actor.id.to_s, ctx.test_assignment_id.to_s ])
            ids, global = resolve(ctx, studies, archives:)
            ids = (ids + [ new_study_id!(ctx, conn, creating_study) ]).uniq.sort if creating_study
            conn.select_value(SET_SQL, "Db::Scope", [ "{#{ids.join(',')}}", ctx.channel, ctx.origin, ctx.request_id,
                                                       ctx.mcp_plan_id.to_s, ctx.tz, global ? "on" : "off" ])
            # MCP の 1 回の呼び出しの処理時間（DS-08 9 章）。超えた文は 57014 で止まり、MCP では INTERNAL になる
            if ctx.channel == "mcp"
              timeout_before = conn.select_value("SELECT current_setting('statement_timeout')", "Db::Scope")
              conn.select_value(TIMEOUT_SQL, "Db::Scope", [ "#{Mcp::Settings.time_limit}s" ])
            end
            state = State.new(ctx:, study_ids: ids, global_read: global, read_only:, audit_records: [], outbox: [], connection: conn,
                              unblinded: false)
            begin
              ActiveSupport::IsolatedExecutionState[STATE_KEY] = state
              result = yield state
            ensure
              ActiveSupport::IsolatedExecutionState[STATE_KEY] = nil
            end
            if state.audit_records.any?
              raise Error, "監査証跡の記録 #{state.audit_records.size} 件が書かれていません（Audit.flush! がない）"
            end

            # 読み取りは何も残さない。入れ子（テスト）でも READ ONLY とセッション変数がセーブポイントごと戻る
            raise ActiveRecord::Rollback if read_only

            if nested
              conn.select_value(RESET_SQL, "Db::Scope")
              conn.select_value(TIMEOUT_SQL, "Db::Scope", [ timeout_before ]) if timeout_before
            end
          end
        end
        Notify.deliver(state.outbox) if state && !read_only && state.outbox.any?
        result
      end

      def run_unblinded(ctx, ids, global, read_only:, rollback:, isolation: nil)
        via_role = Rails.configuration.x.unblinded_via_set_role == true
        record = via_role ? ApplicationRecord : UnblindedRecord
        result = nil
        state = nil
        outer = record.lease_connection.transaction_open?
        record.uncached do
          record.transaction(requires_new: true, **(isolation && !outer ? { isolation: } : {})) do
            conn = record.lease_connection
            nested = conn.open_transactions > 1
            if isolation && outer && conn.select_value("SELECT current_setting('transaction_isolation')", "Db::Scope") != ISOLATION_NAMES[isolation]
              raise Error, "外側のトランザクションの分離レベルが #{ISOLATION_NAMES[isolation]} ではありません"
            end
            conn.execute("SET TRANSACTION READ ONLY") if read_only
            conn.execute("SET LOCAL ROLE edc_unblinded") if via_role
            conn.select_value(USER_SQL, "Db::Scope", [ ctx.actor.id.to_s, ctx.test_assignment_id.to_s ])
            conn.select_value(SET_SQL, "Db::Scope", [ "{#{ids.join(',')}}", ctx.channel, ctx.origin, ctx.request_id,
                                                       ctx.mcp_plan_id.to_s, ctx.tz, global ? "on" : "off" ])
            state = State.new(ctx:, study_ids: ids, global_read: global, read_only:, audit_records: [], outbox: [], connection: conn,
                              unblinded: true)
            begin
              ActiveSupport::IsolatedExecutionState[STATE_KEY] = state
              result = yield state
            ensure
              ActiveSupport::IsolatedExecutionState[STATE_KEY] = nil
            end
            raise Error, "非盲検の接続では Audit.record を使いません（監査証跡は DB の関数が書く）" if state.audit_records.any?
            raise ActiveRecord::Rollback if read_only || rollback

            if nested
              conn.select_value(RESET_SQL, "Db::Scope")
              conn.execute("RESET ROLE") if via_role
            end
          end
        end
        Notify.deliver(state.outbox) if state && !read_only && !rollback && state.outbox.any?
        result
      end

      def new_study_id!(ctx, conn, id)
        id = Integer(id)
        raise Error, "試験の作成の権限がありません" unless ctx.actor.system? || Access::Policy.allowed?(ctx, "study.create")

        last = conn.select_value("SELECT currval(pg_get_serial_sequence('studies', 'id'))", "Db::Scope")
        raise Error, "作成する試験の ID は、この接続で採番したものに限ります" unless last.to_i == id

        id
      rescue ActiveRecord::StatementInvalid # この接続で採番していない（currval が使えない）
        raise Error, "作成する試験の ID は、この接続で採番したものに限ります"
      end

      # [試験 ID の配列, 全体の読み取り]
      def resolve(ctx, studies, archives: false)
        requested = studies == :all ? :all : Array(studies).map { |s| Integer(s.respond_to?(:id) ? s.id : s) }
        if ctx.actor.system?
          raise ArgumentError, "システムの処理では試験を明示します" if requested == :all

          [ requested.uniq.sort, ctx.global_read ]
        else
          allowed = Access::Scope.study_ids(ctx.actor)
          global = Access::Policy.global_reader?(ctx.actor)
          if archives && Access::Policy.archive_reader?(ctx.actor)
            allowed |= Access::Scope.archive_study_ids
            global = true
          end
          ids = requested == :all ? allowed : (requested & allowed)
          [ ids.uniq.sort, global ]
        end
      end
    end
  end
end
