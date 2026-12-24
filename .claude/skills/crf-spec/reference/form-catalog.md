# 標準フォームカタログ（CDASH 準拠のひな型）

spec を作るときの出発点にするフォームの一覧です。試験に合わせて項目を削り、必要な項目を足して使います。

> **注意:** 変数名と注釈は、CDASHIG v2.x / SDTMIG v3.3 以降の一般的な対応を示した目安です。試験ごとに、使用する CDASHIG・SDTMIG・CDISC CT の版で確認してください。迷う対応は抽出メモの【確認】に上げてください。

表の見方: 「型」は spec の `data_type`。「注釈」は spec の `sdtm`（NS = `not_submitted: true`）。

---

## IC: 同意取得（DS / DM）
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| DSSTDAT | 同意取得日 | date | | DS.DSSTDTC when DSDECOD = INFORMED CONSENT OBTAINED / DM.RFICDTC |

## DM: 患者背景
| OID | ラベル | 型 | コードリスト | 注釈 | 備考 |
|---|---|---|---|---|---|
| BRTHDAT | 生年月日 | partial_date | | DM.BRTHDTC | `identifiable: true`、`ai_exposure: mask`。年月までにするかを確認する。年だけでよいなら `allow_unknown: month_day`（省略時は日だけ不明） |
| AGE | 年齢 | integer | | DM.AGE | `derivation: age(DM.BRTHDAT, IC.DSSTDAT)` |
| SEX | 性別 | single_choice | CL.SEX (C66731) | DM.SEX | |
| ETHNIC / RACE | 民族 / 人種 | single_choice | C66790 / C74457 | DM.ETHNIC / DM.RACE | 国内試験では収集しないことが多い。【確認】に上げる |

## IE: 適格性確認
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| IEYN | すべての基準を満たす | single_choice | CL.NY | NS |
| IETESTCD | 満たさなかった基準（繰り返し・表型） | single_choice | CL.IECRIT（試験固有） | IE.IETESTCD |

## MH: 既往歴・合併症（ログ形式）
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| MHTERM | 疾患名 | text(200) | | MH.MHTERM |
| MHSTDAT | 発現日 | partial_date | | MH.MHSTDTC（古い既往歴で年だけ分かることがあれば `allow_unknown: month_day`） |
| MHONGO | 継続中 | single_choice | CL.NY | MH.MHENRTPT（又は NS） |
| MHENDAT | 終了日 | partial_date | | MH.MHENDTC（`show_if: MH.MHONGO == 'N'`） |

## VS: バイタルサイン（横持ちの入力 → 縦持ちの注釈）
| OID | ラベル | 型 | 単位 | 注釈 |
|---|---|---|---|---|
| VSDAT | 測定日 | date | | VS.VSDTC |
| HEIGHT | 身長 | float(1) | cm | VS.VSORRES when VSTESTCD = HEIGHT（fixed: VSORRESU = cm） |
| WEIGHT | 体重 | float(1) | kg | VS.VSORRES when VSTESTCD = WEIGHT（fixed: VSORRESU = kg） |
| SYSBP / DIABP | 収縮期 / 拡張期血圧 | integer | mmHg | VS.VSORRES when VSTESTCD = SYSBP / DIABP（fixed: VSORRESU = mmHg） |
| PULSE | 脈拍数 | integer | beats/min | VS.VSORRES when VSTESTCD = PULSE（fixed: VSORRESU = beats/min） |
| TEMP | 体温 | float(1) | C | VS.VSORRES when VSTESTCD = TEMP（fixed: VSORRESU = C） |

## LB: 臨床検査（施設測定。横持ち）
| OID | ラベル | 型 | 注釈 | 備考 |
|---|---|---|---|---|
| LBDAT | 採取日 | date | LB.LBDTC | |
| WBC, NEUT, HGB, PLAT, AST, ALT, BILI, CREAT 等 | 各検査値 | float | LB.LBORRES when LBTESTCD = <コード> | 単位を固定するか、単位の選択項目を置くかを【確認】する。固定する場合は fixed: LBORRESU = <CT の提出値> |

中央測定の場合は EDC で収集せず、抽出メモの G に書く。基準値の範囲は施設マスタ側で持つ案と、CRF で収集する案があるため【確認】する。

## EX: 治験薬投与（ログ形式）
| OID | ラベル | 型 | コードリスト | 注釈 | 備考 |
|---|---|---|---|---|---|
| EXSTDAT | 投与開始日 | date | | EX.EXSTDTC | |
| EXENDAT | 投与終了日 | date | | EX.EXENDTC | |
| EXDOSE | 投与量 | float | | EX.EXDOSE | 盲検試験では、群が推測できる単位・量を表示しない |
| EXADJ | 用量変更の理由 | single_choice | 試験固有 | EX.EXADJ | |

盲検試験の EX.EXTRT は、キーオープン後にマッピングで確定するのが一般的。CRF に治験薬名を選ばせない。

