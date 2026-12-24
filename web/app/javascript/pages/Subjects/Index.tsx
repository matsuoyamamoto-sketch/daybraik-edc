// 症例一覧（症例 × Visit。DS-05 9 章、URS-DAT-004）。行が症例、列が Visit。1 頁 50 例、施設・状態・症例番号で絞る
import { Link, router } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Pagination, Select, Stack, Table, Text, TextInput, Tooltip } from "@mantine/core"
import { IconAlertTriangle, IconFilter, IconUserPlus } from "@tabler/icons-react"
import { useLayoutEffect, useRef, useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import EmptyState from "@/components/EmptyState"
import { ScheduleBadge, SubjectStatusBadge, visitBadgeProps } from "@/components/StatusBadge"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import ScheduleText from "@/components/ScheduleText"
import type { ScheduleSlot, SubjectsIndexProps, VisitCell } from "@/types/data_capture"
import PageTitle from "@/components/PageTitle"

// size: 予定の印と 2 つ並ぶセルでは小さく（xs）する（2026-12-15 のユーザーの指示。行の高さをそろえるため）
function VisitBadge({ cell, size = "md" }: { cell: VisitCell | undefined; size?: "xs" | "md" }) {
  const t = useT()
  if (!cell) {
    return (
      <Text c="dimmed" size="sm" ta="center">
        {t("common.none")}
      </Text>
    )
  }
  // 入力するフォームのない Visit（割付の Visit。DS-05 9 章）は数がないので、そのことを出す
  const detail =
    Object.entries(cell.counts)
      .map(([status, n]) => `${t(`form_status.${status}`)} ${n}`)
      .join(" / ") || t("subjects.index.no_forms")
  return (
    <Tooltip label={detail} withArrow>
      <Badge {...visitBadgeProps(cell.status)} fullWidth size={size}>
        {t(`visit_status.${cell.status}`)}
        {cell.repeats > 1 ? ` ${t("subjects.index.repeats", { count: cell.repeats })}` : ""}
      </Badge>
    </Tooltip>
  )
}

// Visit の予定の印（DS-05 7.2。2026-12-15 のユーザーの選択「セルに印だけ」: 日付はマウスを載せたときに出す）。
// 開いていない Visit で印だけのとき（alone）は、状態のバッジと同じ高さにする（2026-12-15 のユーザーの指示）
function ScheduleMark({ slot, testId, alone }: { slot: ScheduleSlot; testId: string; alone: boolean }) {
  const t = useT()
  const label = (
    <>
      {slot.repeat_no > 1 && (
        <Text size="xs" fw={600}>
          {t("schedule.repeat", { n: slot.repeat_no })}
        </Text>
      )}
      <ScheduleText slot={slot} />
    </>
  )
  return (
    <Tooltip label={label} withArrow multiline maw={360}>
      {/* Tooltip は子に ref とマウスの出入りを付ける。ScheduleBadge はそれを受け取らないので div で包む */}
      <div>
        <ScheduleBadge status={slot.status} testId={testId} fullWidth size={alone ? "md" : "xs"} />
      </div>
    </Tooltip>
  )
}

export default function SubjectsIndex({ study, version, filters, statuses, sites, register_sites, events, grid }: SubjectsIndexProps) {
  const t = useT()
  const [site, setSite] = useState<string | null>(filters.site ? String(filters.site) : null)
  const [status, setStatus] = useState<string | null>(filters.status ?? null)
  const [q, setQ] = useState(filters.q ?? "")
  const [registerOpen, setRegisterOpen] = useState(false)
  const [registerSite, setRegisterSite] = useState<string | null>(register_sites.length === 1 ? String(register_sites[0].id) : null)
  const { sending: registering, post } = useSending()
  const path = `/studies/${study.id}/subjects`

  const visit = (page = 1) => {
    const params: Record<string, string | number> = {}
    if (site) params.site = site
    if (status) params.status = status
    if (q.trim() !== "") params.q = q.trim()
    if (page > 1) params.page = page
    router.get(path, params, { preserveState: true, preserveScroll: page > 1 })
  }
  // 絞り込みを解除して読み直す（絞り込みの欄の「解除」と、0 件の表示の「絞り込みを解除」。段階 24-4）
  const reset = () => {
    setSite(null)
    setStatus(null)
    setQ("")
    router.get(path, {}, { preserveState: true })
  }
  const narrowed = Boolean(filters.site || filters.status || filters.q)

  const register = () => {
    if (!registerSite) return
    post(path, { study_site_id: Number(registerSite) })
  }

  const siteOptions = sites.map((s) => ({ value: String(s.id), label: `${s.site_code} ${s.name}` }))
  const totalPages = grid ? Math.max(1, Math.ceil(grid.total / grid.per_page)) : 1
  // 表の高さを窓の下端までにする（表の中で縦にも横にもスクロールし、横のスクロールバーがいつも窓の中に見える。
  // 頁の切り替えがあればその分を残す。小さな窓でも 16rem は確保する）
  const gridRef = useRef<HTMLDivElement>(null)
  const [gridHeight, setGridHeight] = useState<number>()
  useLayoutEffect(() => {
    const fit = () => {
      const el = gridRef.current
      if (!el) return
      const top = el.getBoundingClientRect().top + window.scrollY
      setGridHeight(Math.max(256, Math.floor(window.innerHeight - top - (totalPages > 1 ? 72 : 24))))
    }
    fit()
    window.addEventListener("resize", fit)
    return () => window.removeEventListener("resize", fit)
  }, [totalPages, grid])

  return (
    <Stack gap="md">
      <Group justify="space-between" align="flex-end">
        <div>
          <PageTitle>{t("subjects.index.title", { oid: study.oid })}</PageTitle>
          {study.name && <Text c="dimmed">{study.name}</Text>}
        </div>
        <Group gap="xs">
          {version && (
            <Badge variant="light" color="cyan" size="lg">
              {t("subjects.index.version", { version })}
            </Badge>
          )}
          {version && register_sites.length > 0 && (
            <Button color="navy" leftSection={<IconUserPlus size={18} />} onClick={() => setRegisterOpen(true)}>
              {t("subjects.index.register")}
            </Button>
          )}
        </Group>
      </Group>

      {!version && (
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
          {t("subjects.index.no_version")}
        </Alert>
      )}

      <Card>
        <form
          onSubmit={(e) => {
            e.preventDefault()
            visit(1)
          }}
        >
          <Group align="flex-end" gap="sm">
            <Select
              label={t("subjects.index.filter_site")}
              data={siteOptions}
              value={site}
              onChange={setSite}
              clearable
              placeholder={t("common.all")}
              w={240}
            />
            <Select
              label={t("subjects.index.filter_status")}
              data={statuses}
              value={status}
              onChange={setStatus}
              clearable
              placeholder={t("common.all")}
              w={200}
            />
            <TextInput
              label={t("subjects.index.filter_q")}
              placeholder={t("subjects.index.filter_q_placeholder")}
              value={q}
              onChange={(e) => setQ(e.currentTarget.value)}
              w={200}
            />
            <Button type="submit" variant="light" leftSection={<IconFilter size={16} />}>
              {t("common.apply")}
            </Button>
            <Button
              variant="subtle"
              color="gray"
              onClick={reset}
            >
              {t("common.reset")}
            </Button>
          </Group>
        </form>
      </Card>

      {grid && (
        <Card p={0}>
          <Group justify="space-between" p="sm">
            <Text fw={600}>{t("subjects.index.total", { total: grid.total })}</Text>
            <Group gap={6}>
              <Text size="sm" c="dimmed">
                {t("subjects.index.legend")}
              </Text>
              {/* 割付待ち（入力するフォームのない割付の Visit）は、この頁にあるときだけ凡例に足す */}
              {(["complete", "partial", "empty", "query", "rand_wait"] as const)
                .filter((s) => s !== "rand_wait" || grid.subjects.some((row) => Object.values(row.visits).some((v) => v.status === s)))
                .map((s) => (
                  <Badge key={s} {...visitBadgeProps(s)} size="sm">
                    {t(`visit_status.${s}`)}
                  </Badge>
                ))}
            </Group>
          </Group>
          {/* 列は中身の幅より狭くしない（バッジの文字を切らない）。収まらなければ表の中で横にスクロールし、見出しの行と症例番号の列は
              止めておく（app.css の .edc-subject-grid）。スクロールバーは OS のもの（いつも見える）。高さはスクロールする外側の箱に付ける
              （maxHeight は内側の箱に付くため） */}
          <Table.ScrollContainer ref={gridRef} type="native" minWidth={600} mah={gridHeight ?? "70dvh"} data-testid="subject-grid-scroll">
            <Table striped highlightOnHover stickyHeader withTableBorder={false} verticalSpacing="xs" className="edc-subject-grid edc-sticky-first" data-testid="subject-grid">
              <Table.Thead>
                <Table.Tr>
                  <Table.Th>{t("subjects.index.subject_no")}</Table.Th>
                  <Table.Th>{t("subjects.index.site")}</Table.Th>
                  <Table.Th>{t("subjects.index.status")}</Table.Th>
                  {events.map((e) => (
                    <Table.Th key={e.oid} miw={96}>
                      {/* OID の下に Visit の名前を小さく 1 行（長ければ省き、全部はマウスを重ねたときに。段階 24-3。2026-12-21 のユーザーの選択） */}
                      <Tooltip label={e.name ?? e.oid} withArrow>
                        <div>
                          <div>{e.oid}</div>
                          {e.name && (
                            <Text size="xs" c="dimmed" fw={400} truncate="end" maw={160} mx="auto" data-testid={`grid-event-name-${e.oid}`}>
                              {e.name}
                            </Text>
                          )}
                        </div>
                      </Tooltip>
                    </Table.Th>
                  ))}
                  <Table.Th>{t("subjects.index.queries")}</Table.Th>
                  {grid.signatures && <Table.Th>{t("signatures.card.title")}</Table.Th>}
                </Table.Tr>
              </Table.Thead>
              <Table.Tbody>
                {grid.subjects.length === 0 && (
                  <Table.Tr>
                    <Table.Td colSpan={events.length + (grid.signatures ? 5 : 4)}>
                      <EmptyState
                        testId="subjects-empty"
                        action={
                          narrowed && (
                            <Button variant="default" size="xs" onClick={reset} data-testid="subjects-clear-filters">
                              {t("subjects.index.clear_filters")}
                            </Button>
                          )
                        }
                      >
                        {t("subjects.index.empty")}
                      </EmptyState>
                    </Table.Td>
                  </Table.Tr>
                )}
                {grid.subjects.map((s) => (
                  <Table.Tr key={s.id}>
                    <Table.Td>
                      <Group gap={6} wrap="nowrap" justify="center">
                        <Anchor component={Link} href={`${path}/${s.id}`} inherit className="edc-num">
                          {s.subject_no}
                        </Anchor>
                        {s.is_test && (
                          <Badge variant="light" color="gray" size="xs">
                            {t("common.test")}
                          </Badge>
                        )}
                        {s.withdrawn && (
                          <Badge variant="light" color="orange" size="xs">
                            {t("subjects.index.withdrawn")}
                          </Badge>
                        )}
                      </Group>
                    </Table.Td>
                    <Table.Td>
                      <Text size="sm">{s.site_code}</Text>
                      {s.registered_site_code && (
                        <Text size="xs" c="dimmed">
                          {t("subjects.index.registered_at", { site: s.registered_site_code })}
                        </Text>
                      )}
                    </Table.Td>
                    <Table.Td>
                      <SubjectStatusBadge status={s.status} fullWidth />
                    </Table.Td>
                    {events.map((e) => (
                      <Table.Td key={e.oid} className="edc-grid-cell">
                        {/* バッジが 1 つでも 2 つ（状態と予定の印）でも行の高さを同じにする: 2 つのときはどちらも小さく（xs）、
                            セルの高さは小さいバッジ 2 つ分にそろえ、1 つのときは真ん中に置く（2026-12-15 のユーザーの指示） */}
                        <Stack gap={2} justify="center" mih="calc(2rem + 2px)" className="edc-grid-badges">
                          {(s.visits[e.oid] || !s.schedule[e.oid]) && (
                            <VisitBadge cell={s.visits[e.oid]} size={s.visits[e.oid] && s.schedule[e.oid] ? "xs" : "md"} />
                          )}
                          {s.schedule[e.oid] && <ScheduleMark slot={s.schedule[e.oid]} testId={`schedule-${s.subject_no}-${e.oid}`} alone={!s.visits[e.oid]} />}
                        </Stack>
                      </Table.Td>
                    ))}
                    <Table.Td>
                      {s.open_queries > 0 ? (
                        <Badge variant="light" color="red">
                          {s.open_queries}
                        </Badge>
                      ) : (
                        <Text c="dimmed" size="sm">
                          {t("common.none")}
                        </Text>
                      )}
                    </Table.Td>
                    {grid.signatures && (
                      <Table.Td>
                        {s.signature && (
                          <Badge variant="light" size="sm" color={s.signature === "signed" ? "indigo" : s.signature === "invalidated" ? "orange" : "gray"} data-testid={`grid-signature-${s.subject_no}`}>
                            {t(`signatures.statuses.${s.signature}`)}
                          </Badge>
                        )}
                      </Table.Td>
                    )}
                  </Table.Tr>
                ))}
              </Table.Tbody>
            </Table>
          </Table.ScrollContainer>
          {totalPages > 1 && (
            <Group justify="center" p="sm">
              <Pagination total={totalPages} value={grid.page} onChange={visit} />
            </Group>
          )}
        </Card>
      )}

      <ConfirmModal
        opened={registerOpen}
        onClose={() => setRegisterOpen(false)}
        title={t("subjects.index.register_title")}
        okLabel={t("subjects.index.register_submit")}
        okColor="navy"
        loading={registering}
        disabled={!registerSite}
        onOk={register}
      >
        <Select
          label={t("subjects.index.register_site")}
          data={register_sites.map((s) => ({ value: String(s.id), label: `${s.site_code} ${s.name}` }))}
          value={registerSite}
          onChange={setRegisterSite}
          required
          data-testid="register-site"
        />
        <Text size="sm" c="dimmed">
          {t("subjects.index.register_hint")}
        </Text>
      </ConfirmModal>
    </Stack>
  )
}
