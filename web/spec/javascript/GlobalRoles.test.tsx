// 管理者権限の画面（DS-01 5.6、DS-02 3.1。2026-12-14）を jsdom で描画する: 利用者の詳細の管理者権限の欄（付いているロールごとに外す、
// 持っていないロールだけを付ける選択肢）、招待の再送、試験の利用者の行ごとの取り消し、招待の欄（管理者権限では施設の欄を出さず、
// 理由を必須にし、施設を送らない）。利用者情報の変更（氏名・メール。メールを変えるときだけ確かめの窓。2026-12-19）と、アカウントの画面の
// 本人による氏名の変更と表示の設定（言語・タイムゾーン。段階 20 の 20-6）。Inertia（usePage・useForm・router）は代わりのもの
import { MantineProvider } from "@mantine/core"
import { act, fireEvent, render, screen, within } from "@testing-library/react"
import type { ReactNode } from "react"
import { beforeEach, describe, expect, it, vi } from "vitest"

const { formPost } = vi.hoisted(() => ({ formPost: vi.fn() }))

vi.mock("@inertiajs/react", async () => {
  const React = await vi.importActual<typeof import("react")>("react")
  return {
    Head: () => null,
    Link: ({ children, href }: { children: ReactNode; href: string }) => <a href={href}>{children}</a>,
    usePage: () => ({ props: { messages: {}, errors: {} } }),
    router: { post: vi.fn(), get: vi.fn(), on: () => () => undefined, visit: vi.fn() },
    useForm: <T extends Record<string, unknown>>(initial: T) => {
      const [data, setState] = React.useState(initial)
      const transformer = React.useRef<(d: T) => unknown>((d) => d)
      return {
        data,
        processing: false,
        errors: {},
        setData: (key: keyof T, value?: unknown) => setState((d) => ({ ...d, [key]: value })),
        transform: (fn: (d: T) => unknown) => {
          transformer.current = fn
        },
        reset: () => setState(initial),
        post: (url: string) => formPost(url, transformer.current(data)),
      }
    },
  }
})

import InviteForm from "@/components/InviteForm"
import AccountsShow from "@/pages/Accounts/Show"
import AdminUsersShow from "@/pages/Admin/Users/Show"
import StudyMembersIndex from "@/pages/StudyMembers/Index"

const wrap = (node: ReactNode) => render(<MantineProvider env="test">{node}</MantineProvider>)
const options = (...labels: string[]) => labels.map((label, i) => ({ value: String(i + 1), label }))

const showProps = (extra = {}) => ({
  user: {
    login: "hanako@example.org", name: "佐藤 花子", email: "hanako@example.org", status: "有効", locked: "なし", mfa: "あり",
    recovery_remaining: 10, sessions: 0, last_login_at: "", password_expires_at: "", locale: "日本語", time_zone: "Asia/Tokyo（UTC+09:00）",
  },
  global_roles: [
    { id: 7, label: "AUDIT_GLOBAL（全体の監査証跡の閲覧）", granted_at: "2026-12-14 10:00", revoke_url: "/admin/users/3/global_roles/7/revoke" },
  ],
  grantable_roles: [
    { value: "4", label: "STUDY_ADMIN（試験の作成とライブラリの登録）" },
    { value: "5", label: "LIBRARY_MGR（CRF ライブラリの管理）" },
  ],
  grant_url: "/admin/users/3/global_roles",
  resend_url: null,
  assignments: ["EX-001 / DM"],
  grants: [],
  operations: [],
  reset_mfa: { label: "多要素認証をリセットする", url: "/admin/users/3/reset_mfa" },
  revoke_url: "/admin/users/3/revoke_oauth",
  verification_methods: options("職員名簿・人事情報"),
  profile: { name_ja: "佐藤 花子", name_en: "", email: "Hanako@example.org", login: "hanako@example.org", url: "/admin/users/3/profile" },
  previous_logins: [],
  ...extra,
})

