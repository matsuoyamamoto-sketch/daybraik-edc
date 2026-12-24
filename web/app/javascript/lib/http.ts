// 画面からの JSON の要求（フォームの表示条件・自動計算の再評価、セッションの延長、クエリの文面の確かめ）。
// サーバに届いたら edc:server-contact を出す（無操作の時計を戻す）
export const SERVER_CONTACT_EVENT = "edc:server-contact"

function cookie(name: string): string | null {
  const hit = document.cookie.split("; ").find((c) => c.startsWith(`${name}=`))
  return hit ? decodeURIComponent(hit.slice(name.length + 1)) : null
}

// CSRF のトークン。inertia_rails が応答のたびに書き直す Cookie（XSRF-TOKEN）を先に使う。<meta name="csrf-token"> は
// 最初にページを読んだときの値のままで、画面からログインした後（セッションを作り直してトークンが変わる）は古くなるため、Cookie がないときだけ使う
export function csrfToken(): string {
  return cookie("XSRF-TOKEN") ?? document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content ?? ""
}

export class HttpError extends Error {
  status: number
  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

export async function postJson<T>(url: string, body: unknown, init?: { signal?: AbortSignal }): Promise<T> {
  const response = await fetch(url, {
    method: "POST",
    credentials: "same-origin",
    headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrfToken() },
    body: JSON.stringify(body ?? {}),
    signal: init?.signal,
  })
  if (response.ok || response.status === 422) window.dispatchEvent(new Event(SERVER_CONTACT_EVENT))
  if (!response.ok) throw new HttpError(response.status, await response.text())
  return (response.status === 204 ? undefined : await response.json()) as T
}

// ファイルを含む要求（multipart/form-data。割付表の確認など）。応答は JSON
export async function postForm<T>(url: string, form: FormData): Promise<T> {
  const response = await fetch(url, {
    method: "POST",
    credentials: "same-origin",
    headers: { Accept: "application/json", "X-CSRF-Token": csrfToken() },
    body: form,
  })
  if (response.ok || response.status === 422) window.dispatchEvent(new Event(SERVER_CONTACT_EVENT))
  if (!response.ok) throw new HttpError(response.status, await response.text())
  return (await response.json()) as T
}
