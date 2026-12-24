// 試験の施設の画面（DS-04 8 章）の登録開始の条件の確認の印（審査委員会の承認・実施医療機関の長の許可・契約。2026-12-16 に日付から
// 変えた。DS-04 3.2・4.2）と変更理由（登録再開・終了・中止だけ。DS-04 4.1）を jsdom で描画する: 一覧の列、詳細の情報の行、属性の変更と
// 追加のチェックボックス（入れた値を送る。理由の欄はない）、状態の変更と一括取り込みの理由の欄、一覧の入力の形（確認の印と状態。
// 2026-12-16）。Inertia（usePage・useForm・Link・useRemember・router）は代わりのもの
import { MantineProvider } from "@mantine/core"
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"

const { formSend, routerPost, openConfirm } = vi.hoisted(() => ({ formSend: vi.fn(), routerPost: vi.fn(), openConfirm: vi.fn() }))

// 確かめの窓（施設の削除）は開いた内容を記録し、テストが onConfirm を呼ぶ
vi.mock("@mantine/modals", () => ({ modals: { openConfirmModal: openConfirm } }))

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  return {
    Head: () => null,
    Link: ({ children, href }: { children: ReactNode; href: string }) => <a href={href}>{children}</a>,
    usePage: () => ({ props: { messages: {}, errors: {} } }),
    useRemember: <T,>(initial: T) => React.useState(initial),
    router: { post: routerPost, on: () => () => {} },
    useForm: <T extends Record<string, unknown>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      return {
        data,
        processing: false,
        errors: {},
        // Inertia と同じく、名前と値か、前の値から次の値を作る関数を受け取る
        setData: (key: keyof T | ((d: T) => T), value?: unknown) =>
          setState((d) => (typeof key === "function" ? key(d) : { ...d, [key]: value })),
        post: (url: string) => formSend("post", url, data),
        patch: (url: string) => formSend("patch", url, data),
        delete: (url: string) => formSend("delete", url, data),
        transform: () => {},
      }
    },
  }
})

import SiteImportsPlan from "@/pages/SiteImports/Plan"
import StudySitesIndex from "@/pages/StudySites/Index"
import StudySitesNew from "@/pages/StudySites/New"
import StudySitesShow from "@/pages/StudySites/Show"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const study = { id: 7, oid: "EX-007" }
// 言葉のキー（usePage の messages は空）
const IRB = "sites.fields.irb_approved"
const HEAD = "sites.fields.head_approved"
const CONTRACT = "sites.fields.contract_signed"

const site = {
  site_code: "01",
  name: "架空病院",
  institution_code: "S000001",
  status: "準備中",
  status_code: "pending",
  status_changed: "",
  irb_approved: true,
  head_approved: false,
  contract_signed: true,
  timezone: "Asia/Tokyo",
  pi: "なし",
  subjects: 0,
  open_queries: 0,
}

const manage = (overrides: Record<string, unknown> = {}) => ({
  lock_version: 3,
  site_code_editable: true,
  editable: true,
  values: {
    site_code: "01",
    institution_code: "S000001",
    name_ja: "架空病院",
    name_en: "",
    irb_approved: true,
    head_approved: false,
    contract_signed: true,
    timezone: "Asia/Tokyo",
  },
  transitions: [],
  urls: { status: "/studies/7/sites/1/status", update: "/studies/7/sites/1" },
  delete: null,
  ...overrides,
})

beforeEach(() => {
  formSend.mockReset()
  routerPost.mockReset()
  openConfirm.mockReset()
})