describe("管理者権限の画面", () => {
  beforeEach(() => formPost.mockReset())

  it("利用者の詳細: 付いているロールごとに理由を入れて外し、持っていないロールをチェックボックスでいっぺんに選んで理由を入れて付ける", () => {
    wrap(<AdminUsersShow {...showProps()} />)
    const card = screen.getByTestId("global-roles")
    expect(within(card).getByText("AUDIT_GLOBAL（全体の監査証跡の閲覧）")).toBeTruthy()

    const revoke = within(card).getByText("admin.users.revoke").closest("form") as HTMLFormElement
    fireEvent.change(within(revoke).getByRole("textbox"), { target: { value: "異動" } })
    fireEvent.submit(revoke)
    expect(formPost).toHaveBeenLastCalledWith("/admin/users/3/global_roles/7/revoke", { reason: "異動" })

    const grant = screen.getByTestId("global-role-grant") as HTMLFormElement
    const button = within(grant).getByRole("button", { name: "admin.users.grant" }) as HTMLButtonElement
    expect(button.disabled).toBe(true) // 何も選んでいなければ押せない
    fireEvent.click(within(grant).getByLabelText("STUDY_ADMIN（試験の作成とライブラリの登録）"))
    fireEvent.click(within(grant).getByLabelText("LIBRARY_MGR（CRF ライブラリの管理）"))
    expect(button.disabled).toBe(false)
    fireEvent.change(within(grant).getByRole("textbox", { name: "members.reason" }), { target: { value: "試験の作成とライブラリの担当" } })
    fireEvent.submit(grant)
    expect(formPost).toHaveBeenLastCalledWith("/admin/users/3/global_roles", { role_ids: ["4", "5"], reason: "試験の作成とライブラリの担当" })
    expect(screen.queryByText("admin.users.resend")).toBeNull()
  })

  it("利用者の詳細: 管理者権限がなく付けられるロールもなければ、その旨だけ。招待中なら再送のボタン", () => {
    wrap(<AdminUsersShow {...showProps({ global_roles: [], grantable_roles: [], assignments: [], resend_url: "/admin/users/3/resend" })} />)
    expect(screen.getByText("admin.users.no_global_roles")).toBeTruthy()
    expect(screen.queryByTestId("global-role-grant")).toBeNull()
    expect(screen.getByText("admin.users.no_assignments")).toBeTruthy()
    expect(screen.getByText("admin.users.resend")).toBeTruthy()
  })

  it("試験の利用者: 行ごとに理由を入れて付与を取り消す", () => {
    wrap(
      <StudyMembersIndex
        study={{ id: 3, oid: "EX-001" }}
        pending={[]}
        members={[
          { id: 11, login: "crc@example.org", name: "CRC", status: "有効", role: "CRC", site: "11 架空病院", resend_url: null,
            revoke_url: "/studies/3/members/11/revoke" },
        ]}
        site_limited={false}
        roles={options("CRC")}
        sites={options("11 架空病院")}
        locales={options("日本語")}
        verification_methods={options("職員名簿・人事情報")}
        urls={{ create: "/studies/3/members" }}
      />,
    )
    const row = within(screen.getByTestId("members")).getByText("crc@example.org").closest("tr") as HTMLElement
    const form = within(row).getByText("members.revoke").closest("form") as HTMLFormElement
    fireEvent.change(within(form).getByRole("textbox"), { target: { value: "異動" } })
    fireEvent.submit(form)
    expect(formPost).toHaveBeenLastCalledWith("/studies/3/members/11/revoke", { reason: "異動" })
    expect(screen.queryByText("members.site_limited")).toBeNull()
  })

  it("試験の利用者: 施設に限った利用者の管理（PI）では、表示と操作がその施設に限られることを見出しの下に書く", () => {
    wrap(
      <StudyMembersIndex
        study={{ id: 3, oid: "EX-001" }}
        members={[]}
        pending={[]}
        site_limited
        roles={options("CRC", "PI", "SUBI")}
        sites={options("11 架空病院")}
        locales={options("日本語")}
        verification_methods={options("職員名簿・人事情報")}
        urls={{ create: "/studies/3/members" }}
      />,
    )
    expect(screen.getByText("members.site_limited")).toBeTruthy()
  })

  it("試験の利用者: 本人確認待ちは行があるときだけ一覧の上に出し、本人確認の方法を選ぶまで招待できない。直した氏名と方法を送り、取り消しは理由", () => {
    const pendingRow = {
      id: 5, label: "INV-5", email: "New.CRC@example.org", name_ja: "架空 新しい CRC", role: "CRC（CRC）", site: "01 架空病院",
      reason: "施設の担当者の登録（MCP）", created: "DM（MCP） 2026-12-19 10:00", change_request: null,
      invite_url: "/studies/3/members/pending/5/invite", cancel_url: "/studies/3/members/pending/5/cancel",
    }
    const props = {
      study: { id: 3, oid: "EX-001" }, members: [], site_limited: false, roles: options("CRC"), sites: options("01 架空病院"),
      locales: [{ value: "ja", label: "日本語" }, { value: "en", label: "English" }],
      verification_methods: [{ value: "staff_directory", label: "職員名簿・人事情報" }], urls: { create: "/studies/3/members" },
    }
    const { unmount } = wrap(<StudyMembersIndex {...props} pending={[]} />)
    expect(screen.queryByTestId("pending-invitations")).toBeNull()
    unmount()

    wrap(<StudyMembersIndex {...props} pending={[pendingRow]} />)
    const card = screen.getByTestId("pending-invitations")
    const row = within(card).getByTestId("pending-5")
    expect(within(row).getByText("New.CRC@example.org")).toBeTruthy()
    expect(within(row).getByText(/INV-5/)).toBeTruthy()

    const cancel = within(row).getByText("members.pending.cancel").closest("form") as HTMLFormElement
    fireEvent.change(within(cancel).getByRole("textbox"), { target: { value: "別の担当者に替えた" } })
    fireEvent.submit(cancel)
    expect(formPost).toHaveBeenLastCalledWith("/studies/3/members/pending/5/cancel", { reason: "別の担当者に替えた" })

    fireEvent.click(within(row).getByText("members.pending.invite"))
    const submit = screen.getByTestId("pending-invite-submit") as HTMLButtonElement
    expect(submit.disabled).toBe(true) // 本人確認の方法がまだ
    const name = screen.getByDisplayValue("架空 新しい CRC")
    fireEvent.change(name, { target: { value: "架空 直した CRC" } })
    fireEvent.click(screen.getByTestId("pending-verification-method"))
    fireEvent.click(screen.getByRole("option", { name: "職員名簿・人事情報" }))
    expect(submit.disabled).toBe(false)
    fireEvent.click(submit)
    expect(formPost).toHaveBeenLastCalledWith("/studies/3/members/pending/5/invite", {
      name_ja: "架空 直した CRC", name_en: "", locale: "ja", verification_method: "staff_directory", verification_note: "",
    })
  })

  it("招待の欄: 管理者権限はチェックボックスでいっぺんに選び、施設の欄を出さず、理由を必須にしてロールの一覧だけを送る。試験の招待はロール 1 つと施設", () => {
    const { unmount } = wrap(
      <InviteForm url="/admin/users" title="全体" intro="" roles={options("USER_ADMIN", "STUDY_ADMIN", "LIBRARY_MGR", "AUDIT_GLOBAL")}
                  locales={options("日本語")} verificationMethods={options("職員名簿")} reasonRequired multipleRoles />,
    )
    expect(screen.queryByText("members.site")).toBeNull()
    expect(screen.queryByText("members.role")).toBeNull()
    expect((screen.getByLabelText(/members\.reason/) as HTMLInputElement).required).toBe(true)
    const submit = screen.getByText("members.invite_submit").closest("button") as HTMLButtonElement
    expect(submit.disabled).toBe(false) // 選ばずに招待だけもできる
    for (const label of ["USER_ADMIN", "STUDY_ADMIN", "LIBRARY_MGR", "AUDIT_GLOBAL"]) fireEvent.click(screen.getByLabelText(label))
    fireEvent.submit(submit.closest("form") as HTMLFormElement)
    expect(formPost.mock.lastCall?.[0]).toBe("/admin/users")
    expect(formPost.mock.lastCall?.[1]).toMatchObject({ role_ids: ["1", "2", "3", "4"] })
    expect(formPost.mock.lastCall?.[1]).not.toHaveProperty("site_id")
    expect(formPost.mock.lastCall?.[1]).not.toHaveProperty("role_id")
    unmount()

    wrap(
      <InviteForm url="/studies/3/members" title="試験" intro="" roles={options("CRC")} sites={options("11 架空病院")}
                  locales={options("日本語")} verificationMethods={options("職員名簿")} />,
    )
    expect(screen.getByText("members.site")).toBeTruthy()
    expect((screen.getByLabelText(/members\.reason/) as HTMLInputElement).required).toBe(false)
    fireEvent.submit(screen.getByText("members.invite_submit").closest("form") as HTMLFormElement)
    expect(formPost.mock.lastCall?.[1]).toMatchObject({ role_id: "1", site_id: "" })
    expect(formPost.mock.lastCall?.[1]).not.toHaveProperty("role_ids")
  })

  it("試験の招待（施設を限った利用者の管理。標準では PI）: （全施設）を出さず、施設が 1 つなら初めから入り、2 つ以上なら空から選ぶ", () => {
    const invite = (...sites: string[]) => (
      <InviteForm url="/studies/3/members" title="試験" intro="" roles={options("CRC")} sites={options(...sites)} siteLimited
                  locales={options("日本語")} verificationMethods={options("職員名簿")} />
    )
    const site = () => screen.getByRole("combobox", { name: /members\.site/ }) as HTMLInputElement
    const submit = () => fireEvent.submit(screen.getByText("members.invite_submit").closest("form") as HTMLFormElement)
    const { unmount } = wrap(invite("11 架空病院"))
    expect(site().value).toBe("11 架空病院")
    submit()
    expect(formPost.mock.lastCall?.[1]).toMatchObject({ role_id: "1", site_id: "1" })
    unmount()

    wrap(invite("11 架空病院", "12 架空医院"))
    expect(site().value).toBe("")
    fireEvent.click(site())
    expect(screen.queryByText("members.all_sites")).toBeNull()
    fireEvent.click(screen.getByText("12 架空医院"))
    submit()
    expect(formPost.mock.lastCall?.[1]).toMatchObject({ site_id: "2" })
  })
})

