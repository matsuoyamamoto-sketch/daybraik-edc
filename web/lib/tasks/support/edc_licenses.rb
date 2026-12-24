# frozen_string_literal: true

# 部品のライセンスの一覧（edc_licenses.rake）
module EdcLicenses
  Row = Data.define(:kind, :name, :version, :license, :use)

  # AGPLv3 のソフトに組み込める（FSF の一覧で GPLv3 と両立する）もの。「A OR B」「A / B」はどれか 1 つがあればよい
  COMPATIBLE = %w[MIT MIT-0 ISC 0BSD BSD-2-Clause BSD-3-Clause Apache-2.0 Ruby CC0-1.0 BlueOak-1.0.0 MPL-2.0 OFL-1.1 AGPL-3.0-or-later
                  GPL-3.0-or-later].freeze
  # 組み込まず、開発・CI で別のプログラムとして動かすだけの道具（自由なライセンスではないものを、名前を決めて許す）
  TOOLS_ONLY = { "brakeman" => "Brakeman Public Use License" }.freeze

  # lock にない、リポジトリに入れて配るもの
  BUNDLED = [
    [ "Noto Sans JP（フォント）", "", "OFL-1.1", "PDF に埋め込む。ライセンスの文は `web/vendor/fonts/noto-sans-jp/OFL.txt`" ],
    [ "SecLists のよく使われるパスワードの一覧", "コミット 7a5ba43", "MIT", "`web/config/identity/common_passwords_ncsc_100k.txt`。Copyright (c) 2018 Daniel Miessler（下の MIT の文）" ]
  ].freeze
  # 別のプログラムとして動かす道具（リポジトリには入っていない）
  TOOLS = [
    [ "Python", "jsonschema", "MIT" ], [ "Python", "PyYAML", "MIT" ], [ "Python", "openpyxl", "MIT" ], [ "Python", "python-docx", "MIT" ],
    [ "Python", "PyMuPDF", "AGPL-3.0-or-later" ], [ "R", "jsonlite", "MIT" ]
  ].freeze

  MIT = <<~TEXT
    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
  TEXT

  module_function

  def rows = gems + npm + TOOLS.map { |kind, name, license| Row.new(kind:, name:, version: "", license:, use: "道具") }

  def gems
    definition = Bundler.definition
    runtime = definition.specs_for(definition.groups - %i[development test]).map(&:name)
    definition.specs.sort_by(&:name).reject { _1.name == "bundler" }.map do |s|
      Row.new(kind: "gem", name: s.name, version: s.version.to_s, license: s.licenses.join(" / ").presence || "（書かれていない）",
              use: runtime.include?(s.name) ? "実行" : "開発・テスト")
    end
  end

  def npm
    packages = JSON.parse(Rails.root.join("package-lock.json").read).fetch("packages")
    packages.except("").map do |path, p|
      Row.new(kind: "npm", name: path.split("node_modules/").last, version: p["version"].to_s, license: p["license"] || "（書かれていない）",
              use: p["dev"] ? "開発・テスト" : "実行")
    end.uniq.sort_by { [ _1.name, _1.version ] }
  end

  def compatible?(license) = license.delete("()").split(%r{ OR | / }).any? { COMPATIBLE.include?(_1) }

  def unknown(rows)
    rows.reject { |r| compatible?(r.license) || (r.use != "実行" && TOOLS_ONLY[r.name] == r.license) }
  end

  def markdown(rows)
    counts = rows.group_by(&:use).sort.map { |use, list| "#{use} #{list.size} 件" }.join("、")
    out = [ "# 使っている部品とライセンス", "",
            "`bin/rails edc:licenses`（`web/lib/tasks/edc_licenses.rake`）が Gemfile.lock と package-lock.json から作る。手で直さない。", "",
            "- 「実行」は動いているソフトに入るもの、「開発・テスト」「道具」は別のプログラムとして動かすだけのもの（#{counts}）。",
            "- 「A / B」「A OR B」は、どちらかを選べる。", "- `brakeman` は自由なソフトのライセンスではないが、CI の検査に使うだけで、組み込みも配布もしない。", "",
            "## リポジトリに入れて配るもの", "", "| 名前 | 版 | ライセンス | 使いみち |", "|---|---|---|---|" ]
    out.concat(BUNDLED.map { "| #{_1.join(' | ')} |" })
    out.push("", "MIT License（SecLists。Copyright (c) 2018 Daniel Miessler）:", "", "```text", MIT.chomp, "```", "")
    rows.group_by(&:kind).each do |kind, list|
      out.push("## #{kind}", "", "| 名前 | 版 | ライセンス | 使いみち |", "|---|---|---|---|")
      out.concat(list.map { |r| "| #{r.name} | #{r.version} | #{r.license} | #{r.use} |" })
      out << ""
    end
    "#{out.join("\n").rstrip}\n"
  end
end
