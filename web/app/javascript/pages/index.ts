// 画面の一覧（Inertia の render inertia: "フォルダ/名前" と対応）。esbuild は import.meta.glob を持たないため、ここに並べる
import type { ComponentType } from "react"
import AdminArchivesIndex from "./Admin/Archives/Index"
import AdminArchivesShow from "./Admin/Archives/Show"
import AdminInstitutions from "./Admin/Institutions"
import AdminUsersIndex from "./Admin/Users/Index"
import AuditAccessLog from "./Audit/AccessLog"
import AuditExports from "./Audit/Exports"
import AuditPlans from "./Audit/Plans"
import AuditTrail from "./Audit/Trail"
import AuditVerifications from "./Audit/Verifications"
import AdminUsersShow from "./Admin/Users/Show"
import ChangeRequestsIndex from "./ChangeRequests/Index"
import CheckRunsIndex from "./CheckRuns/Index"
import ChangeRequestsShow from "./ChangeRequests/Show"
import ExportsIndex from "./Exports/Index"
import SiteImportsNew from "./SiteImports/New"
import SiteImportsPlan from "./SiteImports/Plan"
import StudySitesIndex from "./StudySites/Index"
import StudySitesNew from "./StudySites/New"
import StudySitesShow from "./StudySites/Show"
import ConnectionsIndex from "./Connections/Index"
import HomeIndex from "./Home/Index"
import LibraryFormsIndex from "./LibraryForms/Index"
import LibraryFormsNew from "./LibraryForms/New"
import LibraryFormsShow from "./LibraryForms/Show"
import ProtocolDocumentsIndex from "./ProtocolDocuments/Index"
import QueriesIndex from "./Queries/Index"
import QueriesStats from "./Queries/Stats"
import QueryDraftsIndex from "./QueryDrafts/Index"
import RandomizationAllocations from "./Randomization/Allocations"
import RandomizationExports from "./Randomization/Exports"
import RandomizationLists from "./Randomization/Lists"
import RandomizationMismatches from "./Randomization/Mismatches"
import RandomizationSimulations from "./Randomization/Simulations"
import RandomizationVerification from "./Randomization/Verification"
import RandomizationVerifications from "./Randomization/Verifications"
import ReleasesShow from "./Releases/Show"
import SpecImportsNew from "./SpecImports/New"
import SpecImportsPlan from "./SpecImports/Plan"
import StudyVersionsCrfSample from "./StudyVersions/CrfSample"
import StudyVersionsIndex from "./StudyVersions/Index"
import StudyVersionsOverview from "./StudyVersions/Overview"
import StudyVersionsShow from "./StudyVersions/Show"
import StudiesNew from "./Studies/New"
import StudiesShow from "./Studies/Show"
import StudyMembersIndex from "./StudyMembers/Index"
import AccountsNewRecoveryCodes from "./Accounts/NewRecoveryCodes"
import AccountsRecoveryCodes from "./Accounts/RecoveryCodes"
import AccountsShow from "./Accounts/Show"
import AuthMessage from "./Auth/Message"
import AuthRecoveryCodes from "./Auth/RecoveryCodes"
import FormEntry from "./Forms/Entry"
import InvitationsMfa from "./Invitations/Mfa"
import InvitationsPassword from "./Invitations/Password"
import OauthConsent from "./Oauth/Consent"
import PasswordResetsEdit from "./PasswordResets/Edit"
import PasswordResetsNew from "./PasswordResets/New"
import PasswordResetsVerify from "./PasswordResets/Verify"
import PasswordsEdit from "./Passwords/Edit"
import SessionsEnroll from "./Sessions/Enroll"
import SessionsNew from "./Sessions/New"
import SessionsOtp from "./Sessions/Otp"
import SubjectsIndex from "./Subjects/Index"
import SubjectShow from "./Subjects/Show"
import SignaturesIndex from "./Signatures/Index"
import SdvIndex from "./Sdv/Index"
import KeyOpenIndex from "./KeyOpen/Index"
import LifecycleIndex from "./Lifecycle/Index"
import KriIndex from "./Kri/Index"
import LocksIndex from "./Locks/Index"

