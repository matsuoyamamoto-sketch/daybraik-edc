# frozen_string_literal: true

require "ferrum"

module Documents
  # 同じ形の文書をたくさん、複数のブラウザで並べて PDF にする（アーカイブの症例 PDF。DS-13 7.2・20.9。2026-12-23）
  #
  #   PdfPool.open(workers: 4) do |pool|
  #     pool.render_each(htmls) { |pdf| … }   # htmls は each で順に読む（lazy でよい）。PDF は htmls と同じ順に渡す
  #   end
  #
  # - htmls を読むのとブロックを呼ぶのは、呼び出したスレッドだけ（DB・zip をほかのスレッドから使わない）。別のスレッドはブラウザの操作だけ
  # - 先に読むのは workers の 2 倍まで（文書が何件あっても、メモリはほぼ同じ）
  # - 1 つのブラウザの中では、ページを開いたまま文書をまるごと入れ替える（9.6 MB のフォントを文書ごとに読み直さない）。守りは Pdf と同じ
  #   （外につながない・スクリプトを動かさない。assets は使えない）
  # - ブラウザは RECYCLE 件ごとに新しくする。描けなかった文書は、新しいブラウザで 1 回だけ描き直し、それでもだめなら Pdf::Failed
  # - Pdf の「同時に 2 つまで」の枠は、全体で 1 つだけ使う（残りの 1 つで、画面や出力の PDF を待たせない）
  class PdfPool
    RECYCLE = 200
    TRIES = 2
    PARTS = %r{\A(?<open>.*?<html[^>]*>)(?<inner>.*)</html>\s*\z}m
    FONT = '12px "EDC Noto Sans JP"'
    # 文書（<html> の中身）を入れ替え、フォントを使える状態にする。=> フォントを使えるか
    SWAP = <<~JS.freeze
      (document.documentElement.innerHTML = arguments[0],
        document.fonts.load(#{JSON.generate(FONT)}, "あ").then(() => document.fonts.ready).then(() => document.fonts.check(#{JSON.generate(FONT)}, "あ")))
    JS

    def self.open(workers:)
      Pdf::SLOTS.acquire
      pool = new(workers)
      begin
        yield pool
      ensure
        pool.close
      end
    ensure
      Pdf::SLOTS.release
    end

    def initialize(workers)
      @jobs = Queue.new
      @size = workers
      @threads = Array.new(workers) { Thread.new { work } }
    end

    def render_each(htmls)
      waiting = []
      take = lambda do
        result = waiting.shift.pop
        raise result if result.is_a?(Exception)

        yield result
      end
      htmls.each do |html|
        waiting << Queue.new
        @jobs << [ html, waiting.last ]
        take.call if waiting.size >= @size * 2
      end
      take.call until waiting.empty?
    end

    # 残った文書は描かずに、ブラウザをすべて閉じる
    def close
      @jobs.clear
      @jobs.close
      @threads.each(&:join)
    end

    private

    def work
      tab = Tab.new
      while (html, result = @jobs.pop)
        result << begin
          tab.render(html)
        rescue StandardError => e
          e
        end
      end
    ensure
      tab&.quit
    end

    # 1 つのブラウザと、その中の 1 つのページ（1 つのスレッドだけが使う）
    class Tab
      def render(html)
        tries = 0
        begin
          tries += 1
          draw(html)
        rescue Ferrum::BinaryNotFoundError, Ferrum::ProcessTimeoutError, SystemCallError => e
          quit
          raise Pdf::Unavailable, e.message
        rescue Ferrum::Error, Pdf::Failed => e
          quit
          retry if tries < TRIES
          raise Pdf::Failed, e.message
        end
      end

      def quit
        @browser&.quit
      rescue StandardError => e
        Rails.logger.warn("[pdf] ブラウザを閉じられません: #{e.class}: #{e.message}")
      ensure
        @browser = @page = nil
      end

      private

      def draw(html)
        parts = PARTS.match(html.sub("</head>", "#{Pdf::FONT_CSS}</head>")) or raise Pdf::Failed, "<html> のない文書です"
        quit if @browser && (@count >= RECYCLE || @open != parts[:open])
        if @browser
          raise Pdf::Failed, "フォントを使えません" unless @page.evaluate(SWAP, parts[:inner])
        else
          start(html, parts[:open])
        end
        @count += 1
        Pdf.print(@page)
      end

      # 新しいブラウザの 1 件目は、ふつうに読み込む（後の文書は同じ <html> の開始タグのものだけ入れ替える）
      def start(html, open)
        @count = 0
        @open = open
        @browser = Pdf.launch
        @page = @browser.create_page
        Pdf.load(@page, html)
      end
    end
  end
end
