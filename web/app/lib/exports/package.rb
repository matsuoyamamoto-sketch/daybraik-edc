# frozen_string_literal: true

require "digest"
require "fileutils"
require "zip"

module Exports
  # 1 件の出力のファイル（DS-12 4.2・4.3）を作って置き場所に置く。Build が抽出時点のトランザクション（REPEATABLE READ）の中で呼ぶ。
  # 置き場所には zip（<試験 OID>_<種類>_<抽出時点 UTC>.zip）だけを置く（manifest.json と出力の記録は zip の中だけ。決定 26、2026-12-14）。
  # zip の中は manifest.json・README_ja.txt・出力の記録の PDF（EXPORT_RECORD_<言語>.pdf。4.8）・各ファイル。
  # manifest は JCS（RFC 8785）で書き、その SHA-256 を export_finish に渡す（DB の manifest_sha256 で zip の中の manifest を確かめられる）。
  # 出力の記録は manifest の後に作るので manifest のファイルの一覧に入らず、manifest.json の SHA-256 を載せて結び付ける。
  # 記録の出力（監査証跡など。15-6）は Records が csv/records/ と pdf/ に書く。全体（試験 0）の出力は試験も版も持たない
  # （manifest の study・study_version は null、zip の名前は GLOBAL_<種類>_…）
  # 割付群（15-8。DS-12 7.5）は非盲検の接続（edc_unblinded）で作る。edc_unblinded は版の表を読めないので、ワーカーが主の接続で先に読んだ
  # 版（CURRENT_VERSION_SQL の行）を version: で渡す（出力の開始が結んだ版と同じでなければ断る）
  #
  # zip は AES-256 で暗号化する（ダミーデータを除く。Password。DS-12 7.7・決定 36、2026-12-22）。zip の SHA-256 は暗号化した後のファイルの値
  #
  #   Package.new(conn, job, requester).write(tmp)
  #   # => { files: [zip の {name, rows, bytes, sha256}], manifest_sha256:, warnings:, password: パスワード（ダミーデータは nil） }
  class Package
    include Exports::Truthy

    JOB_SQL = <<~SQL.squish
      SELECT j.id, j.study_id, j.number, j.kind, array_to_json(j.formats)::text AS formats, j.options::text AS options,
             j.include_identifiable, j.unblinded, j.study_version_id, j.object_prefix, j.key_open_id,
             to_char(j.snapshot_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS snapshot_iso,
             to_char(j.snapshot_at AT TIME ZONE 'UTC', 'YYYYMMDD"T"HH24MISS"Z"') AS snapshot_stamp,
             (SELECT json_agg(ss.site_code ORDER BY ss.site_code)::text FROM study_sites ss
               WHERE ss.study_id = j.study_id AND ss.id = ANY (j.site_ids)) AS sites,
             (SELECT s.oid FROM studies s WHERE s.id = j.study_id) AS study_oid
        FROM export_jobs j WHERE j.id = $1
    SQL
    VERSION_SQL = "SELECT kind, seq, version_label, spec_json::text AS spec, encode(json_sha256, 'hex') AS sha FROM study_versions WHERE study_id = $1 AND id = $2"
    # 今の版（割付群の出力のワーカーが主の接続で先に読む。export_start が結ぶのも edc_study_version_id の版）
    CURRENT_VERSION_SQL = <<~SQL.squish
      SELECT id, kind, seq, version_label, spec_json::text AS spec, encode(json_sha256, 'hex') AS sha
        FROM study_versions WHERE study_id = $1 AND id = edc_study_version_id($1)
    SQL
    DATASETS_SQL = <<~SQL.squish
      SELECT d.dataset, d.seq, d.form_oid, array_to_string(d.group_oids, ' ') AS group_oids, d.repeating, d.label_ja, d.label_en
        FROM study_versions v CROSS JOIN LATERAL export_datasets(v.spec_json) d WHERE v.study_id = $1 AND v.id = $2 ORDER BY d.seq
    SQL
    COLUMNS_SQL = <<~SQL.squish
      SELECT c.* FROM study_versions v CROSS JOIN LATERAL export_columns(v.spec_json, $3) c
       WHERE v.study_id = $1 AND v.id = $2 ORDER BY c.dataset, c.seq
    SQL
    SUBJECTS_SQL = "SELECT * FROM export_subject_rows($1)"
    # キーオープン（DS-09 8.1）の後のデータの出力だけ。DB が承認済みのキーオープンに結んだ出力かを確かめる
    KEY_OPEN_ROWS_SQL = <<~SQL.squish
      SELECT site_code, subject_no, allocation_no, arm, array_to_json(levels)::text AS levels, rand_id, stage FROM export_key_open_rows($1)
    SQL
    KEY_OPEN_SQL = <<~SQL.squish
      SELECT k.id, k.requested_at, k.decided_at, rq.login AS requested_login, rq.name_ja AS requested_name,
             ap.login AS approved_login, ap.name_ja AS approved_name
        FROM key_opens k JOIN users rq ON rq.id = k.requested_by JOIN users ap ON ap.id = k.decided_by
       WHERE k.study_id = $1 AND k.id = $2 AND k.status = 'approved'
    SQL
    ITEMS_SQL = "SELECT * FROM export_item_rows($1, $2)"

    def initialize(conn, job_id, requester, version: nil)
      @conn = conn
      @job = conn.select_all(JOB_SQL, "Exports", [ job_id ]).first or raise ArgumentError, "出力 #{job_id} がありません"
      if version && version["id"].to_s != @job["study_version_id"].to_s
        raise ArgumentError, "渡した版 #{version['id']} が出力 #{@job['number']} の版 #{@job['study_version_id']} と違います"
      end

      @version = version
      @requester = requester
      @options = JSON.parse(@job["options"])
      @encoding = @options["encoding"].presence || "utf8"
      @lang = @options["label_lang"].presence || "ja"
      @tz = requester.time_zone.presence || "Asia/Tokyo"
    end

    def write(tmp)
      tmp = Pathname(tmp)
      body = tmp.join("body")
      FileUtils.mkdir_p(body)
      files, warnings, writer = content(body)
      if sas?
        @sas_path = SasProgram.file_name(@job["study_oid"])
        sas = SasProgram.new(layout: writer.layout, codelists: rand? ? [] : writer.codelists, study_oid: @job["study_oid"], folder: base_name,
                             number: @job["number"], snapshot: @job["snapshot_iso"], version: version_label, encoding: @encoding, lang: @lang,
                             meta: !rand?)
        files += sas.write(body)
        warnings += sas.warnings
      end
      readme = write_readme(body)
      data = manifest(files + [ readme ], warnings)
      text = EdcSpec::Jcs.dump(data)
      File.binwrite(body.join("manifest.json"), text)
      manifest_entry = entry("manifest.json", text)
      record_name = RecordPdf.file_name(@lang)
      pdf = RecordPdf.render(manifest: data, manifest_sha256: manifest_entry["sha256"], lang: @lang, spec:)
      File.binwrite(body.join(record_name), pdf)
      zip_name = "#{base_name}.zip"
      zip_path = tmp.join(zip_name)
      password = Password.generate if Password.required?(@job["kind"])
      zip(zip_path, body, password, %w[manifest.json README_ja.txt] + [ record_name ] + files.map { _1[:path] })
      zip_entry = { "name" => zip_name, "rows" => files.sum { _1[:rows] }, "bytes" => File.size(zip_path), "sha256" => Digest::SHA256.file(zip_path).hexdigest }
      Store.put(@job["object_prefix"], zip_name, zip_path)
      { files: [ zip_entry ], manifest_sha256: manifest_entry["sha256"], warnings:, password: }
    end

    private

    # 出力に使った版（全体の出力にはない）
    def version
      return nil if @job["study_version_id"].blank?

      @version ||= @conn.select_all(VERSION_SQL, "Exports", [ @job["study_id"], @job["study_version_id"] ]).first
    end

    def spec = @spec ||= version ? JSON.parse(version["spec"]) : {}
    def global? = @job["study_id"].to_i.zero?
    def record? = Request::RECORDS.include?(@job["kind"])
    def rand? = @job["kind"] == "rand_assignments"

    def content(dir)
      case @job["kind"]
      when "data" then data_files(dir)
      when "dummy" then dummy_files(dir)
      when *Request::RECORDS, "kri" then record_files(dir)
      when "rand_assignments" then assignment_files(dir)
      else raise ArgumentError, "出力の種類 #{@job['kind']} はまだ作れません"
      end
    end

    # 記録（15-6）: CSV（全列）と表の PDF（人が読む列）。KRI（15-7）の CSV も同じ
    def record_files(dir)
      files, warnings = Records.new(conn: @conn, job: @job, spec:, dir:, lang: @lang, tz: @tz, encoding: @encoding,
                                    formats: JSON.parse(@job["formats"]), requester: @requester).write
      [ files, warnings, nil ]
    end

    # 割付群（15-8）: 割り付けた全症例の施設・症例・割付番号・割付日・層・水準・群（群・因子の名前は spec の日本語の欄）。
    # 群ごとの割付（DS-09 決定 22）は割付・群の列を足し、水準は層の列の並び（割付をまたぐ）に置く
    def assignment_files(dir)
      arms = ->(stage) { EdcSpec::Randomizations.arm_list(spec, stage).map { |a| { code: a["code"], label: text_in(a["name"], "ja") || a["code"] } } }
      later = EdcSpec::Randomizations.stages(spec) - [ 1 ]
      writer = Assignments.new(dir:, study_oid: @job["study_oid"], encoding: @encoding, arms: arms.call(1),
                               stage_arms: later.to_h { [ _1, arms.call(_1) ] }, factors: factor_labels, cohorts: cohorts?)
      rows = Assignments.rows(@conn, @job["id"]).map do |r|
        r.merge("levels" => EdcSpec::Randomizations.levels_in_slots(spec, r["rand_id"], JSON.parse(r["levels"] || "[]")).to_json)
      end
      files = writer.write(rows) + [ Assignments.write_restore(@conn, @job["id"], dir) ]
      [ files, writer.warnings, writer ]
    end

    def structure
      ids = [ @job["study_id"], @job["study_version_id"] ]
      [ @conn.select_all(DATASETS_SQL, "Exports", ids).to_a, @conn.select_all(COLUMNS_SQL, "Exports", ids + [ @encoding ]).to_a ]
    end

    # ダミーデータ（決定 23）: 版の spec だけから作る。作成日は抽出時点の依頼者のタイムゾーンの日付
    def dummy_files(dir)
      datasets, columns = structure
      gen = Dummy.new(spec:, datasets:, options: @options, now: Time.zone.parse(@job["snapshot_iso"]), tz: @tz, lang: @lang)
      writer = DataFiles.new(dir:, spec:, study_oid: @job["study_oid"], datasets:, columns:, encoding: @encoding, lang: @lang, tz: @tz,
                             arms: gen.arms, factors: factor_labels)
      files = writer.write(subjects: gen.subjects, items: ->(form_oid) { gen.items(form_oid) })
      [ files, writer.warnings, writer ]
    end

    # データの出力。カットオフ（決定 24）があれば、症例と行を Cutoff で直してから書く（Visit の日付のため、基準の日付を持つフォームは 2 回読む）
    def data_files(dir)
      datasets, columns = structure
      subjects = subject_rows
      items = ->(form_oid) { item_rows(form_oid) }
      cut = Cutoff.new(spec:, datasets:, date: @options["cutoff"]) if @options["cutoff"].present?
      if cut
        subjects = cut.subjects(subjects)
        cut.prepare { |form_oid| items.call(form_oid) }
        read = items
        items = ->(form_oid) { cut.each_row(read.call(form_oid)) }
      end
      subjects = key_open? ? with_allocations(subjects) : with_fixed_arms(subjects)
      writer = DataFiles.new(dir:, spec:, study_oid: @job["study_oid"], datasets:, columns:, encoding: @encoding, lang: @lang, tz: @tz,
                             cutoff: cut, in_progress: @options["include_in_progress"] == true, **arm_options)
      files = writer.write(subjects:, items:)
      @cutoff = cut&.finish
      [ files, writer.warnings + (cut ? cut.warnings : []), writer ]
    end

    # 行。値はカーソルで少しずつ読む（大きな試験の 1 フォームは数百万行になる。DS-12 5 章）
    # （アーカイブの data/ は Archives::DataPackage が同じ形の行をアーカイブの関数から読む。DS-13 7.1 の 3）
    def subject_rows = @conn.select_all(SUBJECTS_SQL, "Exports", [ @job["id"] ]).to_a
    def item_rows(form_oid) = Db::Cursor.new(@conn, ITEMS_SQL, "Exports", [ @job["id"], form_oid ])
    def key_open_rows = @conn.select_all(KEY_OPEN_ROWS_SQL, "Exports", [ @job["id"] ]).to_a

    def key_open? = @job["kind"] == "data" && @job["key_open_id"].present?

    # 群の列: キーオープンの後はすべて（群・割付番号・層）、その前は割付のない群の決まった群（DS-09 決定 22。spec に決まった群が
    # あるときだけ。割付のある群の症例は空）
    def arm_options
      return { arms: arm_list, factors: factor_labels, key_open: true } if key_open?
      return { arms: arm_list, fixed_only: true } if EdcSpec::Randomizations.fixed_arms(spec).any?

      {}
    end

    def cohorts? = EdcSpec::Randomizations.cohort_item(spec).present?

    # キーオープンの後: 症例の行に群・割付番号・因子の水準を足す（カットオフで割付日を空にした症例・段には足さない）。
    # 群ごとの割付の水準は層の列の並びに置き、割付のない群の症例は決まった群。2 段目からの割付（DS-09 決定 23）は段ごとの列
    # （arm_code2・arm2・allocation_no2…）に置き、水準は段をまたいだ層の列の並びに合わせる
    def with_allocations(subjects)
      alloc = key_open_rows.group_by { _1.values_at("site_code", "subject_no") }
      names = Hash.new { |h, k| h[k] = arm_list(k).to_h { [ _1[:code], _1[:label] ] } }
      with_fixed_arms(subjects).map do |r|
        list = alloc[r.values_at("site_code", "subject_no")] or next r
        next r if r["randomized_on"].blank?

        dates = DataFiles.rand_dates(r)
        list.select { |a| a["stage"].to_i == 1 || dates[a["stage"].to_s].present? }.reduce(r) do |out, a|
          stage = a["stage"].to_i
          suffix = EdcSpec::Randomizations.stage_suffix(stage)
          slots = EdcSpec::Randomizations.levels_in_slots(spec, a["rand_id"], JSON.parse(a["levels"] || "[]"))
          out.merge("arm_code#{suffix}" => a["arm"], "arm#{suffix}" => names[stage].fetch(a["arm"], a["arm"]), "allocation_no#{suffix}" => a["allocation_no"],
                    "levels" => slots.each_with_index.map { |v, i| v.nil? ? Array(out["levels"])[i] : v })
        end
      end
    end

    # 割付のない群の症例の決まった群（群の項目が入力完了の症例。export_subject_rows の cohort）
    def with_fixed_arms(subjects)
      return subjects unless cohorts?

      subjects.map do |r|
        fixed = r["randomized_on"].blank? && EdcSpec::Randomizations.fixed_arm(spec, r["cohort"])
        fixed ? r.merge("arm_code" => fixed["code"].to_s, "arm" => label_text(fixed["name"])) : r
      end
    end

    def arm_list(stage = 1) = EdcSpec::Randomizations.arm_list(spec, stage).map { |a| { code: a["code"], label: label_text(a["name"]) } }

    # 割付因子の名前（日本語・英語）。層の列 STRAT1… のラベル。群ごとの割付で割付が 2 つ以上なら割付の id を後ろに付ける
    def factor_labels
      slots = EdcSpec::Randomizations.factor_slots(spec)
      multi = slots.map(&:first).uniq.size > 1
      slots.map do |rand_id, f|
        ja, en = factor_label(f["item"].to_s)
        multi ? [ "#{ja}（#{rand_id}）", "#{en} (#{rand_id})" ] : [ ja, en ]
      end
    end

    def factor_label(item)
      return [ "施設", "Site" ] if item == Randomization::Design::SITE_FACTOR
      # 前の段の群の因子（同じ症例の再割付。DS-09 決定 23）
      if (k = EdcSpec::Randomizations.arm_factor_stage(item))
        return %i[ja en].map { I18n.t("randomization.arm_factor", stage: k, locale: _1) }
      end

      form_oid, item_oid = item.split(".", 2)
      form = Array(spec["forms"]).find { _1["oid"] == form_oid }
      found = form && Array(form["item_groups"]).flat_map { Array(_1["items"]) }.find { _1["oid"] == item_oid }
      name = found && found["label"]
      [ text_in(name, "ja") || item, text_in(name, "en") || text_in(name, "ja") || item ]
    end

    def label_text(value) = text_in(value, @lang) || text_in(value, "ja") || value.to_s
    def text_in(value, lang) = value.is_a?(Hash) ? value[lang].presence : value.presence

    def key_open_record
      return nil unless key_open?

      k = @conn.select_all(KEY_OPEN_SQL, "Exports", [ @job["study_id"], @job["key_open_id"] ]).first or return nil
      { "id" => k["id"].to_i,
        "requested" => { "login" => k["requested_login"], "name" => k["requested_name"], "at" => utc(k["requested_at"]) },
        "approved" => { "login" => k["approved_login"], "name" => k["approved_name"], "at" => utc(k["decided_at"]) } }
    end

    def utc(value) = (value.is_a?(String) ? Time.zone.parse(value) : value)&.utc&.iso8601

    def write_readme(dir)
      text = Readme.text(kind: @job["kind"], encoding: @encoding, lang: @lang, tz: @tz, identifiable: truthy(@job["include_identifiable"]),
                         options: @options, arms: EdcSpec::Randomizations.any?(spec), cutoff: @cutoff, sas: @sas_path,
                         key_open: key_open?, factors: factor_labels.size, formats: JSON.parse(@job["formats"]),
                         factor_names: rand? ? factor_labels.map(&:first) : [], fixed_arms: EdcSpec::Randomizations.fixed_arms(spec).any?,
                         cohorts: cohorts?, stages: EdcSpec::Randomizations.stages(spec) - [ 1 ])
      bytes = @encoding == "cp932" ? text.encode(Encoding::Windows_31J, undef: :replace, replace: "?") : "\u{FEFF}#{text}".b
      File.binwrite(dir.join("README_ja.txt"), bytes)
      { path: "README_ja.txt", rows: 0, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes) }
    end

    def manifest(files, warnings)
      {
        "export_number" => @job["number"],
        "study" => global? ? nil : { "oid" => @job["study_oid"], "protocol_version" => spec.dig("study", "protocol", "version") },
        "kind" => @job["kind"],
        "formats" => JSON.parse(@job["formats"]),
        "options" => @options,
        "include_identifiable" => truthy(@job["include_identifiable"]),
        "unblinded" => truthy(@job["unblinded"]),
        "sites" => @job["sites"] && JSON.parse(@job["sites"]),
        "study_version" => version && { "label" => version_label, "spec_sha256" => version["sha"] },
        "snapshot_at" => @job["snapshot_iso"],
        "generated_at" => Time.now.utc.iso8601,
        "time_zone" => @tz,
        "exporter" => { "login" => @requester.login, "name" => @requester.name_ja },
        "files" => files.map { |f| { "path" => f[:path], "rows" => f[:rows], "bytes" => f[:bytes], "sha256" => f[:sha256] } },
        "masked_items" => masked_items,
        "warnings" => warnings,
        "tool" => Settings::TOOL
      }.merge(@cutoff ? { "cutoff" => @cutoff.summary } : {}).merge(key_open? ? { "key_open" => key_open_record } : {}).merge(kri_basis)
    end

    # KRI（15-7）の基準日と猶予日数（抽出時点の出力者のタイムゾーンの日付。CSV の REF_DATE と同じ）
    def kri_basis
      return {} unless @job["kind"] == "kri"

      { "kri" => { "ref_date" => Kri::Stats.new(@job["study_id"].to_i, conn: @conn).today.iso8601, "grace_days" => Kri::Stats::GRACE_DAYS } }
    end

    # zip の名前（拡張子なし）。読込プログラムの path の見本にも使う
    def base_name = "#{global? ? 'GLOBAL' : safe(@job['study_oid'])}_#{@job['kind']}_#{@job['snapshot_stamp']}"
    def sas? = JSON.parse(@job["formats"]).include?("sas")

    def version_label
      return nil unless version # 全体（試験 0）の記録には版がない

      case version["kind"]
      when "draft" then "r#{version['seq']}"
      when "uat" then "u#{version['seq']}"
      else version["version_label"]
      end
    end

    # identifiable 項目（値を含めない出力では値を空にした項目）。FORM.ITEM。ダミーデータは作った値なので伏せない。
    # 記録では監査証跡の変更前後の値だけが項目の値を持つ（ほかの記録は項目の値を出さない）
    def masked_items
      return [] if truthy(@job["include_identifiable"]) || !%w[data audit_trail].include?(@job["kind"])

      Array(spec["forms"]).flat_map do |f|
        Array(f["item_groups"]).flat_map { |g| Array(g["items"]).select { _1["identifiable"] }.map { |i| "#{f['oid']}.#{i['oid']}" } }
      end.uniq
    end

    def entry(name, bytes) = { "name" => name, "rows" => 0, "bytes" => bytes.bytesize, "sha256" => Digest::SHA256.hexdigest(bytes) }

    def zip(path, dir, password, names)
      Zip::OutputStream.open(path.to_s, encrypter: password && Password.encrypter(password)) do |zos|
        names.each do |name|
          zos.put_next_entry(name)
          File.open(dir.join(name), "rb") { |io| IO.copy_stream(io, zos) }
        end
      end
    end

    def safe(name) = name.to_s.gsub(/[^A-Za-z0-9_.-]/, "_").sub(/\A[^A-Za-z0-9]/, "S")
  end
end
