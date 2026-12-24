// 版の詳細の「AI の変更とレビュー」（DS-03 8.3・11 章）。2026-12-12 のユーザーの選択で、クエリの AI 下書きの画面と同じ形にした:
// 状態で絞った AI の要素の一覧（既定は未レビュー）で行を選ぶと、右にパネル（「前」と今の表、レビュー済みにする・差し戻す）が開く。
// 一覧の上に「未レビューをまとめてレビュー済みにする」。前の改訂で差し戻した要素は「差し戻し」に出る。人が作った要素は件数と、開くと一覧。
// 未レビューの要素が残る改訂は UAT に展開できない（決定 14）
import {
  Accordion,
  Alert,
  Anchor,
  Badge,
  Button,
  Card,
  Code,
  Drawer,
  Group,
  Select,
  Stack,
  Table,
  Text,
  Textarea,
  Title,
} from "@mantine/core"
import { useState } from "react"
import ConfirmModal from "@/components/ConfirmModal"
import EmptyState from "@/components/EmptyState"
import ReviewPanel, { OP_COLOR, STATE_COLOR } from "@/components/spec/ReviewPanel"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { ElementList, ElementRow, ReviewState, SpecReview } from "@/types/spec_view"
import { SIDE_PANEL_STYLES } from "@/layout/shell"

type Filter = ReviewState | "all"
const FILTERS: Filter[] = ["unreviewed", "rejected", "approved", "all"]

function NameCell({ row }: { row: ElementRow }) {
  return (
    <Table.Td>
      <Text size="sm" fw={500}>
        {row.name}
      </Text>
      <Text size="xs" c="dimmed">
        {row.kind} <Code fz="xs">{row.key}</Code>
      </Text>
    </Table.Td>
  )
}

function ChangeCell({ row }: { row: ElementRow }) {
  return (
    <Table.Td>
      <Group gap={6} wrap="nowrap">
        <Badge size="sm" variant="light" color={OP_COLOR[row.op]}>
          {row.op_label}
        </Badge>
        <Text size="sm">{row.changed}</Text>
      </Group>
    </Table.Td>
  )
}

// 開く行: 指定した要素（今の版の要素を先に、なければ差し戻しの記録）
function findRow(list: ElementList, key: string | null) {
  if (!key) return null
  const i = list.rows.findIndex((r) => r.key === key && !r.history)
  if (i >= 0) return i
  const h = list.rows.findIndex((r) => r.key === key)
  return h >= 0 ? h : null
}

function ApproveAll({ review, count }: { review: SpecReview; count: number }) {
  const t = useT()
  const [opened, setOpened] = useState(false)
  const [comment, setComment] = useState("")
  const { sending, post } = useSending()
  const submit = () =>
    post(
      review.urls.approve,
      { all: "1", comment },
      { preserveScroll: true, preserveState: false },
    )
  return (
    <>
      <Button variant="light" color="teal" onClick={() => setOpened(true)} data-testid="ai-approve-all">
        {t("study_build.review.approve_all", { count })}
      </Button>
      <ConfirmModal
        opened={opened}
        onClose={() => setOpened(false)}
        title={t("study_build.review.approve_all", { count })}
        centered={false}
        size="lg"
        stackProps={{ gap: "sm" }}
        cancelLabel={t("study_build.review.cancel")}
        okLabel={t("study_build.review.approve")}
        okColor="teal"
        loading={sending}
        onOk={submit}
        okTestId="ai-approve-all-confirm"
      >
        <Text size="sm">{t("study_build.review.approve_all_body", { count })}</Text>
        <Textarea
          label={t("study_build.review.comment")}
          value={comment}
          onChange={(e) => setComment(e.currentTarget.value)}
          autosize
          minRows={2}
          maxLength={1000}
        />
      </ConfirmModal>
    </>
  )
}

