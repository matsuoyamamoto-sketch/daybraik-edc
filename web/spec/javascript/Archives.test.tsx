// 全体のアーカイブの画面（DS-13 6.4・10・11 章。段階 16 の 16-5。2026-12-18 のユーザーの選択「共通のサイドバーに一覧と詳細」
// 「ファイルごと」）: 一覧（状態・満了日・保持期限・通知・決定を待つ申請）、詳細のファイルごとのダウンロード（非盲検には印・権限と状態）、
// 保存期間の延長（新しい満了日）と廃棄の申請（種類の選択・確かめの窓）、承認（電子署名）・却下・取り下げ、試験の申請は決めない、
// 廃棄の承認の後・延長の承認の後の読み直し。試験の「終了とアーカイブ」の画面は、全体の申請を見せるだけ
import { MantineProvider } from "@mantine/core"
import { DatesProvider } from "@mantine/dates"
import { ModalsProvider } from "@mantine/modals"
import { Notifications } from "@mantine/notifications"
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"
import type { ArchiveDetail, ArchiveEntry, ArchiveListRow } from "@/types/archives"
import type { LifecycleProps } from "@/types/lifecycle"

const { post, postJson, reload, pageProps } = vi.hoisted(() => ({
  post: vi.fn(),
  postJson: vi.fn(),
  reload: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", () => ({
  Head: () => null,
  usePage: () => ({ props: pageProps }),
  router: { post, reload, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))
vi.mock("@/lib/http", () => ({ postJson, SERVER_CONTACT_EVENT: "edc:server-contact" }))

import ArchivesIndex from "@/pages/Admin/Archives/Index"
import ArchivesShow from "@/pages/Admin/Archives/Show"
import LifecycleIndex from "@/pages/Lifecycle/Index"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <DatesProvider settings={{ locale: "ja" }}>
        <ModalsProvider>
          <Notifications />
          {node}
        </ModalsProvider>
      </DatesProvider>
    </MantineProvider>,
  )

const NUM = "arc_01HZZZZZZZZZZZZZZZZZZZZZZZ"
const base = `/admin/archives/${NUM}`
const urls = { list: "/admin/archives", request: `${base}/requests`, approve: null, reject: null, withdraw: null }
const files: ArchiveDetail["files"] = [
  { name: "manifest.json", part: "archive", bytes: 2048, sha256: "a".repeat(64), url: `${base}/files/manifest.json` },
  { name: "addendum/manifest.json", part: "addendum", bytes: 512, sha256: "b".repeat(64), url: `${base}/files/addendum/manifest.json` },
  { name: "db_unblinded/manifest.json", part: "unblinded", bytes: 256, sha256: "c".repeat(64), url: `${base}/files/db_unblinded/manifest.json` },
]
const detail = (o: Partial<ArchiveDetail> = {}): ArchiveDetail => ({
  study: { oid: "EX-001", name: "架空試験", status: "archived", closed_at: "2026-12-18 10:00（Asia/Tokyo）", retention_years: 15 },
  archive: {
    number: NUM, status: "purged", current: true, location: `archive/EX-001/${NUM}`, manifest_sha256: "d".repeat(64),
    requested_at: null, built_at: null, verified_at: null, finalized_at: null, purged_at: null, disposed_at: null,
    retain_until: "2041-12-18", object_lock_until: "2041-12-18", object_lock_at: "2026-12-18 12:00（Asia/Tokyo）",
    notices: { d180: null, d30: null }, disposal: null,
  },
  files, can_manage: true, downloadable: true, current: null, history: [], can_request: ["extend"],
  extend_limits: { min: "2041-12-19", max: "2051-12-18" }, can_decide: false, can_reject: false, can_withdraw: false, polling: false,
  sign: { signer_name: "承認 花子（apr.hanako）", first_reauth: true }, urls, ...o,
})
const entry: ArchiveEntry = {
  id: 9, number: "lcr_01HZZZZZZZZZZZZZZZZZZZZZZZ", kind: "extend", status: "pending", reason: "承認の日から 3 年後まで",
  retain_from: "2041-12-18", retain_to: "2044-12-18", requested_by: "管理 太郎", requested_at: "2026-12-18 13:00（Asia/Tokyo）", own: false,
  decided_by: null, decided_at: null, comment: null, signature: null,
}

beforeEach(() => {
  post.mockClear()
  reload.mockClear()
  postJson.mockReset()
  pageProps.errors = {}
})

describe("全体のアーカイブの一覧", () => {
  it("試験・番号（詳細へ）・状態・満了日・保持期限・通知・決定を待つ申請。前のアーカイブには印。ないときは知らせる", () => {
    const row: ArchiveListRow = {
      number: NUM, status: "purged", current: true, study: { oid: "EX-001", name: "架空試験", status: "archived" }, retain_until: "2041-12-18",
      object_lock_until: "2041-12-18", notices: { d180: "2041-06-21 03:00", d30: null }, pending: "dispose", url: base,
    }
    const old = { ...row, number: "arc_01HYYYYYYYYYYYYYYYYYYYYYYY", status: "void" as const, current: false, pending: null, notices: { d180: null, d30: null } }
    const { unmount } = wrap(<ArchivesIndex archives={[row, old]} can_manage can_approve={false} />)
    const r = screen.getByTestId(`archive-row-${NUM}`)
    expect(r.textContent).toContain("EX-001")
    expect(r.textContent).toContain("lifecycle.archive.statuses.purged")
    expect(r.textContent).toContain("archives.notice_180")
    expect(r.textContent).not.toContain("archives.notice_30")
    expect(screen.getByTestId(`archive-pending-${NUM}`).textContent).toContain("lifecycle.kinds.dispose")
    expect(screen.getByTestId(`archive-link-${NUM}`).getAttribute("href")).toBe(base)
    expect(screen.getByTestId("archive-row-arc_01HYYYYYYYYYYYYYYYYYYYYYYY").textContent).toContain("archives.not_current")
    expect(screen.getByTestId("archive-row-arc_01HYYYYYYYYYYYYYYYYYYYYYYY").textContent).toContain("archives.notice_none")
    unmount()
    wrap(<ArchivesIndex archives={[]} can_manage={false} can_approve />)
    expect(screen.getByTestId("archives-none")).toBeTruthy()
  })
})

describe("全体のアーカイブの詳細", () => {
  it("ファイルごとのダウンロード（非盲検には印）。管理の権限がない・ダウンロードできない状態はリンクを出さない", () => {
    const { unmount } = wrap(<ArchivesShow detail={detail()} />)
    expect(screen.getByTestId("archive-file-db_unblinded/manifest.json").getAttribute("data-part")).toBe("unblinded")
    expect(screen.getByTestId("archive-file-db_unblinded/manifest.json").textContent).toContain("archives.files.parts.unblinded")
    expect(screen.getByTestId("archive-download-addendum/manifest.json").getAttribute("href")).toBe(`${base}/files/addendum/manifest.json`)
    expect(screen.getByTestId("archive-files-hint").textContent).toContain("archives.files.hint")
    unmount()
    const none = files.map((f) => ({ ...f, url: null }))
    const second = wrap(<ArchivesShow detail={detail({ files: none, can_manage: false, downloadable: false, can_request: [] })} />)
    expect(screen.queryByTestId("archive-download-manifest.json")).toBeNull()
    expect(screen.getByTestId("archive-files-hint").textContent).toContain("archives.files.no_permission")
    expect(screen.queryByTestId("archive-request-form")).toBeNull()
    second.unmount()
    wrap(<ArchivesShow detail={detail({ files: none, downloadable: false, archive: { ...detail().archive, status: "purging" } })} />)
    expect(screen.getByTestId("archive-files-hint").textContent).toContain("archives.files.not_downloadable")
  })

  it("延長の申請は新しい満了日と理由が要り、確かめの窓に満了日の変更。廃棄は種類を選んで申請する", async () => {
    const { unmount } = wrap(<ArchivesShow detail={detail()} />)
    expect(screen.getByTestId("archive-request-hint").textContent).toContain("archives.request.extend_hint")
    const button = screen.getByTestId("archive-request") as HTMLButtonElement
    fireEvent.change(screen.getByTestId("archive-reason"), { target: { value: "承認の日から 3 年後まで" } })
    expect(button.disabled).toBe(true) // 新しい満了日がない
    const date = screen.getByTestId("archive-retain-until")
    fireEvent.change(date, { target: { value: "2044-12-18" } })
    fireEvent.blur(date)
    await waitFor(() => expect(button.disabled).toBe(false))
    fireEvent.click(button)
    fireEvent.click(await screen.findByTestId("archive-request-submit"))
    expect(post).toHaveBeenCalledWith(`${base}/requests`, { kind: "extend", reason: "承認の日から 3 年後まで", retain_until: "2044-12-18" }, expect.anything())
    unmount()

    post.mockClear()
    wrap(<ArchivesShow detail={detail({ can_request: ["extend", "dispose"] })} />)
    expect((screen.getByTestId("archive-request") as HTMLButtonElement).disabled).toBe(true)
    fireEvent.click(screen.getByTestId("archive-kind-dispose"))
    expect(screen.queryByTestId("archive-retain-until")).toBeNull()
    fireEvent.change(screen.getByTestId("archive-reason"), { target: { value: "保存期間が満了したため" } })
    fireEvent.click(screen.getByTestId("archive-request"))
    fireEvent.click(await screen.findByTestId("archive-request-submit"))
    expect(post).toHaveBeenCalledWith(`${base}/requests`, { kind: "dispose", reason: "保存期間が満了したため" }, expect.anything())
  })

  it("承認は署名の窓（意味・満了日の変更・manifest）、却下は理由 5 文字以上。試験の申請は決めず、自分の申請は取り下げだけ", async () => {
    postJson.mockResolvedValue({ ok: true, message: "延長しました" })
    const u = { ...urls, approve: `${base}/requests/9/approve`, reject: `${base}/requests/9/reject` }
    const first = wrap(<ArchivesShow detail={detail({ current: entry, can_request: [], can_decide: true, can_reject: true, urls: u })} />)
    expect(screen.getByTestId("archive-current-change").textContent).toContain("archives.retain_change")
    const reject = screen.getByTestId("archive-reject") as HTMLButtonElement
    expect(reject.disabled).toBe(true)
    fireEvent.change(screen.getByTestId("archive-comment"), { target: { value: "根拠を確かめる" } })
    fireEvent.click(reject)
    fireEvent.click(await screen.findByTestId("archive-reject-submit"))
    expect(post).toHaveBeenCalledWith(`${base}/requests/9/reject`, { comment: "根拠を確かめる" }, expect.anything())
    fireEvent.change(screen.getByTestId("archive-comment"), { target: { value: "" } })
    fireEvent.click(screen.getByTestId("archive-approve"))
    expect((await screen.findByTestId("sign-meaning")).textContent).toContain("lifecycle.meanings.extend")
    expect(screen.getByTestId("sign-targets").textContent).toContain("archives.sign_target_extend")
    expect(screen.getByTestId("archive-sign-text").textContent).toContain("承認の日から 3 年後まで")
    fireEvent.change(screen.getByTestId("sign-login"), { target: { value: "apr.hanako" } })
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "pw" } })
    fireEvent.click(screen.getByTestId("sign-submit"))
    await waitFor(() => expect(postJson).toHaveBeenCalledWith(`${base}/requests/9/approve`, { comment: "", login: "apr.hanako", password: "pw" }))
    first.unmount()

    const other = wrap(<ArchivesShow detail={detail({ current: { ...entry, kind: "reopen" }, can_request: [] })} />)
    expect(screen.getByTestId("archive-other-pending").textContent).toContain("archives.other_pending")
    expect(screen.queryByTestId("archive-approve")).toBeNull()
    expect(screen.queryByTestId("archive-waiting")).toBeNull()
    other.unmount()
    wrap(<ArchivesShow detail={detail({ current: { ...entry, own: true }, can_request: [], can_withdraw: true, urls: { ...urls, withdraw: `${base}/requests/9/withdraw` } })} />)
    expect(screen.getByTestId("archive-waiting").textContent).toContain("lifecycle.own_request")
    expect(screen.getByTestId("archive-withdraw")).toBeTruthy()
  })

  it("廃棄の承認の後（保持期限の前は待ち・後は読み直す）・廃棄済み（記録とダウンロードなし）・延長の後の延ばし直し", () => {
    vi.useFakeTimers()
    try {
      const disposing = { ...detail().archive, status: "disposing" as const, retain_until: "2026-12-17", object_lock_until: "2027-01-05" }
      const waitView = wrap(<ArchivesShow detail={detail({ archive: disposing, can_request: [] })} />)
      expect(screen.getByTestId("archive-disposing").textContent).toContain("archives.disposing_wait")
      act(() => vi.advanceTimersByTime(10_000))
      expect(reload).not.toHaveBeenCalled()
      waitView.unmount()
      const nowView = wrap(<ArchivesShow detail={detail({ archive: disposing, can_request: [], polling: true })} />)
      expect(screen.getByTestId("archive-disposing").textContent).toContain("archives.disposing_now")
      act(() => vi.advanceTimersByTime(5000))
      expect(reload).toHaveBeenCalledWith({ only: ["detail"] })
      nowView.unmount()
      reload.mockClear()
      const disposed = { ...detail().archive, status: "disposed" as const, disposal: { objects: 120, audit_objects: 3, note: null } }
      const doneView = wrap(<ArchivesShow detail={detail({ archive: disposed, files: files.map((f) => ({ ...f, url: null })), downloadable: false, can_request: [] })} />)
      expect(screen.getByTestId("archive-disposal").textContent).toContain("archives.disposal_value")
      expect(screen.getByTestId("archive-disposed")).toBeTruthy()
      expect(screen.queryByTestId("archive-download-manifest.json")).toBeNull()
      doneView.unmount()
      wrap(<ArchivesShow detail={detail({ polling: true, can_request: [] })} />)
      expect(screen.getByTestId("archive-lock-pending")).toBeTruthy()
      act(() => vi.advanceTimersByTime(5000))
      expect(reload).toHaveBeenCalledTimes(1)
    } finally {
      vi.useRealTimers()
    }
  })

  it("入力の誤りは上に出す", () => {
    pageProps.errors = { archive: "新しい満了日は 2041-12-19 以後にしてください。" }
    wrap(<ArchivesShow detail={detail()} />)
    expect(screen.getByTestId("archive-error").textContent).toContain("2041-12-19")
  })
})

describe("試験の「終了とアーカイブ」の画面", () => {
  it("全体の権限の申請（廃棄・延長）は見せるだけで、全体の画面で決めると知らせる", () => {
    const l: LifecycleProps = {
      status: "archived", oid: "EX-001", closed_at: null, retention_years: 15, retain_until: "2041-12-18", retain_until_preview: "2041-12-18",
      preconditions: [], current: { ...entry, own: false, kind: "extend" }, history: [], archive: null, can_request: [], can_decide: false,
      can_reject: false, can_withdraw: false, preconditions_changed: false, sign: { signer_name: "x", first_reauth: false },
      urls: { request: "/studies/1/lifecycle", approve: null, reject: null, withdraw: null, locks: null, queries: null },
    }
    wrap(<LifecycleIndex study={{ id: 1, oid: "EX-001" }} lifecycle={l} />)
    expect(screen.getByTestId("lifecycle-waiting").textContent).toContain("lifecycle.global_request")
    expect(screen.queryByTestId("lifecycle-approve")).toBeNull()
  })
})
