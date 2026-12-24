// 公開（DS-11）の画面の部品を jsdom で描画する: リリースの画面（前提条件の ✓/✗、満たさなければ申請できない、パッケージの結果の
// 記録は本番の結果の知らせを待ち（15 秒ごとに読み直す。隠れたタブでは読み直さない）、届かないときの欄はたたみ、確かめのパッケージ ID と版の番号を送り、
// 本番の申請の画面で確かめた印を付けるまで押せない、本番では申請の欄を出さない）、公開の申請の内容（職務分離の表示、承認は署名の
// ダイアログでコメントと一緒に送る、UAT への結果の知らせの状態と送り直し）。Inertia（router・usePage・useForm）と postJson はテストの代わりのものに置き換える
import { MantineProvider } from "@mantine/core"
import { ModalsProvider } from "@mantine/modals"
import { Notifications } from "@mantine/notifications"
import { act, fireEvent, render, screen } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"

const { formPost, reload, postJson, pageProps } = vi.hoisted(() => ({
  formPost: vi.fn(),
  reload: vi.fn(),
  postJson: vi.fn(),
  pageProps: { messages: {}, errors: {} as Record<string, string> },
}))

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  return {
    Head: () => null,
    usePage: () => ({ props: pageProps }),
    router: { post: vi.fn(), reload, on: () => () => undefined, visit: vi.fn(), get: vi.fn() },
    Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
      <a href={href} {...rest}>
        {children}
      </a>
    ),
    useForm: <T extends Record<string, string | boolean>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T | ((d: T) => T), value?: string | boolean) =>
          setState((d) => (typeof key === "function" ? key(d) : { ...d, [key]: value })),
        post: (url: string) => formPost(url, data),
      }
    },
  }
})
vi.mock("@/lib/http", () => ({ postJson, SERVER_CONTACT_EVENT: "edc:server-contact" }))

import PublishRequest, { type Publish } from "@/components/release/PublishRequest"
import ReleasesShow, { RESULT_POLL_MS } from "@/pages/Releases/Show"

const wrap = (node: ReactNode) =>
  render(
    <MantineProvider env="test">
      <ModalsProvider>
        <Notifications />
        {node}
      </ModalsProvider>
    </MantineProvider>,
  )

beforeEach(() => {
  formPost.mockClear()
  reload.mockClear()
  postJson.mockReset()
})

type ShowProps = Parameters<typeof ReleasesShow>[0]

const precondition = (name: string, ok: boolean) => ({ name, label: `name.${name}`, ok, detail: `detail.${name}` })
const baseProps = (over: Partial<ShowProps> = {}): ShowProps => ({
  study: { id: 1, oid: "EX-001" },
  production: false,
  env_label: "UAT",
  versions: { draft: "r2", uat: "u2", published: null },
  plan: {
    uat: "u2",
    expected_label: "v1.0",
    base_label: null,
    applicable: true,
    breaking: false,
    recheck: false,
    preconditions: [precondition("latest_uat", true), precondition("uat_trial", true)],
    counts: [{ migration: "add", count: 2 }],
    changes: [],
  },
  package: null,
  packages: [],
  requests: null,
  migration: null,
  held: { count: 0, forms: [] },
  history: [],
  can_request: true,
  urls: { build: "/studies/1/release/packages", versions: "/studies/1/versions", requests: "/studies/1/requests" },
  ...over,
})

const pkg = {
  package_no: "pkg_01ABCDEFGHJKMNPQRSTVWXYZ00",
  expected_label: "v1.0",
  base_label: null,
  uat: "u2",
  note: "最初の公開",
  requested_by: "demo.dm",
  authors: "demo.dm",
  created_at: "2026-12-11 10:00",
  channel: "画面",
  sent: true,
  sent_at: "2026-12-11 10:00",
  storage_key: "incoming/EX-001/pkg_01ABCDEFGHJKMNPQRSTVWXYZ00.edcpkg",
  manifest_sha256: "ab".repeat(32),
  key_id: "local:ecdsa-p256:x",
  changes: 2,
  urls: { resend: "/resend", record: "/record" },
}