// eslint-disable-next-line @typescript-eslint/no-explicit-any
export const pages: Record<string, ComponentType<any>> = {
  // ログイン・パスワード・多要素認証・OAuth の同意（DS-02）
  "Exports/Index": ExportsIndex,
  "Sessions/New": SessionsNew,
  "Sessions/Otp": SessionsOtp,
  "Sessions/Enroll": SessionsEnroll,
  "Passwords/Edit": PasswordsEdit,
  "PasswordResets/New": PasswordResetsNew,
  "PasswordResets/Verify": PasswordResetsVerify,
  "PasswordResets/Edit": PasswordResetsEdit,
  "Invitations/Password": InvitationsPassword,
  "Invitations/Mfa": InvitationsMfa,
  "Auth/Message": AuthMessage,
  "Auth/RecoveryCodes": AuthRecoveryCodes,
  "Accounts/Show": AccountsShow,
  "Accounts/NewRecoveryCodes": AccountsNewRecoveryCodes,
  "Accounts/RecoveryCodes": AccountsRecoveryCodes,
  "Oauth/Consent": OauthConsent,
  // 試験の一覧・試験・利用者（DS-01・DS-02・DS-03）
  "Home/Index": HomeIndex,
  "Studies/New": StudiesNew,
  "Studies/Show": StudiesShow,
  "StudyMembers/Index": StudyMembersIndex,
  "Admin/Archives/Index": AdminArchivesIndex,
  "Admin/Archives/Show": AdminArchivesShow,
  "Admin/Institutions": AdminInstitutions,
  "Admin/Users/Index": AdminUsersIndex,
  "Admin/Users/Show": AdminUsersShow,
  "Audit/AccessLog": AuditAccessLog,
  "Audit/Exports": AuditExports,
  "Audit/Plans": AuditPlans,
  "Audit/Trail": AuditTrail,
  "Audit/Verifications": AuditVerifications,
  "Connections/Index": ConnectionsIndex,
  // 試験定義の構築（DS-03）
  "SpecImports/New": SpecImportsNew,
  "SpecImports/Plan": SpecImportsPlan,
  "StudyVersions/CrfSample": StudyVersionsCrfSample,
  "StudyVersions/Index": StudyVersionsIndex,
  "StudyVersions/Overview": StudyVersionsOverview,
  "StudyVersions/Show": StudyVersionsShow,
  "LibraryForms/Index": LibraryFormsIndex,
  "LibraryForms/New": LibraryFormsNew,
  "LibraryForms/Show": LibraryFormsShow,
  "ProtocolDocuments/Index": ProtocolDocumentsIndex,
  "Queries/Index": QueriesIndex,
  "Queries/Stats": QueriesStats,
  "QueryDrafts/Index": QueryDraftsIndex,
  "Randomization/Allocations": RandomizationAllocations,
  "Randomization/Exports": RandomizationExports,
  "Randomization/Lists": RandomizationLists,
  "Randomization/Mismatches": RandomizationMismatches,
  "Randomization/Simulations": RandomizationSimulations,
  "Randomization/Verification": RandomizationVerification,
  "Randomization/Verifications": RandomizationVerifications,
  "Releases/Show": ReleasesShow,
  // 施設と申請（DS-04）
  "StudySites/Index": StudySitesIndex,
  "StudySites/New": StudySitesNew,
  "StudySites/Show": StudySitesShow,
  "SiteImports/New": SiteImportsNew,
  "SiteImports/Plan": SiteImportsPlan,
  "ChangeRequests/Index": ChangeRequestsIndex,
  "ChangeRequests/Show": ChangeRequestsShow,
  // エディットチェック（DS-06）
  "CheckRuns/Index": CheckRunsIndex,
  // 症例とデータ入力（DS-05）
  "Subjects/Index": SubjectsIndex,
  "Subjects/Show": SubjectShow,
  "Forms/Entry": FormEntry,
  // 電子署名・SDV・フリーズとロック（DS-10）
  "Signatures/Index": SignaturesIndex,
  "Sdv/Index": SdvIndex,
  "KeyOpen/Index": KeyOpenIndex,
  "Lifecycle/Index": LifecycleIndex,
  "Locks/Index": LocksIndex,
  // KRI（DS-12 10 章。15-7）
  "Kri/Index": KriIndex,
}
