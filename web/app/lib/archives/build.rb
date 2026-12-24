# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Archives
  # アーカイブのワーカー（DS-13 7.1・7.4・7.6。段階 16 の 16-2）。終了の承認（StudyLifecycle::Requests.approve）と作り直し（retry）の
  # コミットの後に積まれ、1 件のアーカイブを 3 つの段で進める。経路は system、操作者はシステム（User.system）:
  #
  #   1. requested … 盲検の部分。REPEATABLE READ のトランザクションで archive_start（区切り）→ 表の行・監査証跡の連鎖・data/・文書 → コミット。
  #                  その後に CRF・症例 PDF を描き、検証ツールと manifest.json を置き、READ COMMITTED の別のトランザクションで archive_finish（built）
  #   2. built（非盲検の部分の前）… 非盲検の接続で db_unblinded/ を置き、archive_unblinded_finish（Unblinded）
  #   3. built（両方の部分の後）… 独立した検証（Verify）。合格は verified、問題があれば DB が failed にする
  #
  # 段ごとに 3 回まで（作り直しの前に、同じ番号の置き場所の残りを消す）。だめなら archive_fail（failed。画面の「作り直す」で新しい番号から）。
  # 完了・失敗はメールで知らせず、「終了とアーカイブ」の画面だけで知らせる（2026-12-18 の決定。DS-13 20.2）
  #
  #   Archives::Build.run(study_id, archive_id)   # => :verified / :failed / :skipped
  #   Archives::Build.run_pending!                 # 作成中（requested・built）のアーカイブを進める（定期処理。edc:jobs:archives）
  module Build
    ARCHIVE_SQL = <<~SQL.squish
      SELECT id, study_id, number, status, object_prefix, retain_until, manifest_sha256, unblinded_at FROM study_archives WHERE id = $1
    SQL
    PENDING_SQL = "SELECT study_id, id FROM study_archives WHERE status IN ('requested', 'built') ORDER BY requested_at, id"
    TIMEOUT_SQL = "SELECT set_config('statement_timeout', $1, true), set_config('idle_in_transaction_session_timeout', $1, true)"
    FINISH_SQL = "SELECT status FROM archive_finish($1, $2::jsonb, $3::jsonb, $4, $5::jsonb)"
    FAIL_SQL = "SELECT archive_fail($1, $2)"
    STEPS = 3

    module_function

    def run(study_id, archive_id)
      ctx = RequestContext.system
      STEPS.times do
        archive = find(ctx, study_id, archive_id)
        return :skipped unless archive && %w[requested built].include?(archive["status"])

        step = next_step(archive)
        outcome = attempt(ctx, archive, step)
        return outcome if %i[failed verified skipped].include?(outcome)
      end
      :skipped
    end

    def run_pending!
      ctx = RequestContext.system(global_read: true)
      ids = Db::Scope.read(ctx, studies: Exports::Build.all_study_ids + [ 0 ]) do |st|
        st.connection.select_rows(PENDING_SQL, "Archives")
      end
      ids.map { |study_id, id| run(study_id.to_i, id.to_i) }
    end

    def find(ctx, study_id, archive_id)
      Db::Scope.read(ctx, studies: [ study_id ]) { |st| st.connection.select_all(ARCHIVE_SQL, "Archives", [ archive_id ]).first }
    end

    def next_step(archive)
      return :blinded if archive["status"] == "requested"

      archive["unblinded_at"].nil? ? :unblinded : :verify
    end

    # 1 つの段を 3 回まで。ほかの処理が先に進めたら（状態が変わったら）やめる
    def attempt(ctx, archive, step)
      error = nil
      Settings::ATTEMPTS.times do
        return perform(ctx, archive, step)
      rescue StandardError => e
        error = e
        Rails.logger.warn("[archives] #{archive['number']} の #{step} に失敗しました: #{e.class}: #{e.message}")
        now = find(ctx, archive["study_id"].to_i, archive["id"])
        return :skipped unless now && now.values_at("status", "unblinded_at") == archive.values_at("status", "unblinded_at")
      end
      fail!(ctx, archive, step, error)
    end

    def perform(ctx, archive, step)
      case step
      when :blinded then blinded(ctx, archive)
      when :unblinded then Unblinded.build(ctx, archive)
      else return Verify.run(ctx, archive) ? :verified : :failed
      end
      :next
    end

    def blinded(ctx, archive)
      Store.clear(archive["object_prefix"])
      Dir.mktmpdir("edc-archive-") do |tmp|
        files = File.join(tmp, "files")
        FileUtils.mkdir_p(files)
        pkg = Package.new(archive:, dir: files, spool: File.join(tmp, "spool"))
        Db::Scope.write(ctx, studies: [ archive["study_id"].to_i ], isolation: :repeatable_read) do |st| # 書き込みはしない（出力のワーカーと同じ）
          extend_time!(st.connection)
          pkg.collect(st.connection)
        end
        out = pkg.finish
        Store.place(archive["object_prefix"], files)
        Db::Scope.write(ctx, studies: [ archive["study_id"].to_i ]) do |st|
          extend_time!(st.connection)
          st.connection.select_value(FINISH_SQL, "Archives", [ archive["id"], out[:markers].to_json, out[:files].to_json,
                                                              out[:manifest_sha256], out[:digests].to_json ])
        end
      end
    end

    # このトランザクションの文の上限を延ばす（行の読み取りも、完了のときに DB が要約値を計算し直すのも、大きな試験では接続の既定の 30 秒を超える）
    def extend_time!(conn) = conn.select_rows(TIMEOUT_SQL, "Archives", [ Settings::TIME_LIMIT ])

    def fail!(ctx, archive, step, error)
      label = { blinded: "作成", unblinded: "非盲検の部分", verify: "検証" }.fetch(step)
      message = "#{label}: #{error.class.name.demodulize}: #{error.message}".squish.truncate(2000)
      Db::Scope.write(ctx, studies: [ archive["study_id"].to_i ]) do |st|
        st.connection.select_value(FAIL_SQL, "Archives", [ archive["id"], message ])
      end
      :failed
    end
  end
end