describe("リリースの画面", () => {
  it("前提条件を満たさなければ申請のボタンを押せない。満たせば説明と一緒に送る", () => {
    const blocked = baseProps()
    blocked.plan = { ...blocked.plan!, applicable: false, preconditions: [precondition("latest_uat", true), precondition("uat_trial", false)] }
    const { unmount } = wrap(<ReleasesShow {...blocked} />)
    const rows = screen.getByTestId("release-preconditions").querySelectorAll("tr")
    expect([...rows].map((r) => r.getAttribute("data-ok"))).toEqual(["1", "0"])
    expect((screen.getByTestId("release-submit") as HTMLButtonElement).disabled).toBe(true)
    expect(screen.getByText("release.page.cannot_request")).toBeTruthy()
    unmount()

    wrap(<ReleasesShow {...baseProps()} />)
    fireEvent.change(screen.getByTestId("release-note"), { target: { value: "最初の公開（画面）" } })
    fireEvent.submit(screen.getByTestId("release-submit").closest("form")!)
    expect(formPost).toHaveBeenCalledWith("/studies/1/release/packages", { note: "最初の公開（画面）" })
  })

  it("試行が 0 件の評価なら注意の印を出し、申請は止めない（2026-12-23）", () => {
    const props = baseProps()
    props.plan = { ...props.plan!, preconditions: [precondition("latest_uat", true), { ...precondition("uat_trial", true), caution: true }] }
    wrap(<ReleasesShow {...props} />)
    const rows = screen.getByTestId("release-preconditions").querySelectorAll("tr")
    expect([...rows].map((r) => r.getAttribute("data-caution"))).toEqual([null, "1"])
    expect((screen.getByTestId("release-submit") as HTMLButtonElement).disabled).toBe(false)
  })

  it("送付したパッケージがあれば申請の欄を出さず、結果の記録は確かめのパッケージ ID と版の番号を送る", () => {
    wrap(<ReleasesShow {...baseProps({ package: pkg })} />)
    expect(screen.queryByTestId("release-submit")).toBeNull()
    expect(screen.getByTestId("release-package-no").textContent).toBe(pkg.package_no)
    fireEvent.change(screen.getByTestId("release-confirm-package"), { target: { value: pkg.package_no } })
    fireEvent.change(screen.getByTestId("release-label"), { target: { value: "v1.0" } })
    fireEvent.click(screen.getByTestId("release-record-confirmed"))
    fireEvent.submit(screen.getByTestId("release-record").closest("form")!)
    expect(formPost).toHaveBeenCalledWith("/record", { result: "published", confirm_package: pkg.package_no, confirmed: true, label: "v1.0", comment: "" })
  })

  it("送付の後は本番の結果を待つと出し、15 秒ごとに画面を読み直す（押すボタンはない。隠れたタブでは読み直さない）", () => {
    vi.useFakeTimers()
    try {
      const { unmount } = wrap(<ReleasesShow {...baseProps({ package: pkg })} />)
      expect(screen.getByTestId("release-waiting").textContent).toContain("release.page.waiting")
      expect(screen.queryByTestId("release-check-result")).toBeNull()
      act(() => vi.advanceTimersByTime(RESULT_POLL_MS - 1))
      expect(reload).not.toHaveBeenCalled()
      act(() => vi.advanceTimersByTime(1))
      expect(reload).toHaveBeenCalledTimes(1)
      const hidden = vi.spyOn(document, "hidden", "get").mockReturnValue(true)
      act(() => vi.advanceTimersByTime(RESULT_POLL_MS))
      expect(reload).toHaveBeenCalledTimes(1)
      hidden.mockRestore()
      unmount()
      act(() => vi.advanceTimersByTime(RESULT_POLL_MS * 2))
      expect(reload).toHaveBeenCalledTimes(1) // 画面を離れたら止める
    } finally {
      vi.useRealTimers()
    }
  })

  it("手で記録する欄は「届かないとき」を開いて出す", () => {
    wrap(<ReleasesShow {...baseProps({ package: pkg })} />)
    const fallback = screen.getByTestId("release-fallback")
    expect(fallback.textContent).toBe("release.page.fallback")
    expect(screen.getByTestId("release-record").closest("[aria-hidden]")?.getAttribute("aria-hidden")).toBe("true")
    fireEvent.click(fallback)
    expect(screen.getByTestId("release-record").closest("[aria-hidden='true']")).toBeNull()
  })

  it("送付できていないパッケージには、結果を待つとは出さず、読み直さない", () => {
    vi.useFakeTimers()
    try {
      wrap(<ReleasesShow {...baseProps({ package: { ...pkg, sent: false, sent_at: null, storage_key: null } })} />)
      expect(screen.queryByTestId("release-waiting")).toBeNull()
      act(() => vi.advanceTimersByTime(RESULT_POLL_MS * 2))
      expect(reload).not.toHaveBeenCalled()
    } finally {
      vi.useRealTimers()
    }
  })

  it("結果の記録は、本番の申請の画面で確かめた印を付けるまで押せず、結果を変えると印は外れる", () => {
    wrap(<ReleasesShow {...baseProps({ package: pkg })} />)
    const record = screen.getByTestId("release-record") as HTMLButtonElement
    const confirmed = screen.getByTestId("release-record-confirmed") as HTMLInputElement
    expect(screen.getByTestId("release-record-hint").textContent).toBe("release.page.record_hint")
    expect(screen.getByText("release.page.record_confirm_published")).toBeTruthy()
    expect(record.disabled).toBe(true)
    fireEvent.submit(record.closest("form")!)
    expect(formPost).not.toHaveBeenCalled() // 印がなければ送らない
    fireEvent.click(confirmed)
    expect(record.disabled).toBe(false)
    fireEvent.click(screen.getByText("release.results.rejected"))
    expect(screen.getByText("release.page.record_confirm_rejected")).toBeTruthy()
    expect((screen.getByTestId("release-record-confirmed") as HTMLInputElement).checked).toBe(false)
    expect(record.disabled).toBe(true)
  })

  it("本番では申請・結果の記録の欄を出さず、公開の申請と移行の状態を並べる", () => {
    wrap(
      <ReleasesShow
        {...baseProps({
          production: true,
          plan: null,
          packages: null,
          versions: { draft: null, uat: null, published: "v1.0" },
          migration: { label: "v1.0", done: 3, total: 9 },
          requests: [
            {
              label: "CR-1",
              url: "/studies/1/requests/1",
              status: "承認待ち",
              status_code: "pending",
              version_label: "v1.0",
              package: pkg.package_no,
              requested_by: "demo.dm",
              requested_at: "2026-12-11 10:00",
            },
          ],
          can_request: false,
        })}
      />,
    )
    expect(screen.queryByTestId("release-preconditions")).toBeNull()
    expect(screen.queryByTestId("release-package")).toBeNull()
    expect(screen.getByTestId("release-requests").textContent).toContain("CR-1")
    expect(screen.getByTestId("release-published").textContent).toBe("v1.0")
    expect(screen.getByTestId("release-migration").textContent).toContain("release.page.migration")
  })
})

