# frozen_string_literal: true

require "json"
require "open3"
require "timeout"
require "tmpdir"

module Archives
  # 独立した検証（DS-13 決定 13・7.4）: 置いたアーカイブの中の tools/verify_archive.py を、DB を使わずに Python（標準ライブラリだけ。-I で
  # 環境の影響を受けない）で実行し、結果（{tool, tool_version, files_checked, tables_checked, chain_ok, problems, manifest_sha256,
  # addendum_manifest_sha256}）を archive_record_verification で記録する。合格は verified、問題があれば DB が failed にする（問題を error に）。
  # ツールが動かない（Python がない・結果がない）ときは例外（Build がやり直し、だめなら失敗として記録する）
  #
  #   Verify.run(ctx, archive)   # => true（合格）/ false（問題あり）
  #   Verify.report(folder, manifest_sha256:, addendum_sha256: nil)   # => 結果（DB に記録しない。DB からの削除の追補の後の検証。16-4）
  module Verify
    class Error < StandardError; end

    RECORD_SQL = "SELECT archive_record_verification($1, $2, $3::jsonb)"

    module_function

    def run(ctx, archive)
      report = Store.with_folder(archive["object_prefix"]) { report(_1, manifest_sha256: archive["manifest_sha256"]) }
      ok = passed?(report)
      Db::Scope.write(ctx, studies: [ archive["study_id"].to_i ]) do |st|
        st.connection.select_value(RECORD_SQL, "Archives", [ archive["id"], ok, report.to_json ])
      end
      ok
    end

    # 置いたフォルダの中の検証ツールの写しを実行し、結果を返す。addendum_sha256 を与えると、追補（addendum/manifest.json）も確かめる
    def report(folder, manifest_sha256:, addendum_sha256: nil)
      Dir.mktmpdir("edc-verify-") do |tmp|
        out = Pathname(tmp).join("report.json")
        cmd = [ Settings.python, "-I", folder.join("tools/verify_archive.py").to_s, folder.to_s, "--report", out.to_s,
                "--manifest-sha256", manifest_sha256.to_s ]
        cmd += [ "--addendum-sha256", addendum_sha256 ] if addendum_sha256
        log, status = capture(cmd)
        raise Error, "検証ツールの結果がありません（#{status&.exitstatus}）: #{log.to_s.lines.last(3).join.strip}" unless out.file?

        JSON.parse(out.read)
      end
    end

    def passed?(report) = report["problems"].is_a?(Array) && report["problems"].empty? && report["chain_ok"] == true

    def capture(cmd)
      Timeout.timeout(Settings::VERIFY_TIMEOUT) { Open3.capture2e(*cmd) }
    rescue Errno::ENOENT => e
      raise Error, "検証ツールを実行できません（#{Settings.python}）: #{e.message}"
    end
  end
end