describe("利用者情報の変更（DS-02 3.1。2026-12-19）", () => {
  beforeEach(() => formPost.mockReset())

  it("管理者: 氏名だけ（メールの大文字・小文字だけの違いも）なら確かめの窓を出さずに理由と送る", () => {
    wrap(<AdminUsersShow {...showProps()} />)
    const form = screen.getByTestId("profile-form") as HTMLFormElement
    fireEvent.change(within(form).getByDisplayValue("佐藤 花子"), { target: { value: "鈴木 花子" } })
    fireEvent.change(within(form).getByDisplayValue("Hanako@example.org"), { target: { value: "hanako@EXAMPLE.org" } })
    fireEvent.change(within(form).getByRole("textbox", { name: "members.reason" }), { target: { value: "改姓" } })
    fireEvent.submit(form)
    expect(screen.queryByTestId("profile-confirm")).toBeNull()
    expect(formPost).toHaveBeenLastCalledWith("/admin/users/3/profile", {
      name_ja: "鈴木 花子", name_en: "", email: "hanako@EXAMPLE.org", reason: "改姓",
    })
  })

  it("管理者: メールアドレスを変えるときは、ログイン ID が変わることを確かめの窓で示してから送る", () => {
    wrap(<AdminUsersShow {...showProps()} />)
    const form = screen.getByTestId("profile-form") as HTMLFormElement
    fireEvent.change(within(form).getByDisplayValue("Hanako@example.org"), { target: { value: " Hanako.Sato@example.org " } })
    fireEvent.change(within(form).getByRole("textbox", { name: "members.reason" }), { target: { value: "所属の変更" } })
    fireEvent.submit(form)
    expect(formPost).not.toHaveBeenCalled()
    fireEvent.click(screen.getByTestId("profile-confirm"))
    expect(formPost).toHaveBeenLastCalledWith("/admin/users/3/profile", {
      name_ja: "佐藤 花子", name_en: "", email: " Hanako.Sato@example.org ", reason: "所属の変更",
    })
  })

  it("管理者: 自分のアカウントには欄を出さず、前のログイン ID を並べる", () => {
    wrap(
      <AdminUsersShow
        {...showProps({
          profile: { name_ja: "佐藤 花子", name_en: "", email: "hanako@example.org", login: "hanako@example.org", url: null },
          previous_logins: [{ login: "hanako.old@example.org", replaced_at: "2026-12-19 10:00" }],
        })}
      />,
    )
    expect(screen.queryByTestId("profile-form")).toBeNull()
    expect(screen.getByText("admin.users.profile.self")).toBeTruthy()
    expect(within(screen.getByTestId("previous-logins")).getByText("admin.users.previous_login")).toBeTruthy()
  })

  it("本人: アカウントの画面で氏名だけを変える（変えるまで押せない）", () => {
    wrap(<AccountsShow {...accountProps()} />)
    const form = screen.getByTestId("account-name-form") as HTMLFormElement
    const save = within(form).getByRole("button", { name: "account.name_save" }) as HTMLButtonElement
    expect(save.disabled).toBe(true)
    expect(within(form).queryByDisplayValue("hanako@example.org")).toBeNull() // メールの欄はない
    fireEvent.change(within(form).getByDisplayValue("Hanako Sato"), { target: { value: "Hanako Suzuki" } })
    expect(save.disabled).toBe(false)
    fireEvent.submit(form)
    expect(formPost).toHaveBeenLastCalledWith("/account/name", { name_ja: "佐藤 花子", name_en: "Hanako Suzuki" })
  })

  it("本人: アカウントの画面で表示の設定（言語・タイムゾーン）を変える。タイムゾーンは検索できる一覧で、変えるまで押せない", () => {
    wrap(<AccountsShow {...accountProps()} />)
    expect(screen.getByRole("row", { name: /account.locale/ }).textContent).toContain("日本語")
    expect(screen.getByRole("row", { name: /account.time_zone/ }).textContent).toContain("Asia/Tokyo（UTC+09:00）")
    const form = screen.getByTestId("account-display-form") as HTMLFormElement
    const save = within(form).getByRole("button", { name: "account.display_save" }) as HTMLButtonElement
    expect(save.disabled).toBe(true)
    act(() => fireEvent.click(screen.getByTestId("account-locale")))
    act(() => fireEvent.click(screen.getByRole("option", { name: "English" })))
    expect(save.disabled).toBe(false)
    const tz = screen.getByTestId("account-time-zone")
    act(() => tz.focus()) // Mantine は入力の欄にフォーカスがない変更を外からの書き込みとして扱う
    act(() => fireEvent.change(tz, { target: { value: "new_york" } })) // 検索（大文字・小文字を問わない）
    expect(screen.queryByRole("option", { name: "Asia/Tokyo（UTC+09:00）" })).toBeNull()
    act(() => fireEvent.click(screen.getByRole("option", { name: "America/New_York（UTC-05:00）" })))
    fireEvent.submit(form)
    expect(formPost).toHaveBeenLastCalledWith("/account/display", { locale: "en", time_zone: "America/New_York" })
  })
})

function accountProps() {
  return {
    account: {
      login: "hanako@example.org", email: "hanako@example.org", name_ja: "佐藤 花子", name_en: "Hanako Sato",
      password_expires_at: "", recovery_remaining: 10, recovery_low: false,
      locale: "ja", time_zone: "Asia/Tokyo", locale_label: "日本語", time_zone_label: "Asia/Tokyo（UTC+09:00）",
    },
    display: {
      locales: [{ value: "ja", label: "日本語" }, { value: "en", label: "English" }],
      time_zones: [
        { value: "America/New_York", label: "America/New_York（UTC-05:00）" },
        { value: "Asia/Tokyo", label: "Asia/Tokyo（UTC+09:00）" },
        { value: "UTC", label: "UTC（UTC+00:00）" },
      ],
    },
    urls: {
      password: "/password/edit", recovery_codes: "/account/recovery_codes/new", connections: "/connections", name: "/account/name",
      display: "/account/display",
    },
  }
}
