// 「さらに 100 件を読む」: 同じ URL・条件に続きの位置（cursor）を付けて JSON で読み、下に足す（DS-12 8.1 のキーセット方式）
import { useEffect, useState } from "react"

type Page<R> = { rows: R[]; next_cursor: number | null }

export default function useLoadMore<R>(url: string, filters: Record<string, string>, first: Page<R>) {
  const [rows, setRows] = useState(first.rows)
  const [cursor, setCursor] = useState(first.next_cursor)
  const [loading, setLoading] = useState(false)
  const [failed, setFailed] = useState(false)

  // 条件を変えて読み直したら初めから
  useEffect(() => {
    setRows(first.rows)
    setCursor(first.next_cursor)
    setFailed(false)
  }, [first])

  const more = () => {
    if (cursor === null || loading) return
    setLoading(true)
    setFailed(false)
    const query = new URLSearchParams({ ...filters, cursor: String(cursor) })
    fetch(`${url}?${query.toString()}`, { headers: { Accept: "application/json" }, credentials: "same-origin" })
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(String(r.status)))))
      .then((body: Page<R>) => {
        setRows((prev) => [...prev, ...body.rows])
        setCursor(body.next_cursor)
      })
      .catch(() => setFailed(true))
      .finally(() => setLoading(false))
  }

  return { rows, more, hasMore: cursor !== null, loading, failed }
}
