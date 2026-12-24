// AI 生成要素のレビューのパネル（DS-03 8.3。版の詳細の「AI の変更とレビュー」で行を選ぶと右に開く。クエリの AI 下書きのパネルと同じ形）:
// 読める名前と状態、「前」（前にレビューで承認した内容か、AI が変える前の内容）と今の属性ごとの表、決めた記録、
// 最新の改訂でレビューできる人には「レビュー済みにする」（コメントは任意）と「差し戻す」（理由 5 文字以上。要素を「前」の内容に戻した
// 新しい改訂を作る。決定 13）
import { Link } from "@inertiajs/react"
import { Alert, Anchor, Badge, Button, Code, Divider, Group, Paper, Stack, Text, Textarea } from "@mantine/core"
import { useState } from "react"
import AttrTable from "@/components/spec/AttrTable"
import { useSending } from "@/hooks/useSending"
import { useT } from "@/lib/i18n"
import type { ElementChangeOp, ReviewRow, ReviewState, SpecReview } from "@/types/spec_view"

const REJECT_MIN = 5
export const STATE_COLOR: Record<ReviewState, string> = { unreviewed: "orange", approved: "green", rejected: "gray" }
export const OP_COLOR: Record<ElementChangeOp, string> = { create: "gray", add: "teal", change: "blue", remove: "red" }

function ReviewContent({ row }: { row: ReviewRow }) {
  const t = useT()
  if (row.shape === "change") {
    return (
      <>
        <AttrTable rows={row.rows} beforeLabel={t("study_build.review.before")} afterLabel={t("study_build.review.after")} />
        <details>
          <summary>
            <Text span size="sm">
              {t("study_build.review.all_attrs")}
            </Text>
          </summary>
          <AttrTable rows={row.all} show="after" afterLabel={t("study_build.review.content")} />
        </details>
      </>
    )
  }
  if (row.rows.length === 0) return null
  return row.shape === "add" ? (
    <AttrTable rows={row.rows} show="after" afterLabel={t("study_build.review.content")} />
  ) : (
    <AttrTable rows={row.rows} show="before" beforeLabel={t("study_build.review.removed_content")} />
  )
}

function Decision({ row }: { row: ReviewRow }) {
  const t = useT()
  if (row.state === "unreviewed") return null
  return (
    <Paper withBorder p="sm" bg="gray.0" data-testid="review-decision">
      <Stack gap={4}>
        {row.decided && (
          <Text size="xs" c="dimmed">
            {t("study_build.review.decided_by")}: {row.decided}
          </Text>
        )}
        {row.comment && (
          <Text size="sm" style={{ whiteSpace: "pre-wrap" }}>
            {row.state === "rejected" ? `${t("study_build.review.reason")}: ` : ""}
            {row.comment}
          </Text>
        )}
        {row.reverted && <Text size="sm">{t("study_build.review.reverted", { label: row.reverted })}</Text>}
        {row.link && (
          <Anchor component={Link} href={row.link} size="sm">
            {t("study_build.review.open_rejected", { label: row.rejected_in ?? "" })}
          </Anchor>
        )}
      </Stack>
    </Paper>
  )
}

function Actions({ row, review, nextLabel }: { row: ReviewRow; review: SpecReview; nextLabel: string }) {
  const t = useT()
  const [comment, setComment] = useState("")
  const [reason, setReason] = useState("")
  const { sending, post: send } = useSending()
  // 画面の状態は作り直す（Inertia 3 の post は既定で残すため。移った先の改訂・開く要素・絞り込みを、新しい props と URL から決め直す）
  const post = (url: string, data: Record<string, string | string[]>) =>
    send(url, data, {
      preserveScroll: true,
      preserveState: false,
    })
  return (
    <Stack gap="xs">
      <Textarea
        label={t("study_build.review.comment")}
        value={comment}
        onChange={(e) => setComment(e.currentTarget.value)}
        autosize
        minRows={2}
        maxLength={1000}
        data-testid="review-comment"
      />
      <Group justify="flex-end">
        <Button
          color="teal"
          loading={sending}
          onClick={() => post(review.urls.approve, { keys: [row.key], comment })}
          data-testid="review-approve"
        >
          {t("study_build.review.approve")}
        </Button>
      </Group>
      <Divider my="xs" />
      <Textarea
        label={t("study_build.review.reject_reason")}
        description={
          t("study_build.review.reject_hint", { next: nextLabel }) +
          (row.key.startsWith("form:") ? ` ${t("study_build.review.reject_form_hint")}` : "")
        }
        value={reason}
        onChange={(e) => setReason(e.currentTarget.value)}
        autosize
        minRows={2}
        maxLength={1000}
        data-testid="review-reject-reason"
      />
      <Group justify="flex-end">
        <Button
          color="red"
          variant="light"
          loading={sending}
          disabled={reason.trim().length < REJECT_MIN}
          onClick={() => post(review.urls.reject, { key: row.key, reason })}
          data-testid="review-reject"
        >
          {t("study_build.review.reject")}
        </Button>
      </Group>
    </Stack>
  )
}

export default function ReviewPanel({
  row,
  review,
  nextLabel,
  onNext,
}: {
  row: ReviewRow
  review: SpecReview | null
  nextLabel: string
  onNext: (() => void) | null
}) {
  const t = useT()
  const actionable = row.state === "unreviewed" && !row.history && review?.latest && review.can_review
  return (
    <Stack gap="md" data-testid="review-panel" data-element={row.key}>
      <Group gap="xs">
        <Badge color={STATE_COLOR[row.state]} variant="light" data-testid="review-state">
          {row.state_label}
        </Badge>
        <Badge color={OP_COLOR[row.op]} variant="outline">
          {row.op_label}
        </Badge>
        <Text size="sm" c="dimmed">
          {row.kind}
        </Text>
        <Code fz="xs">{row.key}</Code>
        {row.library_match && (
          <Badge color="teal" variant="light">
            {t("study_build.review.library_match")}
          </Badge>
        )}
      </Group>
      <div>
        <Text size="sm" fw={600}>
          {row.group}
          {t("common.dot_wide")}
          {row.name}
        </Text>
        <Text size="xs" c="dimmed">
          {row.changed}
        </Text>
        {row.authors && (
          <Text size="xs" c="dimmed">
            {t("study_build.review.authors", { names: row.authors })}
          </Text>
        )}
      </div>
      {row.own && actionable && (
        <Alert color="yellow" variant="light" py={6}>
          {t("study_build.review.own_notice")}
        </Alert>
      )}
      <Stack gap={4}>
        <Text size="xs" c="dimmed">
          {t("study_build.review.baseline_hint")}
        </Text>
        <ReviewContent row={row} />
      </Stack>
      <Decision row={row} />
      {actionable && review && <Actions key={row.key} row={row} review={review} nextLabel={nextLabel} />}
      {onNext && (
        <Group justify="flex-end">
          <Button variant="subtle" onClick={onNext} data-testid="review-next">
            {t("study_build.review.next")}
          </Button>
        </Group>
      )}
    </Stack>
  )
}