const publish = (over: Partial<Publish> = {}): Publish => ({
  package: pkg.package_no,
  version_label: "v1.0",
  base_label: null,
  uat: "u2（r2）",
  protocol_version: "1.0",
  requested_by: "demo.dm",
  requested_at: "2026-12-11T01:00:00Z",
  authors: "demo.dm",
  note: "最初の公開",
  uat_trial: null,
  reviews: "承認したレビュー 1 件",
  documents: "p.pdf",
  changes: [],
  impact_total: { changed_forms: 4, changed_subjects: 2 },
  impact_forms: [{ form_oid: "DM", migration: "再確認", forms: 2, subjects: 2, frozen: 0, locked: 1 }],
  access: [],
  manifest_sha256: "ab".repeat(32),
  key_id: "local:ecdsa-p256:x",
  imported_at: "2026-12-11 10:05",
  approval: null,
  migration: null,
  result_notice: null,
  sod: false,
  sign: { url: "/studies/1/requests/1/publish_approve", meaning: "承認: 公開します", signer_name: "事務局（demo.lead）", first_reauth: true, target: "公開版 v1.0" },
  ...over,
})

describe("公開の申請の内容（本番）", () => {
  it("承認は署名のダイアログで、コメントと一緒にログイン ID とパスワードを送る", async () => {
    postJson.mockResolvedValue({ ok: true, message: "v1.0 を公開しました。" })
    wrap(<PublishRequest publish={publish()} />)
    expect(screen.getByTestId("publish-label").textContent).toBe("v1.0")
    fireEvent.change(screen.getByLabelText("release.publish_page.approval_comment"), { target: { value: "影響を確かめた" } })
    fireEvent.click(screen.getByTestId("publish-approve"))
    expect(screen.getByTestId("sign-meaning").textContent).toContain("承認: 公開します")
    expect(screen.getByTestId("sign-targets").textContent).toContain("公開版 v1.0")
    fireEvent.change(screen.getByTestId("sign-login"), { target: { value: "demo.lead" } })
    fireEvent.change(screen.getByTestId("sign-password"), { target: { value: "pw" } })
    await act(async () => fireEvent.click(screen.getByTestId("sign-submit")))
    expect(postJson).toHaveBeenCalledWith("/studies/1/requests/1/publish_approve", { comment: "影響を確かめた", login: "demo.lead", password: "pw" })
    expect(reload).toHaveBeenCalledTimes(1)
  })

  it("申請者・作成者には承認のボタンを出さず、職務分離の理由を出す。承認済みは署名の記録を出す", () => {
    wrap(
      <PublishRequest
        publish={publish({
          sign: null,
          sod: true,
          approval: { signer: "事務局（demo.lead）", signed_at: "2026-12-11 11:00", meaning: "承認", content_sha256: "cd".repeat(32), comment: null },
          migration: { done: 9, total: 9 },
        })}
      />,
    )
    expect(screen.queryByTestId("publish-approve")).toBeNull()
    expect(screen.getByTestId("publish-sod")).toBeTruthy()
    expect(screen.getByTestId("publish-approval").textContent).toContain("demo.lead")
    expect(screen.getByTestId("publish-migration")).toBeTruthy()
  })

  it("決まった申請は UAT への結果の知らせの状態を出し、送れていなければ送り直しのボタンを出す", () => {
    const { unmount } = wrap(
      <PublishRequest publish={publish({ sign: null, result_notice: { sent: false, sent_at: null, storage_key: null, resend_url: "/studies/1/requests/1/publish_result" } })} />,
    )
    expect(screen.getByTestId("publish-result-notice").textContent).toContain("release.result_notice.not_sent")
    expect(screen.getByTestId("publish-result-resend")).toBeTruthy()
    unmount()
    wrap(<PublishRequest publish={publish({ sign: null, result_notice: { sent: true, sent_at: "2026-12-13 18:00", storage_key: "incoming/EX/pkg.edcres", resend_url: null } })} />)
    expect(screen.getByTestId("publish-result-notice-sent").textContent).toBe("release.result_notice.sent_at")
    expect(screen.queryByTestId("publish-result-resend")).toBeNull()
  })
})
