// 症例の詳細（DS-05 4 章、5 章、7 章）: 状態の変更、Visit を開く（終了後の確認）・閉じて戻す、フォームへのリンク、施設の移動の申請、
// 割付（割付の Visit のカードの中。DS-09 12 章）
import { Link, router, usePage } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Card, Group, Select, SimpleGrid, Stack, Table, Text, Textarea, Title } from "@mantine/core"
import { DateInput } from "@mantine/dates"
import { IconAlertTriangle, IconArrowBackUp, IconArrowLeft, IconCalendarPlus, IconTransfer } from "@tabler/icons-react"
import dayjs from "dayjs"
import { useEffect, useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import DateFlow, { type DateStep } from "@/components/DateFlow"
import Note from "@/components/Note"
import { FormStatusBadge, ScheduleBadge, SubjectStatusBadge } from "@/components/StatusBadge"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import ScheduleText from "@/components/ScheduleText"
import type {
  RandomizationInfo,
  ScheduleSlot,
  SubjectDates,
  SubjectEvent,
  SubjectInfo,
  SubjectShowProps,
  TransferInfo,
} from "@/types/data_capture"
import PageTitle from "@/components/PageTitle"
import RandomizationPanel from "@/components/randomization/RandomizationPanel"
import { LockBanner, LockMenuButton } from "@/components/review/LockControls"
import SignatureCard from "@/components/review/SignatureCard"

function Field({ label, value, note, testId }: { label: string; value: string | null | undefined; note?: string; testId?: string }) {
  return (
    <div data-testid={testId}>
      <Text size="xs" c="dimmed">
        {label}
      </Text>
      <Text className="edc-num">{value || "-"}</Text>
      {note && (
        <Text size="xs" c="dimmed">
          {note}
        </Text>
      )}
    </div>
  )
}

function StatusCard({ studyId, subject, dates }: { studyId: number; subject: SubjectInfo; dates: SubjectDates }) {
  const t = useT()
  const [to, setTo] = useState<string | null>(null)
  const [date, setDate] = useState<string | null>(null)
  const [withdrawn, setWithdrawn] = useState<string | null>(null)
  const [reason, setReason] = useState("")
  const { sending: busy, post } = useSending()
  const choices = subject.transitions.filter((s) => s !== "randomized" || subject.ended)
  const needsDate = !subject.ended && to !== null && ["enrolled", "completed", "discontinued", "screen_failed"].includes(to)
  const allowsWithdrawn = !subject.ended && (to === "discontinued" || to === "screen_failed")
  const dateLabel = to === "enrolled" ? t("subject.status.eligibility_date") : t("subject.status.end_date")
  const today = dayjs().format("YYYY-MM-DD") // 利用者の端末の今日（施設の今日は DB が確かめる）

  const submit = () => {
    post(
      `/studies/${studyId}/subjects/${subject.id}/status`,
      { lock_version: subject.lock_version, to, date: needsDate ? date : null, consent_withdrawn_on: allowsWithdrawn ? withdrawn : null, reason },
      { preserveScroll: true },
    )
  }

  return (
    <Card>
      <Title order={3} size="h4" mb="sm">
        {t("subject.status.title")}
      </Title>
      {choices.length === 0 ? (
        <Text c="dimmed" size="sm">
          {t("subject.status.none")}
        </Text>
      ) : (
        <Stack gap="sm">
          <Select
            label={t("subject.status.to")}
            data={choices.map((s) => ({ value: s, label: t(`statuses.${s}`) }))}
            value={to}
            onChange={setTo}
            data-testid="status-to"
          />
          {subject.ended && (
            <Text size="sm" c="dimmed">
              {t("subject.status.correction_hint")}
            </Text>
          )}
          {needsDate && (
            <DateInput label={dateLabel} value={date} onChange={setDate} valueFormat="YYYY-MM-DD" maxDate={today} clearable required />
          )}
          {allowsWithdrawn && (
            <DateInput
              label={t("subject.status.withdrawn_date")}
              value={withdrawn}
              onChange={setWithdrawn}
              valueFormat="YYYY-MM-DD"
              maxDate={today}
              clearable
            />
          )}
          <Textarea label={t("subject.status.reason")} value={reason} onChange={(e) => setReason(e.currentTarget.value)} autosize minRows={2} required />
          <Group justify="flex-end">
            <Button color="navy" onClick={submit} loading={busy} disabled={!to || reason.trim().length < 2 || (needsDate && !date)}>
              {t("subject.status.submit")}
            </Button>
          </Group>
        </Stack>
      )}
      {subject.status === "enrolled" && (
        <Text size="xs" c="dimmed" mt="sm">
          {t("subject.status.randomize_hint")}
        </Text>
      )}
      {dates.treatment_form && (
        <Text size="xs" c="dimmed" mt="sm" data-testid="status-treatment-hint">
          {t("subject.status.treatment_hint", { form: dates.treatment_form })}
        </Text>
      )}
      {dates.observation_form && (
        <Text size="xs" c="dimmed" mt="sm" data-testid="status-observation-hint">
          {t("subject.status.observation_hint", { form: dates.observation_form })}
        </Text>
      )}
    </Card>
  )
}

type RandomizationSlot = { rand: RandomizationInfo; subject: SubjectInfo; firstReauth: boolean; last: boolean }
type CloseTarget = { id: number; label: string }

// Visit の予定（DS-05 7.2）: 予定日・許容範囲と入力期限の 2 行の箇条書き（起点の日がなければ、何を入れると予定が出るか）。
// 予定（7 日前より前）と入力完了の回は印を出さない
// 「次の回（第 n 回）」と印を 1 行目に、予定日（許容範囲）と入力期限をその下に出す（横に並べると印の文字が切れるため。2026-12-15 のユーザーの指示）
function ScheduleLine({ slot, label }: { slot: ScheduleSlot; label?: string }) {
  const mark = slot.status !== "planned" && slot.status !== "done"
  return (
    <Stack gap={2} data-testid={`schedule-line-${slot.event_oid}-${slot.repeat_no}`}>
      {(label || mark) && (
        <Group gap={6} wrap="nowrap" data-testid={`schedule-head-${slot.event_oid}-${slot.repeat_no}`}>
          {label && (
            <Text size="xs" fw={600}>
              {label}
            </Text>
          )}
          {mark && <ScheduleBadge status={slot.status} testId={`schedule-${slot.event_oid}-${slot.repeat_no}`} />}
        </Group>
      )}
      <ScheduleText slot={slot} dimmed />
    </Stack>
  )
}

function EventCard({
  event,
  canEntry,
  onOpen,
  onClose,
  randomizations = [],
}: {
  event: SubjectEvent
  canEntry: boolean
  onOpen: (oid: string) => void
  onClose: (target: CloseTarget) => void
  // この Visit で割り付ける段の欄（同じ症例の再割付では段ごと。DS-09 決定 23）
  randomizations?: RandomizationSlot[]
}) {
  const t = useT()
  const repeating = event.repeating || event.type === "unscheduled"
  const name = event.name ?? event.oid
  const next = event.schedule.find((s) => !s.opened)
  const slotOf = (repeatNo: number) => event.schedule.find((s) => s.opened && s.repeat_no === repeatNo)
  // まだ開いていない Visit は破線の枠と薄い灰色の地にし、開いた Visit と強弱を付ける（段階 24-3）
  const unopened = event.instances.length === 0
  return (
    <Card
      data-testid={`event-${event.oid}`}
      data-unopened={unopened || undefined}
      shadow={unopened ? "none" : undefined}
      style={unopened ? { borderStyle: "dashed", borderColor: "var(--mantine-color-gray-4)", backgroundColor: "var(--mantine-color-gray-0)" } : undefined}
    >
      <Group justify="space-between" mb="xs">
        <Group gap="xs">
          <Text fw={700} c="navy.6">
            {event.name ?? event.oid}
          </Text>
          <Badge variant="light" color="gray" size="sm">
            {t(`event_types.${event.type}`)}
          </Badge>
          {event.retired && (
            <Badge variant="light" color="gray" size="sm">
              {t("subject.events.retired")}
            </Badge>
          )}
        </Group>
        {canEntry && event.can_open && (
          <Button size="xs" variant="light" leftSection={<IconCalendarPlus size={16} />} onClick={() => onOpen(event.oid)}>
            {event.instances.length === 0 ? t("subject.events.open") : t("subject.events.open_next")}
          </Button>
        )}
      </Group>
      {event.instances.length === 0 ? (
        <Stack gap={4}>
          <Text size="sm" c="dimmed">
            {t("subject.events.not_opened")}
          </Text>
          {next && <ScheduleLine slot={next} />}
        </Stack>
      ) : (
        <Stack gap="xs">
          {event.instances.map((ei) => (
            <div key={ei.id}>
              {(repeating || (canEntry && ei.can_close)) && (
                <Group justify="space-between" mb={4}>
                  <Group gap="xs">
                    {repeating && (
                      <Text size="sm" fw={600}>
                        {t("subject.events.repeat", { n: ei.repeat_no })}
                      </Text>
                    )}
                    {repeating && ei.after_end_confirmed && (
                      <Badge variant="light" color="orange" size="xs">
                        {t("subject.events.after_end_confirmed")}
                      </Badge>
                    )}
                  </Group>
                  {/* フォームを 1 つも作っていない最後の回だけ、開く前に戻せる（DS-05 7.1） */}
                  {canEntry && ei.can_close && (
                    <Button
                      size="compact-xs"
                      variant="subtle"
                      color="gray"
                      leftSection={<IconArrowBackUp size={14} />}
                      onClick={() => onClose({ id: ei.id, label: repeating ? t("subject.events.repeat_label", { name, n: ei.repeat_no }) : name })}
                      data-testid={`close-event-${event.oid}-${ei.repeat_no}`}
                    >
                      {t("subject.events.close")}
                    </Button>
                  )}
                </Group>
              )}
              {slotOf(ei.repeat_no) && <ScheduleLine slot={slotOf(ei.repeat_no) as ScheduleSlot} />}
              {/* 入力するフォームのない Visit（割付の Visit だけ書ける。DS-03 7.1・DS-05 9 章） */}
              {ei.forms.length === 0 && (
                <Text size="sm" c="dimmed" data-testid={`no-forms-${event.oid}-${ei.repeat_no}`}>
                  {t(randomizations.length > 0 ? "subject.events.no_forms_rand" : "subject.events.no_forms")}
                </Text>
              )}
              <Table withRowBorders={false} verticalSpacing={4}>
                <Table.Tbody>
                  {ei.forms.map((f) => (
                    <Table.Tr key={f.oid}>
                      <Table.Td w="60%">
                        <Anchor component={Link} href={f.href} size="sm">
                          {f.name}
                        </Anchor>
                      </Table.Td>
                      <Table.Td>
                        <Group gap={6} wrap="nowrap">
                          <FormStatusBadge status={f.status} size="xs" />
                          {/* 行ごとに入力完了にするフォーム（DS-05 決定 12）: 行の数（入力完了・入力中） */}
                          {f.row_counts && f.row_counts.complete + f.row_counts.in_progress > 0 && (
                            <Text size="xs" c="dimmed" className="edc-num" data-testid={`row-counts-${ei.id}-${f.oid}`}>
                              {t("subject.events.row_counts", f.row_counts)}
                            </Text>
                          )}
                        </Group>
                      </Table.Td>
                    </Table.Tr>
                  ))}
                </Table.Tbody>
              </Table>
            </div>
          ))}
          {next && <ScheduleLine slot={next} label={t("schedule.next", { n: next.repeat_no })} />}
        </Stack>
      )}
      {randomizations.map((r) => (
        <RandomizationPanel key={r.rand.stage} rand={r.rand} subject={r.subject} firstReauth={r.firstReauth} showError={r.last} />
      ))}
    </Card>
  )
}

// 施設の移動（転院など。DS-05 4.1）: 移動先と理由を入れ、確認の窓で今の施設・移動先・理由を確かめてから移す
// （申請・承認は通さない。site.manage を持つ人が 1 人で行う。2026-12-12 のユーザーの決定）
function TransferCard({ studyId, subject, transfer }: { studyId: number; subject: SubjectInfo; transfer: TransferInfo }) {
  const t = useT()
  const [to, setTo] = useState<string | null>(null)
  const [reason, setReason] = useState("")
  const [confirming, setConfirming] = useState(false)
  const { sending: busy, post } = useSending()
  const target = transfer.targets.find((s) => String(s.id) === to)
  const siteText = (s: { site_code: string; name: string }) => `${s.site_code} ${s.name}`
  const submit = () =>
    post(
      `/studies/${studyId}/subjects/${subject.id}/transfer`,
      { from_study_site_id: transfer.from.id, to_study_site_id: Number(to), reason },
      {
        preserveScroll: true,
        onFinish: () => setConfirming(false),
      },
    )
  return (
    <Card>
      <Title order={3} size="h4" mb="sm">
        {t("subject.transfer.title")}
      </Title>
      {transfer.targets.length === 0 ? (
        <Text size="sm" c="dimmed">
          {t("subject.transfer.none")}
        </Text>
      ) : (
        <Stack gap="sm">
          <Select
            label={t("subject.transfer.to")}
            data={transfer.targets.map((s) => ({ value: String(s.id), label: siteText(s) }))}
            value={to}
            onChange={setTo}
          />
          <Textarea label={t("subject.transfer.reason")} value={reason} onChange={(e) => setReason(e.currentTarget.value)} autosize minRows={2} />
          <Text size="xs" c="dimmed">
            {t("subject.transfer.hint")}
          </Text>
          <Group justify="flex-end">
            <Button
              variant="light"
              leftSection={<IconTransfer size={16} />}
              disabled={!to || reason.trim().length < 5}
              onClick={() => setConfirming(true)}
            >
              {t("subject.transfer.submit")}
            </Button>
          </Group>
        </Stack>
      )}
      <ConfirmModal
        opened={confirming && !!target}
        onClose={() => setConfirming(false)}
        title={t("subject.transfer.confirm_title")}
        stackProps={{ gap: "sm", "data-testid": "transfer-confirm" }}
        cancelLabel={t("subject.transfer.cancel")}
        okLabel={t("subject.transfer.confirm_ok")}
        okColor="orange"
        loading={busy}
        onOk={submit}
      >
        <Table withRowBorders={false} verticalSpacing={4}>
          <Table.Tbody>
            <Table.Tr>
              <Table.Th w={140}>{t("subject.transfer.subject")}</Table.Th>
              <Table.Td className="edc-num">{subject.subject_no}</Table.Td>
            </Table.Tr>
            <Table.Tr>
              <Table.Th>{t("subject.transfer.from")}</Table.Th>
              <Table.Td>{siteText(transfer.from)}</Table.Td>
            </Table.Tr>
            <Table.Tr>
              <Table.Th>{t("subject.transfer.to")}</Table.Th>
              <Table.Td>{target ? siteText(target) : "-"}</Table.Td>
            </Table.Tr>
            <Table.Tr>
              <Table.Th>{t("subject.transfer.reason_short")}</Table.Th>
              <Table.Td style={{ whiteSpace: "pre-wrap" }}>{reason.trim()}</Table.Td>
            </Table.Tr>
          </Table.Tbody>
        </Table>
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
          {t("subject.transfer.confirm_body")}
        </Alert>
      </ConfirmModal>
    </Card>
  )
}

export default function SubjectShow({ study, subject, dates, events, can, reauth, transfer, randomizations, review }: SubjectShowProps) {
  const t = useT()
  const { errors } = usePage().props
  const [pendingEvent, setPendingEvent] = useState<string | null>(null)
  const [confirmOpen, setConfirmOpen] = useState(false)
  const [closing, setClosing] = useState<CloseTarget | null>(null)
  const [closeBusy, setCloseBusy] = useState(false)

  // Visit を閉じて戻す（フォームのない Visit だけ。理由は求めない。DS-05 7.1）
  const closeEvent = (target: CloseTarget) => {
    setCloseBusy(true)
    router.delete(`/studies/${study.id}/subjects/${subject.id}/events/${target.id}`, {
      preserveScroll: true,
      onFinish: () => {
        setCloseBusy(false)
        setClosing(null)
      },
    })
  }

  const openEvent = (oid: string, confirm = false) => {
    setPendingEvent(oid)
    router.post(`/studies/${study.id}/subjects/${subject.id}/events`, { event_oid: oid, confirm_after_end: confirm }, { preserveScroll: true, preserveState: "errors" })
  }

  // 終了後の Visit: サーバが確認を求めたら（errors.confirm_after_end）、確認のモーダルを出す
  useEffect(() => {
    if (errors?.confirm_after_end && pendingEvent) setConfirmOpen(true)
  }, [errors, pendingEvent])

  // 割付の欄は段ごとにその割付の Visit のカードに出す。その Visit が一覧にない（使用終了など）ときは独立したカードにする
  const randSlots: RandomizationSlot[] = randomizations.map((rand, i) => ({ rand, subject, firstReauth: reauth.first, last: i === randomizations.length - 1 }))
  const randOutside = randSlots.filter((s) => !events.some((e) => e.oid === s.rand.trigger_event))
  // 症例の日付の流れ（同意 → 登録 → 適格性 → 割付 → 治療終了 → 観察終了）。同意は spec に同意取得日の項目があるとき、
  // 治療終了は治療終了のフォームがあるか日があるときだけ
  const step = (key: string, label: string, value: string | null | undefined, extra: Partial<DateStep> = {}): DateStep => ({
    key,
    label,
    value: value || "-",
    state: value ? "done" : "none",
    ...extra,
  })
  const dateSteps: DateStep[] = [
    ...(dates.consent
      ? [
          step("consent", t("subject.consent_date"), dates.consent.value, {
            value: dates.consent.value
              ? dates.consent.complete
                ? dates.consent.value
                : t("subject.dates.in_progress", { value: dates.consent.value })
              : t("subject.dates.not_entered"),
            state: dates.consent.value ? (dates.consent.complete ? "done" : "partial") : "none",
            note: t("subject.dates.from_form", { form: dates.consent.form }),
            testId: "subject-consent-date",
          }),
        ]
      : []),
    step("enrolled", t("subject.enrolled_on"), subject.enrolled_on),
    step("eligibility", t("subject.eligibility_confirmed_on"), subject.eligibility_confirmed_on),
    step("randomized", t("subject.randomized_on"), subject.randomized_on),
    ...(dates.treatment_form || subject.treatment_ended_on
      ? [
          step("treatment_ended", t("subject.treatment_ended_on"), subject.treatment_ended_on, {
            note: dates.treatment_form ? t("subject.dates.from_form", { form: dates.treatment_form }) : undefined,
            testId: "subject-treatment-ended-on",
          }),
        ]
      : []),
    step("ended", t("subject.ended_on"), subject.ended_on, {
      note: dates.observation_form ? t("subject.dates.from_form", { form: dates.observation_form }) : undefined,
      testId: "subject-ended-on",
    }),
  ]

  return (
    <Stack gap="md">
      <Anchor component={Link} href={`/studies/${study.id}/subjects`} size="sm">
        <Group gap={4}>
          <IconArrowLeft size={14} />
          {t("subject.back")}
        </Group>
      </Anchor>
      <Group justify="space-between">
        <Group gap="sm">
          <PageTitle className="edc-num">
            {t("subject.title", { subject_no: subject.subject_no })}
          </PageTitle>
          <SubjectStatusBadge status={subject.status} testId="subject-status" />
          {subject.is_test && (
            <Badge variant="light" color="gray">
              {t("common.test")}
            </Badge>
          )}
        </Group>
        <LockMenuButton menu={review.locks} />
      </Group>
      <LockBanner menu={review.locks} error={(errors as Record<string, string> | undefined)?.locks} />

      {errors?.base && !errors.confirm_after_end && (
        <Alert color="red" variant="light" icon={<IconAlertTriangle size={18} />} data-testid="subject-error">
          {errors.base}
        </Alert>
      )}
      {!can.entry && !review.locks.level && (
        <Note color="gray" testId="subject-read-only">
          {t("subject.read_only")}
        </Note>
      )}

      <Card>
        <Title order={3} size="h4" mb="sm">
          {t("subject.info")}
        </Title>
        {/* 施設と同意撤回日は流れの外。日付は左から右への流れ（段階 24-3。2026-12-21 のユーザーの選択） */}
        <SimpleGrid cols={{ base: 2, md: 4 }} mb="md">
          <Field label={t("subject.site")} value={`${subject.site.site_code} ${subject.site.name}`} />
          {subject.registered_site && (
            <Field label={t("subject.registered_site")} value={`${subject.registered_site.site_code} ${subject.registered_site.name}`} />
          )}
          <Field label={t("subject.consent_withdrawn_on")} value={subject.consent_withdrawn_on} testId="subject-consent-withdrawn-on" />
        </SimpleGrid>
        <DateFlow steps={dateSteps} label={t("subject.date_flow")} />
      </Card>

      {review.signature && <SignatureCard card={review.signature} signUrl={review.urls.sign} firstReauth={reauth.first} />}
      {review.signature_forms && review.signature_forms.forms.length > 0 && (
        <Card data-testid="signature-forms">
          <Title order={3} size="h4" mb="sm">
            {t("signatures.card.forms_title", { forms: review.signature_forms.form_oids.join(", ") })}
          </Title>
          <Table withRowBorders={false} verticalSpacing={4}>
            <Table.Tbody>
              {review.signature_forms.forms.map((f) => (
                <Table.Tr key={f.href}>
                  <Table.Td w="60%">
                    <Anchor component={Link} href={f.href} size="sm">
                      {f.label}
                    </Anchor>
                  </Table.Td>
                  <Table.Td>
                    <Badge variant="light" size="xs" color={f.status === "signed" ? "indigo" : f.status === "invalidated" ? "orange" : "gray"}>
                      {t(`signatures.statuses.${f.status}`)}
                    </Badge>
                  </Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Card>
      )}

      <Title order={3} size="h4">{t("subject.events.title")}</Title>
      <SimpleGrid cols={{ base: 1, md: 2, xl: 3 }}>
        {events.map((e) => (
          <EventCard
            key={e.oid}
            event={e}
            canEntry={can.entry}
            onOpen={(oid) => openEvent(oid)}
            onClose={setClosing}
            randomizations={randSlots.filter((s) => s.rand.trigger_event === e.oid)}
          />
        ))}
      </SimpleGrid>
      {randOutside.map((s) => (
        <Card key={s.rand.stage}>
          <RandomizationPanel rand={s.rand} subject={subject} firstReauth={reauth.first} showError={s.last} />
        </Card>
      ))}

      {/* 状態の変更と施設の移動は「管理の操作」の見出しの下に（段階 24-3） */}
      {(can.entry || can.transfer) && <Title order={3} size="h4">{t("subject.admin_title")}</Title>}
      <SimpleGrid cols={{ base: 1, md: 2 }}>
        {can.entry && <StatusCard key={`${subject.status}-${subject.lock_version}`} studyId={study.id} subject={subject} dates={dates} />}
        {can.transfer && <TransferCard studyId={study.id} subject={subject} transfer={transfer} />}
      </SimpleGrid>

      <ConfirmModal
        opened={confirmOpen}
        onClose={() => setConfirmOpen(false)}
        title={t("subject.events.confirm_title")}
        okLabel={t("subject.events.confirm_ok")}
        okColor="orange"
        onOk={() => {
          setConfirmOpen(false)
          if (pendingEvent) openEvent(pendingEvent, true)
        }}
      >
        <Alert color="orange" variant="light" icon={<IconAlertTriangle size={18} />}>
          {t("subject.events.confirm_body")}
        </Alert>
      </ConfirmModal>

      <ConfirmModal
        opened={closing !== null}
        onClose={() => setClosing(null)}
        title={t("subject.events.close_title")}
        okLabel={t("subject.events.close_ok")}
        okColor="navy"
        loading={closeBusy}
        onOk={() => closing && closeEvent(closing)}
        okTestId="close-event-ok"
      >
        <Text size="sm" data-testid="close-event-body">
          {t("subject.events.close_body", { name: closing?.label ?? "" })}
        </Text>
      </ConfirmModal>
    </Stack>
  )
}
