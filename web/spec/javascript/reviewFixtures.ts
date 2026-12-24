// 署名・SDV・フリーズとロック（DS-10）の props の既定（フリーズ・ロックなし、操作なし）。画面のテストで使う
import type { FormReview, LockMenuProps, SubjectReview } from "@/types/review"

export const lockMenu = (overrides: Partial<LockMenuProps> = {}): LockMenuProps => ({
  scope: "form",
  target_id: 9,
  level: null,
  locks: [],
  form_locks: null,
  can_apply: [],
  key_open_done: false,
  urls: { apply: "/studies/1/locks", release: "/studies/1/locks/release", request: "/studies/1/locks/request_release", list: "/studies/1/locks" },
  ...overrides,
})

export const formReview = (overrides: Partial<FormReview> = {}): FormReview => ({
  lock_level: null,
  locks: lockMenu(),
  signature: null,
  sdv: null,
  reauth: { first: false },
  urls: { sign: "/studies/1/signatures" },
  ...overrides,
})

export const subjectReview = (overrides: Partial<SubjectReview> = {}): SubjectReview => ({
  signature: null,
  signature_forms: null,
  locks: lockMenu({ scope: "subject", target_id: 2 }),
  urls: { sign: "/studies/1/signatures" },
  ...overrides,
})