describe("試験の施設の画面の確認の印", () => {
  it("一覧: 承認・許可・契約の列に 済・未 を出す", () => {
    wrap(
      <StudySitesIndex
        study={study}
        sites={[{ ...site, id: 1, url: "/studies/7/sites/1", edit: null }]}
        limited={false}
        pending_requests={null}
        urls={{ new: null, import: null, list_edit: null, requests: null, csv: "/s.csv", xlsx: "/s.xlsx" }}
      />,
    )
    expect(screen.queryByRole("button", { name: "sites.list_edit.start" })).toBeNull()
    const table = screen.getByTestId("study-sites")
    const headers = within(table)
      .getAllByRole("columnheader")
      .map((th) => th.textContent)
    const at = headers.indexOf(IRB)
    expect(headers.slice(at, at + 3)).toEqual([IRB, HEAD, CONTRACT])
    const cells = within(table)
      .getAllByRole("row")[1]
      .querySelectorAll("td")
    expect([0, 1, 2].map((i) => cells[at + i]?.textContent)).toEqual(["sites.checked", "sites.unchecked", "sites.checked"])
    expect(cells[1]?.textContent).toBe("架空病院 S000001") // 施設名に医療機関コードを添える
  })

  it("一覧の入力の形: 変えた欄だけを確かめの画面へ送り、元に戻した欄は送らない。終了・中止の施設の印は変えられない（2026-12-16）", () => {
    const statuses = (...codes: string[]) => codes.map((value) => ({ value, label: value }))
    const sites = [
      { ...site, id: 1, url: "/s/1", edit: { checks: true, statuses: statuses("pending", "enrolling", "cancelled") } },
      { ...site, id: 2, site_code: "02", url: "/s/2", status_code: "cancelled", edit: { checks: false, statuses: statuses("cancelled", "pending") } },
      { ...site, id: 3, site_code: "03", url: "/s/3", status_code: "closed", edit: { checks: false, statuses: statuses("closed") } },
    ]
    wrap(
      <StudySitesIndex
        study={study}
        sites={sites}
        limited={false}
        pending_requests={null}
        urls={{ new: null, import: null, list_edit: "/studies/7/sites/list_edit/plan", requests: null, csv: "/s.csv", xlsx: "/s.xlsx" }}
      />,
    )
    expect(screen.queryByLabelText(`01 ${HEAD}`)).toBeNull()
    fireEvent.click(screen.getByRole("button", { name: "sites.list_edit.start" }))
    expect(screen.getByText("sites.list_edit.intro")).toBeTruthy()
    expect(screen.queryByText("sites.index.export_csv")).toBeNull() // 入力の形では書き出しを出さない
    expect(screen.queryByLabelText(`02 ${IRB}`)).toBeNull() // 中止
    expect(screen.queryByLabelText(`03 ${IRB}`)).toBeNull() // 終了
    expect(screen.queryByLabelText("03 sites.fields.status")).toBeNull() // 移れる状態がない
    const send = screen.getByRole("button", { name: "sites.list_edit.check" }) as HTMLButtonElement
    expect(send.disabled).toBe(true)

    const head = screen.getByLabelText(`01 ${HEAD}`) as HTMLInputElement
    fireEvent.click(head)
    expect(head.checked).toBe(true)
    expect(head.closest("td")?.dataset.changed).toBe("true")
    const irb = screen.getByLabelText(`01 ${IRB}`)
    fireEvent.click(irb)
    fireEvent.click(irb) // 元に戻した欄は送らない
    expect(irb.closest("td")?.dataset.changed).toBeUndefined()
    fireEvent.change(screen.getByLabelText("02 sites.fields.status"), { target: { value: "pending" } })
    expect(send.disabled).toBe(false)
    fireEvent.click(send)
    expect(routerPost).toHaveBeenCalledWith("/studies/7/sites/list_edit/plan", {
      rows: [
        { id: 1, head_approved: true },
        { id: 2, status: "pending" },
      ],
    })

    fireEvent.click(screen.getByRole("button", { name: "sites.list_edit.discard" }))
    expect(screen.queryByLabelText(`01 ${HEAD}`)).toBeNull()
    expect(screen.getByText("sites.index.export_csv")).toBeTruthy()
  })

  it("詳細: 情報の行に出し、属性の変更はチェックボックスと施設名・医療機関コードの欄で直した値を理由なしで送る", () => {
    wrap(<StudySitesShow study={study} site={site} manage={manage()} closed={false} cancelled={false} urls={{ list: "/studies/7/sites" }} />)
    expect(screen.getAllByText("sites.checked")).toHaveLength(2)
    expect(screen.getByText("sites.unchecked")).toBeTruthy()

    const head = screen.getByLabelText(HEAD) as HTMLInputElement
    expect(head.checked).toBe(false)
    expect((screen.getByLabelText(IRB) as HTMLInputElement).checked).toBe(true)
    fireEvent.click(head)
    fireEvent.change(screen.getByLabelText(/sites\.fields\.name_en/), { target: { value: "Fictional Hospital" } })
    fireEvent.change(screen.getByLabelText(/sites\.fields\.institution_code/), { target: { value: "1310000001" } })
    expect(screen.queryByLabelText(/sites\.reason/)).toBeNull()
    fireEvent.click(screen.getByRole("button", { name: "sites.edit.submit" }))
    expect(formSend).toHaveBeenCalledWith(
      "patch",
      "/studies/7/sites/1",
      expect.objectContaining({
        head_approved: true,
        irb_approved: true,
        contract_signed: true,
        name_ja: "架空病院",
        name_en: "Fictional Hospital",
        institution_code: "1310000001",
        lock_version: 3,
      }),
    )
    expect(formSend.mock.calls[0][2]).not.toHaveProperty("reason")
  })

  it("詳細: 状態の変更の理由の欄は、理由の要る変更（登録再開・終了・中止）を選んだときだけ出す", () => {
    const transitions = [
      { to: "enrollment_closed", label: "登録終了", ready: true, reason_required: false, message: "" },
      { to: "closed", label: "終了", ready: true, reason_required: true, message: "" },
    ]
    wrap(
      <StudySitesShow
        study={study}
        site={{ ...site, status: "登録中", status_code: "enrolling" }}
        manage={manage({ transitions })}
        closed={false}
        cancelled={false}
        urls={{ list: "/studies/7/sites" }}
      />,
    )
    expect(screen.queryByLabelText(/sites\.reason/)).toBeNull()
    fireEvent.click(screen.getByRole("button", { name: "sites.status.submit" }))
    expect(formSend).toHaveBeenLastCalledWith("post", "/studies/7/sites/1/status", expect.objectContaining({ to: "enrollment_closed" }))

    cleanup()
    wrap(
      <StudySitesShow
        study={study}
        site={{ ...site, status: "登録中", status_code: "enrolling" }}
        manage={manage({ transitions: [...transitions].reverse() })}
        closed={false}
        cancelled={false}
        urls={{ list: "/studies/7/sites" }}
      />,
    )
    const reason = screen.getByLabelText(/sites\.reason/) as HTMLInputElement
    expect(reason.required).toBe(true)
    fireEvent.change(reason, { target: { value: "試験の終了の手続き" } })
    fireEvent.click(screen.getByRole("button", { name: "sites.status.submit" }))
    expect(formSend).toHaveBeenLastCalledWith(
      "post",
      "/studies/7/sites/1/status",
      expect.objectContaining({ to: "closed", reason: "試験の終了の手続き" }),
    )
  })

  it("詳細: 中止した施設は属性の欄を出さず、準備中に戻す（理由が要る）だけを出す（2026-12-16）", () => {
    const transitions = [{ to: "pending", label: "準備中", ready: true, reason_required: true, message: "" }]
    wrap(
      <StudySitesShow
        study={study}
        site={{ ...site, status: "中止", status_code: "cancelled" }}
        manage={manage({ transitions, editable: false })}
        closed={false}
        cancelled
        urls={{ list: "/studies/7/sites" }}
      />,
    )
    expect(screen.queryByRole("button", { name: "sites.edit.submit" })).toBeNull()
    expect(screen.queryByLabelText(/sites\.fields\.name_ja/)).toBeNull()
    expect(screen.getByTestId("cancelled-note").textContent).toBe("sites.show.cancelled")
    const reason = screen.getByLabelText(/sites\.reason/) as HTMLInputElement
    fireEvent.change(reason, { target: { value: "誤って中止にした" } })
    fireEvent.click(screen.getByRole("button", { name: "sites.status.submit" }))
    expect(formSend).toHaveBeenLastCalledWith(
      "post",
      "/studies/7/sites/1/status",
      expect.objectContaining({ to: "pending", reason: "誤って中止にした" }),
    )
  })

  it("詳細: 準備中で付与のない施設は、削除の理由を入れて確かめの窓で削除する。付与の記録があれば理由だけを出し、準備中でなければ欄を出さない（2026-12-18）", () => {
    const info = { url: "/studies/7/sites/1", lock_version: 3, blocked: null }
    const show = (m: ReturnType<typeof manage>) =>
      wrap(<StudySitesShow study={study} site={site} manage={m} closed={false} cancelled={false} urls={{ list: "/studies/7/sites" }} />)
    show(manage({ delete: info }))
    const box = within(screen.getByTestId("site-delete"))
    expect(box.getByText("sites.delete.hint")).toBeTruthy()
    fireEvent.change(box.getByLabelText(/sites\.delete\.reason/), { target: { value: "施設を取り違えた" } })
    fireEvent.click(box.getByRole("button", { name: "sites.delete.submit" }))
    expect(formSend).not.toHaveBeenCalled() // 確かめの窓で「削除する」を押すまで送らない
    expect(openConfirm).toHaveBeenCalledTimes(1)
    const opts = openConfirm.mock.calls[0][0] as { confirmProps: unknown; onConfirm: () => void }
    expect(opts.confirmProps).toEqual({ color: "red" })
    opts.onConfirm()
    expect(formSend).toHaveBeenLastCalledWith("delete", "/studies/7/sites/1", { lock_version: 3, reason: "施設を取り違えた" })

    cleanup()
    show(manage({ delete: { ...info, blocked: "付与の記録があるため削除できません" } }))
    expect(screen.getByTestId("site-delete").textContent).toContain("付与の記録があるため削除できません")
    expect(screen.queryByRole("button", { name: "sites.delete.submit" })).toBeNull()

    cleanup()
    show(manage())
    expect(screen.queryByTestId("site-delete")).toBeNull()
  })

  it("追加: 施設番号の欄はなく（自動の連番）、施設名とチェックボックスの値を送り、理由の欄はない", () => {
    wrap(
      <StudySitesNew
        study={study}
        defaults={{ timezone: "Asia/Tokyo" }}
        next_site_code="003"
        directory={null}
        urls={{ create: "/studies/7/sites", list: "/studies/7/sites", institutions: "/studies/7/sites/institutions" }}
      />,
    )
    expect(screen.queryByLabelText(/sites\.fields\.site_code/)).toBeNull()
    expect(screen.getByTestId("next-site-code").textContent).toBe("sites.add.site_code_auto")
    expect((screen.getByLabelText(/sites\.fields\.name_ja/) as HTMLInputElement).required).toBe(true)
    fireEvent.change(screen.getByLabelText(/sites\.fields\.name_ja/), { target: { value: "架空記念病院" } })
    fireEvent.click(screen.getByLabelText(HEAD))
    expect(screen.queryByLabelText(/sites\.reason/)).toBeNull()
    fireEvent.click(screen.getByRole("button", { name: "sites.add.submit" }))
    expect(formSend).toHaveBeenCalledWith(
      "post",
      "/studies/7/sites",
      expect.objectContaining({ name_ja: "架空記念病院", institution_code: "", irb_approved: false, head_approved: true, contract_signed: false }),
    )
    expect(formSend.mock.calls[0][2]).not.toHaveProperty("site_code")
  })
})

