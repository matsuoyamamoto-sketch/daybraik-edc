# frozen_string_literal: true

require_relative "support/edc_perf_study"

# 性能の試し（DS-14 11 章）。合否の判定ではなく、遅い所を早く見つけるために、大きな架空の試験で主な処理の時間を測る。専用の DB edc_perf だけ
#
#   export RAILS_ENV=test EDC_DB_NAME=edc_perf
#   bin/rails edc:db:rebuild                                      … 専用の DB を作る（前のものは消える）
#   bin/rails edc:perf:prepare [SUBJECTS=50000] [SITES=50]        … 架空の試験 PERF-001 を作る
#   bin/rails edc:perf:screens                                    … 画面の読み込み（症例一覧・フォーム・監査証跡・クエリ・KRI）
#   bin/rails edc:perf:save [COUNT=200] [PARALLEL=1]              … 30 項目のフォームを新しく保存して入力完了にする
#   bin/rails edc:perf:batch [COUNT=500]                          … 全例バッチを COUNT 例に絞って流し、1 例あたりの時間を出す
#   bin/rails edc:perf:export [KIND=data]                         … 全例のデータの出力（CSV と SAS）。KIND=audit_trail なら監査証跡の CSV
#   bin/rails edc:perf:archive [PDFS=2]                           … 試験を終了した形にしてアーカイブを作る（症例 PDF は施設ごとに PDFS 例だけ）。
#                                                                    この後は、ほかの試しに使えない（edc:db:rebuild から作り直す）
# 出力とアーカイブは一時のフォルダ（TMPDIR）と置き場所（EDC_EXPORT_ROOT・EDC_ARCHIVE_ROOT）に数十 GB 書くので、メモリの上の /tmp は使わない
#   bin/rails edc:perf:migrate [COUNT=300]                        … 項目の範囲・自動計算・表示名を変えた改訂を作って展開し、既存フォームの版の
#                                                                    付け替えと、自動計算のやり直し（COUNT 件）の時間を測る
#   bin/rails edc:perf:spec_revisions [FORMS=70] [REVISIONS=300]  … 要素が約 3,000 の spec の試験を作り、改訂を増やしたときの表の大きさと、
#                                                                    改訂の保存・版の画面の時間を測る（流し直すと別の試験 PERF-R＋日時 を作る）
#   bin/rails edc:perf:chain                                      … 監査証跡の連鎖の全件の検証
namespace :edc do
  namespace :perf do
    perf = EdcPerfStudy
    demo = EdcDemoStudy
    study_id = -> { demo.sys(Exports::Build.all_study_ids) { Study.find_by!(oid: "PERF-001").id } }
    user = ->(name) { User.find_by_login("perf.#{name}") }
    clock = lambda do |&work|
      from = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      work.call
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - from
    end
    line = ->(label, sec, note = "") { puts format("%-44s %9.3f 秒  %s", label, sec, note) }
    memory = -> { "使ったメモリの最大 #{File.read('/proc/self/status')[/VmHWM:\s+(\d+)/, 1].to_i / 1024} MB" }
    spread = lambda do |label, times, note = ""|
      s = times.sort
      at = ->(q) { s[[ (s.size * q).ceil - 1, 0 ].max] }
      puts format("%-34s 中央 %.3f・95%% 点 %.3f・最大 %.3f 秒（%d 回）%s", label, at.call(0.5), at.call(0.95), s.last, s.size, note)
    end

    desc "性能の試しの大きな架空の試験を作る（RAILS_ENV=test・EDC_DB_NAME=edc_perf だけ）"
    task prepare: :environment do
      perf.guard!
      subjects = Integer(ENV.fetch("SUBJECTS", "50000"))
      id = nil
      line.call("準備（#{subjects} 例）", clock.call { id = perf.prepare!(subjects:, templates: 20, sites: Integer(ENV.fetch("SITES", "50"))) })
      (EdcPerfStudy::TABLES + %w[audit_events]).each do |t|
        puts "  #{t}: #{perf.admin.exec("SELECT count(*) FROM #{t} WHERE study_id = #{id}").getvalue(0, 0)} 行"
      end
      puts "  DB の大きさ: #{perf.admin.exec("SELECT pg_size_pretty(pg_database_size('edc_perf'))").getvalue(0, 0)}"
    end

    desc "画面の読み込みの時間（性能の試し。サーバーの中の時間だけで、通信とブラウザの描画は含まない）"
    task screens: :environment do
      perf.guard!
      id = study_id.call
      times = ENV.fetch("COUNT", "10").to_i
      paths = Rails.application.routes.url_helpers
      last, sites, some, events = demo.sys([ id ]) do
        subjects = Subject.where(study_id: id).order(:id).offset(100).limit(times + 1).to_a
        [ (Subject.where(study_id: id).count / Subjects::Grid::PER_PAGE.to_f).ceil, StudySite.where(study_id: id).order(:id).pluck(:id), subjects,
          subjects.map { |s| EventInstance.find_by!(study_id: id, subject_id: s.id, event_oid: "SCR").id } ]
      end
      # [利用者, 画面, URL]
      pages = [
        [ "monitor", "ホーム（モニター）", ->(_) { paths.root_path } ],
        [ "crc", "ホーム（CRC）", ->(_) { paths.root_path } ],
        [ "monitor", "症例一覧（全施設・1 頁目）", ->(_) { paths.subjects_path(id) } ],
        [ "monitor", "症例一覧（全施設・最後の頁）", ->(_) { paths.subjects_path(id, page: last) } ],
        [ "monitor", "症例一覧（1 施設）", ->(i) { paths.subjects_path(id, site: sites[i % sites.size]) } ],
        [ "monitor", "症例一覧（症例番号で検索）", ->(i) { paths.subjects_path(id, q: some[i].subject_no) } ],
        [ "monitor", "症例の詳細", ->(i) { paths.subject_path(id, some[i].id) } ],
        [ "crc", "フォーム（30 項目）", ->(i) { paths.form_entry_path(id, some[i].id, events[i], "LB") } ],
        [ "monitor", "クエリの一覧", ->(_) { paths.queries_path(id) } ],
        [ "monitor", "クエリの集計", ->(_) { paths.query_stats_path(id) } ],
        [ "monitor", "SDV の一覧", ->(_) { paths.sdv_records_path(id) } ],
        [ "pi", "署名の一覧", ->(_) { paths.signatures_path(id) } ],
        [ "dm", "KRI", ->(_) { paths.kri_path(id) } ],
        [ "dm", "監査証跡（新しい順）", ->(_) { paths.audit_trails_path(id) } ],
        [ "dm", "監査証跡（症例で絞る）", ->(i) { paths.audit_trails_path(id, subject: some[i].subject_no) } ],
        [ "dm", "監査証跡（項目で絞る）", ->(_) { paths.audit_trails_path(id, form: "DM", item: "SEX") } ],
        [ "dm", "アクセスログ（新しい順）", ->(_) { paths.audit_access_logs_path(id) } ],
        [ "dm", "施設の一覧", ->(_) { paths.study_sites_path(id) } ]
      ]
      sessions = pages.map(&:first).uniq.to_h do |name|
        anon = RequestContext.system(channel: "web", client_ip: "127.0.0.1", user_agent: "edc-perf")
        token = Db::Scope.write(anon, studies: []) { Identity::Sessions.start!(anon, User.lock.find(user.call(name).id), now: Time.current) }
        s = ActionDispatch::Integration::Session.new(Rails.application)
        s.https!
        s.cookies[Identity::Settings.session_cookie] = token
        [ name, s ]
      end
      only = ENV["ONLY"]
      pages.each do |name, label, url|
        next if only && !label.include?(only)

        taken = Array.new(times + 1) do |i|
          t = clock.call { sessions[name].get(url.call(i)) }
          abort "#{label}: HTTP #{sessions[name].response.status}" unless sessions[name].response.status == 200
          t
        rescue StandardError => e
          puts "#{label}: #{e.class}: #{e.message[0, 200]}"
          break nil
        end
        spread.call(label, taken.drop(1)) if taken # 最初の 1 回は、定義の読み込みなどを含むため数えない
        break if taken.nil? && ENV["STOP"]
      end
    end

    desc "30 項目のフォームの保存の時間（性能の試し）"
    task save: :environment do
      perf.guard!
      id = study_id.call
      count, parallel = ENV.fetch("COUNT", "200").to_i, ENV.fetch("PARALLEL", "1").to_i
      ctx = demo.web(user.call("crc"))
      events = Db::Scope.read(ctx, studies: [ id ]) do
        EventInstance.where(study_id: id, event_oid: "EOT").where.not(id: FormInstance.where(study_id: id, form_oid: "LB").select(:event_instance_id))
                     .order(:id).limit(count + parallel).to_a
      end
      abort "まだ保存していない症例が足りません" if events.size < count + parallel
      ActiveRecord::Base.connection_handler.clear_all_connections!
      total = nil
      parts = events.each_slice((events.size / parallel.to_f).ceil).map do |list|
        r, w = IO.pipe
        pid = fork do
          r.close
          out = list.each_with_index.map { |ev, i| clock.call { demo.save_form!(id, User.find_by_login("perf.crc"), ev, "LB", perf.lab_rows(i), complete: true) } }
          w.write(JSON.generate(out.drop(1))) # 最初の 1 回は、定義の読み込みを含むため数えない
          w.close
          exit!(0)
        end
        w.close
        [ pid, r ]
      end
      times = nil
      total = clock.call { times = parts.flat_map { |pid, r| JSON.parse(r.read).tap { Process.wait(pid) } } }
      spread.call("保存・入力完了（30 項目・同時 #{parallel}）", times, "  1 秒に #{(events.size / total).round(1)} 件")
    end

    desc "全例バッチの 1 例あたりの時間（性能の試し）"
    task batch: :environment do
      perf.guard!
      id = study_id.call
      count = ENV.fetch("COUNT", "500").to_i
      all, numbers = demo.sys([ id ]) { [ Subject.where(study_id: id).count, Subject.where(study_id: id).order(:id).offset(100).limit(count).pluck(:subject_no) ] }
      abort "症例が足りません（範囲が空だと全例の実行になります）" if numbers.size < count
      run = demo.sys([ id ]) { Checks::Batch.insert!(study_id: id, kind: "nightly", scope: { "subjects" => numbers }) }
      sec = clock.call { Checks::Batch.perform(study_id: id, run_id: run) }
      line.call("全例バッチ（#{count} 例）", sec, "1 例 #{(sec / count * 1000).round(1)} ミリ秒。#{all} 例なら約 #{(sec / count * all / 60).round} 分、5 万例なら約 #{(sec / count * 50_000 / 60).round} 分")
    end

    desc "全例のデータの出力の時間（性能の試し）"
    task export: :environment do
      perf.guard!
      id = study_id.call
      kind = ENV.fetch("KIND", "data")
      job = demo.ok!(Exports::Request.call(demo.web(user.call("dm")), study: id, kind:, formats: kind == "data" ? %w[csv sas] : %w[csv], options: {}))
      result = nil
      sec = clock.call { result = Exports::Build.run(id, job[:id]) }
      line.call("出力（#{kind}・全例）", sec, "結果 #{result}・#{memory.call}")
      files, err = perf.admin.exec("SELECT files, error FROM export_jobs WHERE id = #{job[:id]}").values.first
      puts "  #{err || files}"
    end

    desc "アーカイブの作成の時間とメモリ（性能の試し。症例 PDF は施設ごとに PDFS 例だけ）"
    task archive: :environment do
      perf.guard!
      id = study_id.call
      pdfs = ENV.fetch("PDFS", "2").to_i
      timed = lambda do |label, &work|
        out = nil
        sec = clock.call { out = work.call }
        line.call(label, sec, memory.call)
        out
      end
      Archives::Package.prepend(Module.new { define_method(:collect) { |conn| timed.call("  行を読んでファイルと材料に書く") { super(conn) } } })
      Archives::Package.prepend(Module.new { define_method(:finish) { timed.call("  PDF を描く・ファイルの SHA-256") { super() } } })
      Archives::Casebooks.prepend(Module.new do
        define_method(:render) do |dir|
          @subjects = @subjects.group_by { _1["site_code"] }.values.flat_map { _1.first(pdfs) }
          timed.call("    症例 PDF #{@subjects.size} 例") { super(dir) }
        end
      end)
      ctx = RequestContext.system
      archive_id = perf.close_for_archive!(id)
      Archives::Build::STEPS.times do
        archive = Archives::Build.find(ctx, id, archive_id)
        step = Archives::Build.next_step(archive)
        timed.call("アーカイブ（#{step}）") { Archives::Build.perform(ctx, archive, step) }
      end
      a = Archives::Build.find(ctx, id, archive_id)
      puts "  状態 #{a['status']}・置き場所 #{Archives::Store.folder(a['object_prefix'])}"
    end

    desc "改訂の展開と既存フォームの移行の時間（性能の試し。DS-11 8 章）"
    task migrate: :environment do
      perf.guard!
      id = study_id.call
      dm = user.call("dm")
      ActiveJob::Base.queue_adapter = :test # 展開の後の全例バッチ・自動計算のやり直しは流さない（下で件数を限って測る）
      base = demo.sys([ id ]) { StudyVersion.where(study_id: id, kind: "draft").maximum(:seq) }
      yaml = perf.revised_spec(base).sub(/^  oid: EXAMPLE-001$/, "  oid: PERF-001")
      args = { spec_yaml: yaml, base_revision: base, change_reason: "性能の試しの改訂", source_documents: [] }
      plan = draft = version = nil
      line.call("改訂の plan", clock.call { plan = Db::Scope.read(demo.web(dm), studies: [ id ]) { StudyBuild::PlanSpec.build(demo.web(dm), study: id, **args) } })
      line.call("改訂の保存", clock.call { draft = demo.ok!(StudyBuild::ApplySpec.call(demo.web(dm), study: id, plan_digest: plan.digest, **args)) })
      line.call("展開の plan（影響の件数）", clock.call { Db::Scope.read(demo.web(dm), studies: [ id ]) { Release::PlanUat.build(study_id: id, revision: draft.seq) } })
      sec = clock.call { version = demo.ok!(Release::DeployUat.call(demo.web(dm), study: id, draft: draft.id, note: "性能の試しの展開")) }
      forms = demo.sys([ id ]) { FormInstance.where(study_id: id).group(:form_oid).count }
      line.call("展開（全フォームの付け替え。1 トランザクション）", sec, "#{forms.values.sum} フォーム")
      perf.retarget_times(id, forms.sort_by { -_2 }.first(3).map(&:first)).each { |oid, t| line.call("本番の移行の 1 回分（#{oid}）", t, "#{forms[oid]} フォーム") }
      ids = demo.sys([ id ]) { FormInstance.where(study_id: id, form_oid: "DM", study_version_id: version.id).order(:id).limit(ENV.fetch("COUNT", "300").to_i).pluck(:id) }
      summary = nil
      sec = clock.call { summary = Release::Recompute.forms(study_id: id, form_instance_ids: ids, reason: "性能の試しの自動計算のやり直し") }
      line.call("自動計算のやり直し（#{summary.forms} 件・値が変わる #{summary.changed_forms} 件）", sec,
                "1 件 #{(sec / ids.size * 1000).round(1)} ミリ秒。#{forms['DM']} 件なら約 #{(sec / ids.size * forms['DM'] / 60).round} 分")
    end

    desc "改訂の多い試験の spec の表の大きさと時間（性能の試し。DS-03 17 章 No.4）"
    task spec_revisions: :environment do
      perf.guard!
      ActiveJob::Base.queue_adapter = :test
      dm, lead = user.call("dm"), user.call("lead")
      forms = ENV.fetch("FORMS", "70").to_i
      total = ENV.fetch("REVISIONS", "300").to_i
      oid = "PERF-R#{Time.current.strftime('%m%d%H%M')}"
      base_sizes = nil
      study = nil
      line.call("試験の作成と最初の展開", clock.call { study = demo.create_study!(oid:, name: "改訂の多い架空試験", dm:, lead:, yaml: perf.big_spec(forms:, mark: "0")) })
      id = study.id
      save = lambda do |mark|
        base = demo.sys([ id ]) { StudyVersion.where(study_id: id, kind: "draft").maximum(:seq) }
        args = { spec_yaml: perf.big_spec(forms:, mark:).sub(/^  oid: EXAMPLE-001$/, "  oid: #{oid}"), base_revision: base,
                 change_reason: "性能の試しの改訂", source_documents: [] }
        plan = nil
        a = clock.call { plan = Db::Scope.read(demo.web(dm), studies: [ id ]) { StudyBuild::PlanSpec.build(demo.web(dm), study: id, **args) } }
        b = clock.call { demo.ok!(StudyBuild::ApplySpec.call(demo.web(dm), study: id, plan_digest: plan.digest, **args)) }
        [ a, b ]
      end
      a, b = save.call("a")
      base_sizes = perf.spec_sizes(id)
      line.call("改訂 2 件のとき: plan", a)
      line.call("改訂 2 件のとき: 保存", b, "要素 #{base_sizes[2] / 2} 個") # 要素の行は下書きだけが持つ
      perf.copy_revisions!(id, total)
      sizes = perf.spec_sizes(id)
      a, b = save.call("b")
      line.call("改訂 #{total} 件のとき: plan", a)
      line.call("改訂 #{total} 件のとき: 保存", b)
      line.call("版の一覧の材料", clock.call do
        demo.sys([ id ]) { [ StudyVersion.where(study_id: id).order(created_at: :desc).to_a, SpecElementReviewStatus.where(study_id: id, needs_review: true).group(:version_id).count ] }
      end)
      line.call("版の詳細の材料", clock.call do
        demo.sys([ id ]) do
          v = StudyVersion.latest_draft(id)
          StudyBuild::SpecView.new(v.spec_json, base: v.based_on&.spec_json).props
          StudyBuild::ReviewList.new(v, actor_id: dm.id, time: :to_s.to_proc).props
        end
      end)
      line.call("改訂履歴（Excel のシート）の材料", clock.call do
        demo.sys([ id ]) { StudyBuild::RevisionHistory.new(StudyVersion.latest_draft(id), time: :to_s.to_proc, who: ->(u) { u.login }).rows.size }
      end)
      mb = ->(bytes) { (bytes / 1024.0 / 1024).round(2) }
      added = total - 2
      puts "要素の表: 改訂 #{total} 件で #{mb.call(sizes[0])} MB（#{sizes[2]} 行）、1 改訂 #{mb.call((sizes[0] - base_sizes[0]) / added.to_f)} MB"
      puts "版の表（spec の全文を持つ）: 1 改訂 #{mb.call((sizes[1] - base_sizes[1]) / added.to_f)} MB"
    end

    desc "監査証跡の連鎖の全件の検証の時間（性能の試し）"
    task chain: :environment do
      perf.guard!
      r = nil
      sec = clock.call { r = Audit::ChainVerify.run(study_id.call, now: 40.days.from_now) }
      line.call("連鎖の検証（全件）", sec, r.slice(:ok, :checked, :full_scan).to_s)
    end
  end
end