export default function SpecAiChanges({
  list,
  review,
  openElement,
  nextLabel,
}: {
  list: ElementList
  review: SpecReview | null
  openElement: string | null
  nextLabel: string
}) {
  const t = useT()
  const [target, setTarget] = useState<number | null>(() => findRow(list, openElement))
  const [filter, setFilter] = useState<Filter>(() => {
    const open = target === null ? null : list.rows[target]
    if (open) return open.state === "unreviewed" ? "unreviewed" : "all"
    return list.counts.unreviewed > 0 ? "unreviewed" : "all"
  })
  const current = list.rows.filter((r) => !r.history).length
  const shown = list.rows.map((r, i) => ({ r, i })).filter(({ r }) => filter === "all" || r.state === filter)
  const row = target === null ? null : list.rows[target]
  const next = list.rows.findIndex((r, i) => i !== target && r.state === "unreviewed" && !r.history)
  const canReview = !!review?.latest && review.can_review
  return (
    <Stack gap="md">
      <Stack gap={4} maw={860}>
        <Title order={3} size="h4">
          {t("study_build.ai_changes.title")}
        </Title>
        <Text size="sm" c="dimmed">
          {t("study_build.ai_changes.hint")}
        </Text>
        <Text size="sm" data-testid="ai-changes-count">
          {list.rows.length === 0
            ? t("study_build.ai_changes.none")
            : t("study_build.ai_changes.count", { count: current, unreviewed: list.counts.unreviewed, rejected: list.counts.rejected })}
        </Text>
      </Stack>
      {review && !review.latest && review.latest_url && (
        <Alert color="blue" variant="light" data-testid="not-latest">
          <Group justify="space-between" gap="sm">
            <Text size="sm">{t("study_build.review.not_latest_notice", { label: review.latest_label ?? "" })}</Text>
            <Anchor href={review.latest_url} size="sm">
              {t("study_build.review.open_latest", { label: review.latest_label ?? "" })}
            </Anchor>
          </Group>
        </Alert>
      )}
      {review?.latest && !review.can_review && list.counts.unreviewed > 0 && (
        <Text size="sm" c="dimmed" data-testid="readonly-review">
          {t("study_build.review.readonly")}
        </Text>
      )}
      {list.rows.length > 0 && (
        <>
          <Card withBorder>
            <Group justify="space-between" align="flex-end">
              <Select
                label={t("study_build.ai_changes.filter")}
                data={FILTERS.map((f) => ({ value: f, label: t(`study_build.ai_changes.filters.${f}`) }))}
                value={filter}
                onChange={(v) => v && setFilter(v as Filter)}
                allowDeselect={false}
                w={240}
                data-testid="ai-filter"
              />
              {canReview && review && list.counts.unreviewed > 0 && <ApproveAll review={review} count={list.counts.unreviewed} />}
            </Group>
          </Card>
          <Card withBorder padding={0}>
            {shown.length === 0 ? (
              <EmptyState>
                {t("study_build.ai_changes.empty")}
              </EmptyState>
            ) : (
              <Table.ScrollContainer minWidth={860}>
                <Table highlightOnHover verticalSpacing="xs" layout="fixed" data-testid="ai-rows">
                  <Table.Thead>
                    <Table.Tr>
                      <Table.Th>{t("study_build.ai_changes.element")}</Table.Th>
                      <Table.Th w={200}>{t("study_build.ai_changes.place")}</Table.Th>
                      <Table.Th w={300}>{t("study_build.ai_changes.change")}</Table.Th>
                      <Table.Th w={130}>{t("study_build.ai_changes.review_state")}</Table.Th>
                    </Table.Tr>
                  </Table.Thead>
                  <Table.Tbody>
                    {shown.map(({ r, i }) => (
                      <Table.Tr
                        key={i}
                        onClick={() => setTarget(i)}
                        style={{ cursor: "pointer" }}
                        bg={target === i ? "var(--mantine-color-violet-0)" : undefined}
                        data-testid={r.history ? `ai-history-${r.key}` : `ai-row-${r.key}`}
                      >
                        <NameCell row={r} />
                        <Table.Td>
                          <Text size="sm">{r.group}</Text>
                        </Table.Td>
                        <ChangeCell row={r} />
                        <Table.Td>
                          <Badge size="sm" variant="light" color={STATE_COLOR[r.state]}>
                            {r.state_label}
                          </Badge>
                        </Table.Td>
                      </Table.Tr>
                    ))}
                  </Table.Tbody>
                </Table>
              </Table.ScrollContainer>
            )}
          </Card>
        </>
      )}
      {list.human.length > 0 && (
        <Accordion variant="contained">
          <Accordion.Item value="human">
            <Accordion.Control data-testid="human-elements">
              {t("study_build.ai_changes.human", { count: list.human.length })}
            </Accordion.Control>
            <Accordion.Panel>
              <Table.ScrollContainer minWidth={760}>
                <Table verticalSpacing={4} layout="fixed">
                  <Table.Thead>
                    <Table.Tr>
                      <Table.Th w={200}>{t("study_build.ai_changes.place")}</Table.Th>
                      <Table.Th>{t("study_build.ai_changes.element")}</Table.Th>
                      <Table.Th w={300}>{t("study_build.ai_changes.change")}</Table.Th>
                    </Table.Tr>
                  </Table.Thead>
                  <Table.Tbody>
                    {list.human.map((r) => (
                      <Table.Tr key={r.key}>
                        <Table.Td>
                          <Text size="sm">{r.group}</Text>
                        </Table.Td>
                        <NameCell row={r} />
                        <ChangeCell row={r} />
                      </Table.Tr>
                    ))}
                  </Table.Tbody>
                </Table>
              </Table.ScrollContainer>
            </Accordion.Panel>
          </Accordion.Item>
        </Accordion>
      )}
      <Drawer
        opened={row !== null}
        onClose={() => setTarget(null)}
        position="right"
        size={640}
        withOverlay={false}
        lockScroll={false}
        trapFocus={false}
        closeOnClickOutside={false}
        title={row ? row.name : ""}
        styles={SIDE_PANEL_STYLES}
        shadow="xl"
      >
        {row && (
          <ReviewPanel
            key={target}
            row={row}
            review={review}
            nextLabel={nextLabel}
            onNext={
              next >= 0
                ? () => {
                    if (filter !== "all" && filter !== "unreviewed") setFilter("unreviewed")
                    setTarget(next)
                  }
                : null
            }
          />
        )}
      </Drawer>
    </Stack>
  )
}
