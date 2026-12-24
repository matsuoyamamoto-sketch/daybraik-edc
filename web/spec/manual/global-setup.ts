// 操作マニュアルの画像の準備: 架空の試験を 2 つの環境に作る（DB は先に edc:db:rebuild で作り直しておく。../manual/README.md）
import { rmSync } from "node:fs"
import { PRODUCTION, UAT } from "./servers"
import { rails, SESSIONS } from "./support"

export default function globalSetup() {
  for (const dir of ["tmp/manual/release", SESSIONS]) rmSync(dir, { recursive: true, force: true }) // 前の回の公開のパッケージとログインの状態
  rails(["edc:manual:prepare"])
  rails(["edc:manual:prepare_production"], PRODUCTION)
}