describe("施設の一括取り込みの確認の画面の変更理由", () => {
  const props = {
    study,
    info: { file_name: "sites.csv", sha256: "ab" },
    plan: { summary: "", errors: [], warnings: [], changes: [] },
    applicable: true,
    token: "t",
    plan_digest: "sha256:0",
    urls: { apply: "/studies/7/site_import", back: "/studies/7/site_import/new" },
  }

  it("登録再開・終了・中止の行がなければ理由の欄を出さずに適用する", () => {
    wrap(<SiteImportsPlan {...props} reason_required={false} />)
    expect(screen.queryByLabelText(/sites\.import\.change_reason/)).toBeNull()
    fireEvent.click(screen.getByRole("button", { name: "sites.import.apply" }))
    expect(formSend).toHaveBeenCalledWith("post", "/studies/7/site_import", { change_reason: "" })
  })

  it("理由の要る行があれば、入力必須の理由の欄を出す", () => {
    wrap(<SiteImportsPlan {...props} reason_required />)
    const reason = screen.getByLabelText(/sites\.import\.change_reason/) as HTMLTextAreaElement
    expect(reason.required).toBe(true)
  })

  it("一覧の入力の形（info なし）: ファイルの欄を出さず、戻るはブラウザの戻る（一覧の入力が残る。2026-12-16）", () => {
    const back = vi.spyOn(window.history, "back").mockImplementation(() => {})
    wrap(
      <SiteImportsPlan
        {...props}
        info={null}
        applicable={false}
        reason_required={false}
        urls={{ apply: "/studies/7/sites/list_edit", back: "/studies/7/sites" }}
      />,
    )
    expect(screen.getByText("sites.list_edit.plan_title")).toBeTruthy()
    expect(screen.queryByText("sites.import.file")).toBeNull()
    expect(screen.getByText("sites.list_edit.not_applicable")).toBeTruthy()
    fireEvent.click(screen.getByRole("button", { name: "sites.list_edit.back" }))
    expect(back).toHaveBeenCalled()
    back.mockRestore()
  })
})
