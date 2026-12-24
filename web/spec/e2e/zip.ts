// 出力の zip を開く（DS-12 7.7）。ダミーデータのほかは AES-256（WinZip の AE-1・AE-2）で暗号化してあるので、画面の「パスワードを表示」の
// パスワードで戻す。EDC（rubyzip）とは別に、WinZip の仕様（PBKDF2-SHA1 1000 回・AES-CTR・HMAC-SHA1）から書いた読み取り
import { createCipheriv, createHmac, pbkdf2Sync } from "node:crypto"
import { readFileSync } from "node:fs"
import { inflateRawSync } from "node:zlib"
import { expect, type Locator } from "@playwright/test"

export type Zip = { bytes: Buffer; password: string | null }

const AES = 99

// 完了の行の zip をダウンロードし、パスワード（あれば）も画面から読む
export async function downloadZip(row: Locator): Promise<Zip> {
  const page = row.page()
  const [zip] = await Promise.all([page.waitForEvent("download"), row.getByTestId("export-file").filter({ hasText: /\.zip$/ }).click()])
  const bytes = readFileSync((await zip.path())!)
  const show = row.getByTestId("export-password-show")
  if ((await show.count()) === 0) return { bytes, password: null }
  await show.click()
  const password = row.getByTestId("export-password")
  await expect(password).toHaveText(/^[2-9A-Z]{5}(-[2-9A-Z]{5}){3}$/)
  return { bytes, password: await password.textContent() }
}

// zip の中の 1 つのファイルを読む（中央ディレクトリから。格納か deflate だけ）
export function zipEntry(zip: Zip, name: string): Buffer {
  const b = zip.bytes
  const eocd = b.lastIndexOf(Buffer.from([0x50, 0x4b, 0x05, 0x06]))
  let p = b.readUInt32LE(eocd + 16)
  for (let i = 0; i < b.readUInt16LE(eocd + 10); i++) {
    const method = b.readUInt16LE(p + 10)
    const [n, e, c] = [b.readUInt16LE(p + 28), b.readUInt16LE(p + 30), b.readUInt16LE(p + 32)]
    if (b.toString("utf8", p + 46, p + 46 + n) === name) {
      const local = b.readUInt32LE(p + 42)
      const extra = b.subarray(p + 46 + n, p + 46 + n + e)
      // 暗号化した zip は大きさを ZIP64 の欄（元の大きさ・zip の中の大きさの順）に書く
      const size = b.readUInt32LE(p + 20) === 0xffffffff ? Number(extraField(extra, 0x0001).readBigUInt64LE(8)) : b.readUInt32LE(p + 20)
      const start = local + 30 + b.readUInt16LE(local + 26) + b.readUInt16LE(local + 28)
      const data = b.subarray(start, start + size)
      expect(method === AES, `${name} の暗号化`).toBe(zip.password !== null)
      const [plain, actual] = method === AES ? decrypt(data, extraField(extra, 0x9901), zip.password!) : [data, method]
      return actual === 8 ? inflateRawSync(plain) : Buffer.from(plain)
    }
    p += 46 + n + e + c
  }
  throw new Error(`${name} は zip にありません`)
}

function extraField(extra: Buffer, id: number): Buffer {
  let q = 0
  while (extra.readUInt16LE(q) !== id) q += 4 + extra.readUInt16LE(q + 2)
  return extra.subarray(q + 4, q + 4 + extra.readUInt16LE(q + 2))
}

function decrypt(data: Buffer, aes: Buffer, password: string): [Buffer, number] {
  expect(aes.readUInt8(4), "鍵の長さ（3 = AES-256）").toBe(3)
  const actual = aes.readUInt16LE(5)
  const [salt, body, mac] = [data.subarray(0, 16), data.subarray(18, -10), data.subarray(-10)]
  const keys = pbkdf2Sync(password, salt, 1000, 66, "sha1")
  expect(keys.subarray(64).equals(data.subarray(16, 18)), "パスワードの確かめの値").toBe(true)
  expect(createHmac("sha1", keys.subarray(32, 64)).update(body).digest().subarray(0, 10).equals(mac), "改ざんの検出の値").toBe(true)
  // カウンターは 1 から始まる little endian
  const counters = Buffer.alloc(Math.ceil(body.length / 16) * 16)
  for (let i = 0; i < counters.length / 16; i++) counters.writeUInt32LE(i + 1, i * 16)
  const stream = createCipheriv("aes-256-ecb", keys.subarray(0, 32), null).setAutoPadding(false).update(counters)
  const plain = Buffer.alloc(body.length)
  for (let i = 0; i < body.length; i++) plain[i] = body[i] ^ stream[i]
  return [plain, actual]
}
