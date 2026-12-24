# frozen_string_literal: true

# 処理の文脈（DS-01 2 章）。不変。Db::Scope がトランザクションの開始時に DB のセッション変数へ写す
#
#   request_id  … req_ ＋ ULID
#   actor       … 操作者（User）。ジョブ・未ログインの処理はシステム利用者（ID 1）
#   channel     … web / mcp / system
#   origin      … human / system / ai_assisted（channel が mcp なら必ず ai_assisted。URS-MCP-003）
#   mcp_plan_id … apply の元の plan（pln_ ＋ ULID）。なければ nil
#   tz          … 表示用のタイムゾーン
#   global_read … 全体の記録を読むか。人の操作では権限（user.admin・audit.read_global）から Db::Scope が決めるため、
#                 ここで true にできるのはシステム利用者の処理だけ
#   test_assignment_id … 切り替えているテスト用の役（role_assignments.id。DS-01 5.7）。画面の要求だけ。あれば、その役の権限だけで
#                 判定し、監査証跡に印を付ける（Db::Scope が app.test_assignment に写す）
RequestContext = Data.define(:request_id, :actor, :channel, :origin, :mcp_plan_id, :tz, :client_ip, :user_agent,
                             :global_read, :test_assignment_id) do
  def self.web(actor:, request_id:, client_ip: nil, user_agent: nil, test_assignment_id: nil)
    new(request_id:, actor:, channel: "web", origin: "human", tz: actor.time_zone, client_ip:, user_agent:, test_assignment_id:)
  end

  def self.mcp(actor:, request_id:, mcp_plan_id: nil, client_ip: nil, user_agent: nil)
    new(request_id:, actor:, channel: "mcp", origin: "ai_assisted", mcp_plan_id:, tz: actor.time_zone, client_ip:,
        user_agent:)
  end

  # システムの処理（ジョブ・未ログインの処理）。画面から来た未ログインの処理は channel: "web"
  def self.system(request_id: Edc::Ids.request_id, channel: "system", global_read: false, client_ip: nil, user_agent: nil)
    new(request_id:, actor: User.system, channel:, origin: "system", tz: "UTC", client_ip:, user_agent:, global_read:)
  end

  def initialize(request_id:, actor:, channel:, origin:, mcp_plan_id: nil, tz: "UTC", client_ip: nil, user_agent: nil,
                 global_read: false, test_assignment_id: nil)
    raise ArgumentError, "request_id の形式が違います: #{request_id.inspect}" unless Edc::Ids.valid?(request_id, "req")
    raise ArgumentError, "操作者がいません" unless actor.is_a?(User) && actor.id
    raise ArgumentError, "channel が違います: #{channel}" unless %w[web mcp system].include?(channel)
    raise ArgumentError, "origin が違います: #{origin}" unless %w[human system ai_assisted].include?(origin)
    raise ArgumentError, "MCP の操作は ai_assisted です" if (channel == "mcp") != (origin == "ai_assisted")
    raise ArgumentError, "mcp_plan_id の形式が違います" if mcp_plan_id && !Edc::Ids.valid?(mcp_plan_id, "pln")
    raise ArgumentError, "全体の読み取りを指定できるのはシステムの処理だけです" if global_read && !actor.system?
    raise ArgumentError, "テスト用の役は画面の人の操作だけです" if test_assignment_id && (channel != "web" || actor.system?)

    super
  end
end
