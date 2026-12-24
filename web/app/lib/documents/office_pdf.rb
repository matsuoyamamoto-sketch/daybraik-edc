# frozen_string_literal: true

require "open3"
require "tmpdir"

module Documents
  # Excel（xlsx）を LibreOffice（画面のない soffice）で PDF にする（DS-03 23 章。CRF 仕様書の提出用の PDF。2026-12-13 のユーザーの
  # 選択: Excel のページ設定（紙・向き・幅のページ数・繰り返す行と列・下の欄）のとおりの PDF にするため）。
  #
  #   Documents::OfficePdf.convert(xlsx_bytes)   # => PDF のバイト列。LibreOffice がなければ Unavailable、変えられなければ Failed
  #
  # - LibreOffice（MPL 2.0）は別のプログラムとして呼ぶ。場所は環境変数 EDC_SOFFICE_PATH、なければ PATH の soffice。
  # - 1 件ごとに一時のフォルダを作り、文書・LibreOffice の利用者の設定・字体の設定をそこに置く（ほかの変換と混ざらない。終わると消す）。
  # - 字体: Excel の Meiryo UI は Noto Sans CJK JP（OFL 1.1。fonts-noto-cjk。太さの固定された字体。LibreOffice は同梱の可変フォントの
  #   太さを選べず細い字になるため）で描く（fontconfig の別名）。
  # - 同時に 2 件まで、1 件 60 秒まで（超えたらプロセスごと止めて Failed）。
  module OfficePdf
    class Error < StandardError; end
    class Unavailable < Error; end
    class Failed < Error; end

    TIMEOUT = 60
    SLOTS = Concurrent::Semaphore.new(2)
    FONTS_CONF = <<~XML
      <?xml version="1.0"?>
      <!DOCTYPE fontconfig SYSTEM "fonts.dtd">
      <fontconfig>
        <include ignore_missing="yes">/etc/fonts/fonts.conf</include>
        <alias binding="same"><family>Meiryo UI</family><prefer><family>Noto Sans CJK JP</family></prefer></alias>
      </fontconfig>
    XML

    module_function

    def convert(xlsx)
      path = soffice_path or raise Unavailable, "LibreOffice（soffice）がありません"
      raise Unavailable, "LibreOffice を動かせません: #{path}" unless File.executable?(path)

      SLOTS.acquire
      begin
        Dir.mktmpdir("edc-office-pdf") do |dir|
          File.binwrite(File.join(dir, "document.xlsx"), xlsx)
          File.write(File.join(dir, "fonts.conf"), FONTS_CONF)
          run(path, dir)
          out = File.join(dir, "document.pdf")
          raise Failed, "PDF ができませんでした" unless File.size?(out)

          File.binread(out)
        end
      ensure
        SLOTS.release
      end
    end

    def run(path, dir)
      cmd = [ path, "--headless", "--norestore", "--nologo", "--nolockcheck", "-env:UserInstallation=file://#{dir}/profile",
              "--convert-to", "pdf", "--outdir", dir, File.join(dir, "document.xlsx") ]
      execute({ "FONTCONFIG_FILE" => File.join(dir, "fonts.conf"), "HOME" => dir }, cmd)
    end

    # シェルを通さず、引数の配列のまま動かす（文書の名前・フォルダはこの部品が作ったもので、利用者の値は入らない）
    def execute(env, cmd)
      Open3.popen2e(env, *cmd, pgroup: true) do |stdin, out, wait|
        stdin.close
        log = Thread.new { read_all(out) }
        unless wait.join(TIMEOUT)
          kill(wait.pid)
          wait.join(5)
          log.kill
          raise Failed, "LibreOffice が #{TIMEOUT} 秒で終わりませんでした"
        end
        text = log.join(5)&.value.to_s
        log.kill
        raise Failed, "LibreOffice が失敗しました（終了コード #{wait.value.exitstatus}）: #{text[0, 300]}" unless wait.value.success?
      end
    rescue SystemCallError => e
      raise Unavailable, "LibreOffice を動かせません: #{e.message}"
    end

    # LibreOffice の出力（失敗の理由に入れる）。止めたときに読み口が閉じても例外にしない
    def read_all(out)
      out.read
    rescue IOError
      ""
    end

    # プロセスのグループごと止める（soffice は子のプロセスで動く）
    def kill(pid)
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def soffice_path
      return ENV["EDC_SOFFICE_PATH"] if ENV["EDC_SOFFICE_PATH"].present?

      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).map { File.join(_1, "soffice") }.find { File.executable?(_1) }
    end
  end
end
