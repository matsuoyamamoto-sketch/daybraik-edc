# frozen_string_literal: true

# 出力の zip を開く（DS-12 7.7）。ダミーデータのほかはパスワード付きなので、画面の「パスワードを表示」と同じ URL から取ったパスワードで開く
module ExportHelpers
  # job: 一覧の props の 1 件（表示の URL を持つ）
  def export_password(job)
    post job[:password_url], as: :json
    raise "パスワードを表示できません: #{response.status} #{response.body}" unless response.ok?

    response.parsed_body["password"]
  end

  # zip をダウンロードして { ファイル名 => 中身 }。後の spec が見る response は zip の応答
  def download_zip(job)
    password = job[:password_url] && export_password(job)
    get job[:files].sole[:url]
    zip_entries(response.body, password)
  end

  def zip_entries(body, password = nil)
    decrypter = password && Zip::AESDecrypter.new(password, Exports::Password::STRENGTH)
    out = {}
    Zip::InputStream.open(StringIO.new(body), decrypter:) do |io|
      while (e = io.get_next_entry)
        out[e.name] = io.read
      end
    end
    out
  end
end

RSpec.configure { |c| c.include ExportHelpers, type: :request }