## CM: 併用薬（ログ形式・表型）
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| CMTRT | 薬剤名 | text(100) | | CM.CMTRT |
| CMINDC | 使用理由 | text(100) | | CM.CMINDC |
| CMSTDAT | 開始日 | partial_date | | CM.CMSTDTC（前から使っている薬で開始の年だけ分かることがあれば `allow_unknown: month_day`） |
| CMONGO | 継続中 | single_choice（checkbox） | CL.NY | CM.CMENRTPT |
| CMENDAT | 終了日 | partial_date | | CM.CMENDTC（`show_if: CM.CMONGO != 'Y'`） |

カットオフ（解説書 5.3.1）: 開始日に `cutoff_date: true`、終了日に `cutoff_end: {set: {CMONGO: "Y"}}`（カットオフより後の終了日は出力で空にして継続中にする）。

## AE: 有害事象（ログ形式・縦型）
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| AETERM | 有害事象名 | text(200) | | AE.AETERM |
| AESTDAT / AEENDAT | 発現日 / 転帰日 | partial_date | | AE.AESTDTC / AE.AEENDTC |
| AEONGO | 継続中 | single_choice | CL.NY | NS（又は AE.AEENRTPT） |
| AETOXGR | 最悪 Grade | single_choice | 1〜5 | AE.AETOXGR（CTCAE を使う場合。使わない場合は AESEV） |
| AESER | 重篤 | single_choice | CL.NY | AE.AESER |
| AESDTH, AESLIFE, AESHOSP, AESDISAB, AESCONG, AESMIE | 重篤の判定基準 | single_choice | CL.NY | AE.<同名> （`show_if: AE.AESER == 'Y'`） |
| AEREL | 因果関係 | single_choice | 試験固有 | AE.AEREL |
| AEACN | 治験薬の処置 | single_choice | C66767 | AE.AEACN |
| AEOUT | 転帰 | single_choice | C66768 | AE.AEOUT |

log の Visit のフォームは**繰り返しの項目グループ 1 つだけ**（行 = 1 事象ごとに入力完了にするため。DS-05 決定 12。ほかの項目グループを置くと lint エラー）。重篤の判定基準も事象の行の項目にし（事象ごとに判定する）、「有害事象の有無」（AEYN）のような繰り返さない項目は置かない（行がないことを「なし」とみなす）。併用薬など、ほかの log のフォームも同じ。
カットオフ（解説書 5.3.1）: 発現日に `cutoff_date: true`、転帰日に `cutoff_end: {set: {AEONGO: "Y"}}`（転帰があれば `AEOUT: "NOT RECOVERED/NOT RESOLVED"` なども）。
バイタル・ECOG・終了・生存追跡などの日付の項目（VSDAT・RSDAT・DSSTDAT・SSDAT など）にも `cutoff_date: true` を付ける。1 つのフォームに測定日が複数あるときは `cutoff_date: {items: [...]}` で対応する項目を書く。

## DS: 治療終了・試験終了
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| DSSTDAT | 終了日 | date | | DS.DSSTDTC when DSCAT = DISPOSITION EVENT |
| DSDECOD | 終了理由 | single_choice | C66727（拡張可） | DS.DSDECOD |
| DSTERM | その他の理由 | text(200) | | DS.DSTERM（`show_if: ... == 'OTHER'`） |

治療終了と試験終了を分ける場合は、フォームを `DSEOT` / `DSEOS` に分け、`DSSCAT` などで区別する。

## SS / DD: 生存追跡・死亡
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| SSDAT | 確認日 | date | | SS.SSDTC |
| SURVSTAT | 生存状況 | single_choice | ALIVE / DEAD / UNKNOWN | SS.SSORRES when SSTESTCD = SURVSTAT |
| DTHDAT | 死亡日 | partial_date | | DM.DTHDTC（`show_if: SURV.SURVSTAT == 'DEAD'`） |

## RS: ECOG PS 等の臨床分類
| OID | ラベル | 型 | コードリスト | 注釈 |
|---|---|---|---|---|
| RSDAT | 評価日 | date | | RS.RSDTC |
| ECOG101 | ECOG PS | single_choice | 0〜4 | RS.RSORRES when RSTESTCD = ECOG101 |

## TU / TR / RS: 腫瘍評価（RECIST 1.1）
粒度（病変単位か、総合効果のみか）を必ず【確認】する。病変単位の場合の目安:
| フォーム | 主な項目 | 注釈の目安 |
|---|---|---|
| TU（ベースラインの病変特定） | 病変 ID、部位、標的／非標的、評価方法 | TU.TULNKID, TU.TULOC, TU.TUORRES, TU.TUMETHOD |
| TR（各時点の測定） | 病変 ID、長径（短径）、評価日 | TR.TRLNKID, TR.TRORRES when TRTESTCD = LDIAM 等 |
| RS（時点の効果） | 標的病変効果、非標的病変効果、新病変、総合効果 | RS.RSORRES when RSTESTCD = TRGRESP / NTRGRESP / NEWLPROG / OVRLRESP |

腫瘍評価のコード体系は TAUG-Oncology と使用する CT の版で必ず確認する。
