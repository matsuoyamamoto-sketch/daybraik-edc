# frozen_string_literal: true

# 置いてあるファイル（Exports::Store・Archives::Store の download の値）を返す。S3 なら 5 分の署名付き URL に移し、手元ならファイルを送る
module StoredFiles
  private

  def send_stored(stored, filename:, type:)
    return redirect_to(stored, allow_other_host: true) if stored.is_a?(String)

    send_file stored, filename:, disposition: "attachment", type:
  end
end
