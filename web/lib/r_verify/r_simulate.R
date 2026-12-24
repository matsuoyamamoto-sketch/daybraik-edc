# =====================================================================
# r_simulate.R  割付のシミュレーション（DS-09 11 章、URS-RND-011）。妥当性レポートを作る（版 0.1）
#
#   Rscript r_simulate.R <条件（JSON）> <出力のフォルダ>
#
# 入力: EDC（Randomization::Simulate）が書く条件のファイル（形式 edc-rand-sim/1）。割付の設計（spec の randomization。DB の
#       edc_rand_designs の値の JSON の文字列）、p_best・因子の重み（10 進の文字列）、想定（症例数・施設数・因子の水準の割合・
#       くり返しの回数・シード値）、表示の名前、突き合わせに使うレビュー済みの r_verify.R の場所。
# 出力: report.html（妥当性レポート。表と図。HTML 1 つで完結し、外のファイルを読まない）、result.json（要約）、
#       replay.jsonl（1 回目のくり返しの割付。DS-09 10.1 のリプレイの記録の形）。
#       終了コード 0 = レポートを作った（突き合わせの結果はレポートと result.json に書く）、1 = 作れなかった、2 = 引数の誤り
# 規則: DS-09 5 章（置換ブロック法・層別ブロック法・最小化法）。r_verify.R と同じ規則を、くり返しをまとめて（ベクトルで）
#       倍精度で計算するように書いた（r_verify.R の多倍長整数は 1 件約 1 ms で、10,000 回には遅いため）。比べる計算はすべて
#       整数で行い、2^53 を超えうる「乱数値 × 数」は 2^24 で 2 つに分けて比べる（lt48）。
#       毎回、1 回目のくり返しの割付をリプレイの記録の形で書き出し、レビュー済みの r_verify.R（0.2。変えない）で再計算して、
#       違いが 0 であることを確かめ、レポートに載せる（同じ規則であることの確かめ。2026-12-21 のユーザーの選択）。
# 乱数: R の Mersenne-Twister（set.seed(シード値)）。u・v は 24 ビットの一様な整数を 2 つつないだ 48 ビットの整数（DS-09 5.2 と
#       同じ範囲）。EDC の DB は使わない（実際の割付に影響しない）。割付表方式（list）は対象外（表そのものが割付のため）。
# 指標: 群の差 = 群ごとの割付数を割付比で割った値の最大と最小の差（1:1 なら割付数の差）。全症例の割付の後に、全体・因子の水準ごと・
#       層ごとに数える。予測可能性 = 次の群を当てた割合（症例ごとに当て、くり返しごとの割合）。当て方は 2 つ:
#       ① 収束戦略: その施設のそれまでの割付で、割付比で割った数が最も少ない群を当てる（同点はランダム）
#       ② 規則を知る人: 最小化法はその症例の因子で選ばれる確率が最も高い群（不均衡が最小の群）、ブロック法はブロックの残りの枠が
#          最も多い群を当てる（同点はランダム）
#       偶然に当たる割合 = 割付比の最も大きい群をいつも当てたときの割合（1:1 なら 50%）。
# パッケージ: jsonlite だけ（DS-14 6.4）。
# 変更履歴:
#   0.1  2026-12-21  最初の版
# =====================================================================

suppressPackageStartupMessages(library(jsonlite))

TOOL_VERSION <- "0.1"
P24 <- 2^24
LIMIT <- 2^29
METHOD_NAMES <- c(permuted_block = "置換ブロック法", stratified_block = "層別ブロック法", minimization = "最小化法")
KIND_NAMES <- c(range = "範囲（range）", variance = "不偏分散（variance）", marginal_sum = "差の絶対値の和（marginal_sum）")

fail <- function(...) stop(sprintf(...), call. = FALSE)

# ---------------------------------------------------------------------
# 厳密な比較
# ---------------------------------------------------------------------
# u × M < K × 2^48 を厳密に比べる（ベクトル）。u = uh × 2^24 + ul（0 ≤ uh, ul < 2^24）。M・K は 0 以上 2^29 未満の整数。
# u × M = (uh × M + floor(ul × M / 2^24)) × 2^24 + (ul × M mod 2^24) で、下の部分は 2^24 未満なので、上の部分 < K × 2^24 と同じ。
# どの途中の値も 2^53 未満（倍精度で正確）
lt48 <- function(uh, ul, M, K) {
  if (any(M >= LIMIT) || any(K >= LIMIT) || any(M < 0) || any(K < 0)) fail("比べる数が範囲（0 以上 2^29 未満）の外です")
  (uh * M + floor(ul * M / P24)) < K * P24
}

# 条件の行列（列 j = 候補 j。j について単調）で、初めて真になる列。重み付きの選択（DS-09 5.2）は「u × W < 累積 × 2^48」の最初の群
first_true <- function(cond) ncol(cond) - rowSums(cond) + 1

rmax <- function(m) {
  r <- m[, 1]
  for (j in seq_len(ncol(m))[-1]) r <- pmax(r, m[, j])
  r
}
rmin <- function(m) {
  r <- m[, 1]
  for (j in seq_len(ncol(m))[-1]) r <- pmin(r, m[, j])
  r
}
rcumsum <- function(m) {
  for (j in seq_len(ncol(m))[-1]) m[, j] <- m[, j - 1] + m[, j]
  m
}

# 行ごとに、真の列のうち 1 つをランダムに選ぶ（t は [0, 1) の一様乱数）。当て方の同点を分けるのに使う
pick_tie <- function(mask, t) {
  cnt <- rowSums(mask)
  want <- floor(t * cnt) + 1
  first_true(rcumsum(mask * 1) >= want)
}

gcd2 <- function(a, b) if (b == 0) a else gcd2(b, a %% b)
lcm2 <- function(a, b) a / gcd2(a, b) * b

# 10 進の小数（文字列）を整数 n と小数の桁数に（"0.8" → n = 8、places = 1）
dec <- function(s, what) {
  if (!is.character(s) || length(s) != 1L || !grepl("^[0-9]{1,9}(\\.[0-9]{1,6})?$", s)) fail("%s を 10 進の小数として読めません（%s）", what, format(s))
  parts <- strsplit(s, ".", fixed = TRUE)[[1]]
  frac <- if (length(parts) == 2L) parts[2] else ""
  list(n = as.numeric(paste0(parts[1], frac)), places = nchar(frac))
}

# 不均衡スコアを小数第 11 位で四捨五入した小数第 10 位までの文字列（r_verify.R の fmt10 と同じ値）。num・den は 2^49 未満の整数
fmt10 <- function(num, den) {
  q <- num %/% den
  r <- num %% den
  frac <- 0
  for (t in 1:10) {
    r <- r * 10
    frac <- frac * 10 + r %/% den
    r <- r %% den
  }
  if (2 * r >= den) frac <- frac + 1
  if (frac >= 1e10) {
    q <- q + 1
    frac <- frac - 1e10
  }
  paste0(sprintf("%.0f", q), ".", sprintf("%010.0f", frac))
}

# ---------------------------------------------------------------------
# JSON の書き出し（数は整数だけを書く。2^53 未満）
# ---------------------------------------------------------------------
jstr <- function(s) as.character(toJSON(unbox(as.character(s))))
jint <- function(x) sprintf("%.0f", x)
jobj <- function(keys, vals) paste0("{", paste0(vapply(keys, jstr, ""), ":", vals, collapse = ","), "}")
jarr <- function(vals) paste0("[", paste0(vals, collapse = ","), "]")

# ---------------------------------------------------------------------
# 自己検査（既知の答え）
# ---------------------------------------------------------------------
self_test <- function() {
  split <- function(u) list(h = floor(u / P24), l = u %% P24)
  u <- split(2^47 - 1)
  v <- split(2^47)
  w <- split(2^48 - 1)
  t <- c(
    lt48(u$h, u$l, 2, 1),                       # (2^47 − 1) × 2 < 2^48
    !lt48(v$h, v$l, 2, 1),                      # 2^47 × 2 = 2^48 は「未満」ではない
    lt48(w$h, w$l, 3, 3),                       # (2^48 − 1) × 3 < 3 × 2^48
    !lt48(w$h, w$l, 536870911, 536870910),      # (2^48 − 1) × (2^29 − 1) ≥ (2^29 − 2) × 2^48
    lt48(0, 0, 536870911, 1),
    fmt10(2, 3) == "0.6666666667",
    fmt10(1, 3) == "0.3333333333",
    fmt10(5, 2) == "2.5000000000",
    fmt10(199999999999, 1e11) == "2.0000000000", # 1.99999999999 は繰り上がって 2
    fmt10(0, 7) == "0.0000000000",
    identical(first_true(matrix(c(FALSE, TRUE, TRUE), 1)), 2),
    identical(dec("0.80", "p")$n, 80) && dec("0.80", "p")$places == 2L
  )
  if (!all(t)) fail("自己検査が合いません（%s 番目）", paste(which(!t), collapse = ", "))
  length(t)
}

# ---------------------------------------------------------------------
# 条件の読み込み
# ---------------------------------------------------------------------
read_params <- function(path) {
  p <- read_json(path, simplifyVector = FALSE)
  if (!identical(p$format, "edc-rand-sim/1")) fail("条件の形式が違います（%s）", format(p$format))
  d <- parse_json(p$design_text, simplifyVector = FALSE)
  method <- d$method
  if (identical(method, "list")) fail("割付表方式（list）はシミュレーションの対象外です")
  if (!(is.character(method) && method %in% names(METHOD_NAMES))) fail("方式 %s は知りません", format(method))
  arms <- vapply(d$arms, function(x) x$code, "")
  ratios <- vapply(d$arms, function(x) as.numeric(x$ratio), 0)
  if (length(arms) < 2L || any(ratios != floor(ratios)) || any(ratios < 1) || sum(ratios) >= 1000) fail("群が 2 つ以上・割付比が 1 以上の整数（合計 1000 未満）ではありません")
  a <- p$assumptions
  num <- function(x, lo, hi, what) {
    if (!is.numeric(x) || length(x) != 1L || x != floor(x) || x < lo || x > hi) fail("%s は %s〜%s の整数にしてください（%s）", what, lo, hi, format(x))
    x
  }
  N <- num(a$subjects, 2, 2000, "症例数")
  S <- num(a$sites, 1, 200, "施設数")
  reps <- num(a$reps, 1, 20000, "くり返しの回数")
  seed <- num(a$seed, 1, 2147483647, "シード値")
  if (N * reps > 1e7) fail("症例数 × くり返しの回数は 1,000 万以下にしてください（%s）", format(N * reps, big.mark = ","))
  fac <- d$factors
  if (is.null(fac)) fac <- list()
  if (method != "permuted_block" && length(fac) == 0L) fail("%sの設計に因子がありません", METHOD_NAMES[[method]])
  if (method == "permuted_block") fac <- list() # 置換ブロック法は層なし（因子は数えない）
  af <- a$factors
  if (length(af) != length(fac)) fail("想定の因子の数（%d）が設計の因子の数（%d）と違います", length(af), length(fac))
  F <- lapply(seq_along(fac), function(f) {
    item <- fac[[f]]$item
    x <- af[[f]]
    if (!identical(x$item, item)) fail("想定の因子 %d（%s）が設計の因子（%s）と違います", f, format(x$item), item)
    site <- identical(item, "SYS.SITE")
    plain <- site && is.null(fac[[f]]$levels)
    if (plain) {
      codes <- sprintf("%03d", seq_len(S))
      prob <- rep(1, S)
    } else {
      codes <- vapply(x$levels, as.character, "")
      prob <- vapply(x$percents, as.numeric, 0)
      if (length(codes) < 1L || length(prob) != length(codes) || any(prob < 0) || abs(sum(prob) - 100) > 1e-6) {
        fail("因子 %s の水準の割合は、水準ごとに 0 以上で合計 100 にしてください", item)
      }
      if (any(grepl("|", codes, fixed = TRUE)) || anyDuplicated(codes)) fail("因子 %s の水準のコードが正しくありません", item)
    }
    list(item = item, site = site, plain = plain, codes = codes, m = length(codes), prob = prob)
  })
  sites_in <- vapply(F, function(x) x$site, TRUE)
  if (sum(sites_in) > 1L) fail("施設の因子が 2 つあります")
  # 施設群（SYS.SITE の levels）: 施設を水準の割合に比例して群に分ける（最大剰余。どの群にも 1 施設以上）
  groups <- NULL
  if (any(sites_in) && !F[[which(sites_in)]]$plain) {
    g <- F[[which(sites_in)]]
    if (S < g$m) fail("施設数（%d）が施設群の数（%d）より少ないです", S, g$m)
    raw <- S * g$prob / 100
    n <- pmax(1, floor(raw))
    while (sum(n) < S) {
      i <- which.max(raw - n)
      n[i] <- n[i] + 1
    }
    while (sum(n) > S) {
      i <- which.max(ifelse(n > 1, n - raw, -Inf))
      n[i] <- n[i] - 1
    }
    groups <- list(first = c(0, cumsum(n))[seq_len(g$m)] + 1, size = n)
  }
  dm <- p$decimals
  weights <- if (length(fac) == 0L) character() else vapply(seq_along(fac), function(f) {
    w <- if (is.null(dm$weights)) NULL else dm$weights[[f]]
    if (is.null(w)) "1" else w
  }, "")
  wd <- lapply(seq_along(weights), function(f) dec(weights[f], sprintf("因子 %d の重み", f)))
  if (any(vapply(wd, function(x) x$n, 0) <= 0)) fail("因子の重みは 0 より大きくしてください")
  places <- if (length(wd)) max(vapply(wd, function(x) x$places, 0)) else 0
  wn <- vapply(wd, function(x) x$n * 10^(places - x$places), 0)
  pb <- NULL
  if (method == "minimization") {
    if (is.null(dm$p_best)) fail("設計に minimization.p_best がありません")
    pb <- dec(dm$p_best, "p_best")
    pb$d <- 10^pb$places
    if (!(2 * pb$n > pb$d && pb$n <= pb$d)) fail("p_best（%s）は 0.5 より大きく 1 以下にしてください", dm$p_best)
  }
  kind <- if (method == "minimization") (if (is.null(d$minimization$imbalance)) "range" else d$minimization$imbalance) else NA
  if (method == "minimization" && !(kind %in% names(KIND_NAMES))) fail("不均衡の指標 %s は知りません", kind)
  sizes <- if (method == "minimization") numeric() else vapply(d$block_sizes, as.numeric, 0)
  if (method != "minimization" && (length(sizes) == 0L || any(sizes != floor(sizes)) || any(sizes %% sum(ratios) != 0) || any(sizes < 1))) {
    fail("block_sizes が割付比の合計の倍数の並びではありません")
  }
  L <- Reduce(lcm2, ratios)
  den <- if (method == "minimization") {
    switch(kind, range = L, marginal_sum = L, variance = length(arms) * (length(arms) - 1) * L * L) * 10^places
  } else NA
  run <- p$run
  check_reps <- if (is.null(run$check_reps)) 1 else num(run$check_reps, 1, 50, "突き合わせの回数")
  chunk <- if (is.null(run$chunk)) 1000 else num(run$chunk, 1, 20000, "まとめる回数")
  list(p = p, design = d, method = method, arms = arms, ratios = ratios, k = length(arms), R = sum(ratios), L = L,
       scale = L / ratios, N = N, S = S, reps = reps, seed = seed, fac = F, nf = length(F),
       site_f = if (any(sites_in)) which(sites_in) else 0L, groups = groups, wn = wn, pb = pb, kind = kind, den = den,
       sizes = sizes, check_reps = min(check_reps, reps), chunk = chunk)
}

# ---------------------------------------------------------------------
# シミュレーション（くり返し C 回をまとめて）
# ---------------------------------------------------------------------
simulate_chunk <- function(ctx, C, records) {
  N <- ctx$N
  k <- ctx$k
  nf <- ctx$nf
  rows <- seq_len(C)
  draw <- function() matrix(floor(runif(N * C) * P24), N, C)

  # 1. 因子の水準と施設（因子の順。施設群は群を選んでから群の中の施設を均等に）
  lev <- vector("list", nf)
  site <- NULL
  for (f in seq_len(nf)) {
    fa <- ctx$fac[[f]]
    lev[[f]] <- matrix(sample.int(fa$m, N * C, replace = TRUE, prob = fa$prob), N, C)
    if (fa$site) {
      if (fa$plain) {
        site <- lev[[f]]
      } else {
        g <- lev[[f]]
        site <- matrix(ctx$groups$first[g] + floor(runif(N * C) * ctx$groups$size[g]), N, C)
      }
    }
  }
  if (is.null(site)) site <- matrix(sample.int(ctx$S, N * C, replace = TRUE), N, C)
  uh <- draw(); ul <- draw(); vh <- draw(); vl <- draw()
  tb1 <- matrix(runif(N * C), N, C)
  tb2 <- matrix(runif(N * C), N, C)

  # 層の番号（因子の順に、前の因子ほど上の桁）
  ms <- vapply(ctx$fac, function(x) x$m, 0)
  St <- if (nf == 0L) 1 else prod(ms)
  st <- matrix(1, N, C)
  radix <- 1
  for (f in rev(seq_len(nf))) {
    st <- st + (lev[[f]] - 1) * radix
    radix <- radix * ms[f]
  }

  scaleM <- matrix(ctx$scale, C, k, byrow = TRUE)
  tot <- matrix(0, C, k)
  scnt <- matrix(0, C * ctx$S, k)
  arm_mat <- matrix(0L, N, C)
  ok1 <- numeric(C)
  ok2 <- numeric(C)
  block <- ctx$method != "minimization"
  if (block) {
    Sb <- if (ctx$method == "permuted_block") 1 else St
    bno <- numeric(C * Sb); bsz <- numeric(C * Sb); bused <- numeric(C * Sb)
    bcnt <- matrix(0, C * Sb, k)
    nsz <- length(ctx$sizes)
  } else {
    mcnt <- lapply(ctx$fac, function(fa) matrix(0, C * fa$m, k))
    pn <- ctx$pb$n
    pd <- ctx$pb$d
    cumr <- cumsum(ctx$ratios)
  }
  nr <- length(records)

  for (i in seq_len(N)) {
    u_h <- uh[i, ]; u_l <- ul[i, ]
    sidx <- rows + (site[i, ] - 1) * C
    # ① 収束戦略: その施設で割付比で割った割付数が最も少ない群
    xs <- scnt[sidx, , drop = FALSE] * scaleM
    g1 <- pick_tie(xs == rmin(xs), tb1[i, ])
    newb <- NULL
    if (block) {
      bidx <- if (Sb == 1) rows else rows + (st[i, ] - 1) * C
      newb <- bused[bidx] >= bsz[bidx]
      if (any(newb)) {
        nb <- bidx[newb]
        si <- rep(1, length(nb))
        for (j in seq_len(nsz - 1L)) si <- si + !lt48(vh[i, newb], vl[i, newb], nsz, j)
        bsz[nb] <- ctx$sizes[si]
        bno[nb] <- bno[nb] + 1
        bused[nb] <- 0
        bcnt[nb, ] <- 0
      }
      cnt <- bcnt[bidx, , drop = FALSE]
      w <- outer(bsz[bidx] / ctx$R, ctx$ratios) - cnt
      W <- bsz[bidx] - bused[bidx]
      cum <- rcumsum(w)
      cond <- vapply(seq_len(k), function(j) lt48(u_h, u_l, W, cum[, j]), logical(C))
      arm <- first_true(matrix(cond, C, k))
      # ② 規則を知る人: 残りの枠が最も多い群
      g2 <- pick_tie(w == rmax(w), tb2[i, ])
      if (nr > 0L) {
        for (r in seq_len(nr)) {
          records[[r]][[i]] <- list(block_no = bno[bidx[r]], block_size = bsz[bidx[r]], block_pos = bused[bidx[r]] + 1,
                                    counts = cnt[r, ], v = if (newb[r]) vh[i, r] * P24 + vl[i, r] else NULL)
        }
      }
      bused[bidx] <- bused[bidx] + 1
      bcnt[cbind(bidx, arm)] <- bcnt[cbind(bidx, arm)] + 1
    } else {
      G <- matrix(0, C, k)
      nlist <- vector("list", nf)
      fidx <- vector("list", nf)
      for (f in seq_len(nf)) {
        fidx[[f]] <- rows + (lev[[f]][i, ] - 1) * C
        n <- mcnt[[f]][fidx[[f]], , drop = FALSE]
        nlist[[f]] <- n
        for (q in seq_len(k)) {
          x <- n
          x[, q] <- x[, q] + 1
          x <- x * scaleM
          d <- switch(ctx$kind,
                      range = rmax(x) - rmin(x),
                      variance = k * rowSums(x * x) - rowSums(x)^2,
                      marginal_sum = {
                        s <- numeric(C)
                        for (j in seq_len(k - 1L)) for (jj in (j + 1L):k) s <- s + abs(x[, j] - x[, jj])
                        s
                      })
          G[, q] <- G[, q] + ctx$wn[f] * d
        }
      }
      if (any(G >= 2^49)) fail("不均衡スコアが大きすぎます")
      best <- G == rmin(G)
      allb <- rowSums(best) == k
      arm <- numeric(C)
      if (any(allb)) {
        cond <- vapply(seq_len(k), function(j) lt48(u_h[allb], u_l[allb], ctx$R, cumr[j]), logical(sum(allb)))
        arm[allb] <- first_true(matrix(cond, sum(allb), k))
      }
      inb <- lt48(u_h, u_l, pd, pn)
      rM <- matrix(ctx$ratios, C, k, byrow = TRUE)
      sel <- !allb & inb
      if (any(sel)) {
        wB <- (best * rM)[sel, , drop = FALSE]
        WB <- rowSums(wB)
        cB <- rcumsum(wB)
        cond <- vapply(seq_len(k), function(j) lt48(u_h[sel], u_l[sel], pd * WB, cB[, j] * pn), logical(sum(sel)))
        arm[sel] <- first_true(matrix(cond, sum(sel), k))
      }
      sel <- !allb & !inb
      if (any(sel)) {
        wN <- ((!best) * rM)[sel, , drop = FALSE]
        WN <- rowSums(wN)
        cN <- rcumsum(wN)
        cond <- vapply(seq_len(k), function(j) lt48(u_h[sel], u_l[sel], pd * WN, cN[, j] * (pd - pn) + pn * WN), logical(sum(sel)))
        arm[sel] <- first_true(matrix(cond, sum(sel), k))
      }
      # ② 規則を知る人: 選ばれる確率が最も高い群（同点でなければ最小の群で p_best × 比 / 最小の群の比の合計、そのほかは
      #    (1 − p_best) × 比 / 残りの比の合計。すべて同点なら比）。確率の比較だけなので、分母をそろえた整数で比べる
      WB <- rowSums(best * rM)
      WN <- rowSums((!best) * rM)
      pr <- ifelse(best, pn * rM * WN, (pd - pn) * rM * WB)
      pr[allb, ] <- rM[allb, ]
      g2 <- pick_tie(pr == rmax(pr), tb2[i, ])
      if (nr > 0L) {
        for (r in seq_len(nr)) {
          records[[r]][[i]] <- list(counts = lapply(nlist, function(n) n[r, ]),
                                    imbalance = vapply(seq_len(k), function(q) fmt10(G[r, q], ctx$den), ""),
                                    best = ctx$arms[best[r, ]])
        }
      }
      for (f in seq_len(nf)) mcnt[[f]][cbind(fidx[[f]], arm)] <- mcnt[[f]][cbind(fidx[[f]], arm)] + 1
    }
    tot[cbind(rows, arm)] <- tot[cbind(rows, arm)] + 1
    scnt[cbind(sidx, arm)] <- scnt[cbind(sidx, arm)] + 1
    arm_mat[i, ] <- arm
    ok1 <- ok1 + (g1 == arm)
    ok2 <- ok2 + (g2 == arm)
    if (nr > 0L) {
      for (r in seq_len(nr)) {
        records[[r]][[i]]$arm <- arm[r]
        records[[r]][[i]]$u <- uh[i, r] * P24 + ul[i, r]
        records[[r]][[i]]$levels <- vapply(seq_len(nf), function(f) ctx$fac[[f]]$codes[lev[[f]][i, r]], "")
      }
    }
  }

  # 全症例の割付の後の群の差（分子。割付比の最小公倍数を掛けた整数。割ると「割付比で割った数」の差）
  diff_of <- function(tab, m) {
    x <- matrix(tab, ncol = k, byrow = TRUE) * matrix(ctx$scale, m * C, k, byrow = TRUE)
    t(matrix(rmax(x) - rmin(x), m, C))
  }
  by_level <- function(code, m) {
    idx <- ((rep(rows, each = N) - 1) * m + (as.vector(code) - 1)) * k + as.vector(arm_mat)
    tabulate(idx, nbins = C * m * k)
  }
  level_diff <- lapply(seq_len(nf), function(f) diff_of(by_level(lev[[f]], ms[f]), ms[f]))
  stab <- by_level(st, St)
  strata_diff <- diff_of(stab, St)
  strata_n <- t(matrix(rowSums(matrix(stab, ncol = k, byrow = TRUE)), St, C))
  list(total = tot, overall = rmax(tot * scaleM) - rmin(tot * scaleM), level_diff = level_diff,
       strata_diff = strata_diff, strata_n = strata_n, ok1 = ok1 / N, ok2 = ok2 / N, records = records)
}

# ---------------------------------------------------------------------
# リプレイの記録（DS-09 10.1）と r_verify.R での突き合わせ
# ---------------------------------------------------------------------
replay_lines <- function(ctx, records) {
  p <- ctx$p
  dg <- p$design_digest
  lines <- character()
  items <- vapply(ctx$fac, function(x) x$item, "")
  for (r in seq_along(records)) {
    lines <- c(lines, paste0("{\"type\":\"design\",\"study_id\":", jint(r), ",\"rand_id\":", jstr(p$rand$id),
                             ",\"design_digest\":", jstr(dg), ",\"design\":", p$design_text, "}"))
    for (i in seq_along(records[[r]])) {
      a <- records[[r]][[i]]
      stratum <- if (ctx$method == "permuted_block" || length(items) == 0L) "*" else paste0(items, "=", a$levels, collapse = "|")
      keys <- c("type", "study_id", "rand_id", "seq", "allocation_no", "design_digest", "method", "stratum", "levels", "u", "arm")
      vals <- c(jstr("allocation"), jint(r), jstr(p$rand$id), jint(i), jstr(sprintf("R%04d", i)), jstr(dg), jstr(ctx$method),
                jstr(stratum), jarr(vapply(a$levels, jstr, "")), jint(a$u), jstr(ctx$arms[a$arm]))
      counts_obj <- function(n) jobj(ctx$arms, jint(n))
      if (ctx$method == "minimization") {
        keys <- c(keys, "counts", "imbalance", "best")
        vals <- c(vals, jarr(vapply(a$counts, counts_obj, "")), jobj(ctx$arms, vapply(a$imbalance, jstr, "")),
                  jarr(vapply(a$best, jstr, "")))
      } else {
        keys <- c(keys, "block_no", "block_size", "block_pos", "counts")
        vals <- c(vals, jint(a$block_no), jint(a$block_size), jint(a$block_pos), counts_obj(a$counts))
        if (!is.null(a$v)) {
          keys <- c(keys, "v")
          vals <- c(vals, jint(a$v))
        }
      }
      lines <- c(lines, jobj(keys, vals))
    }
  }
  lines
}

run_check <- function(ctx, path, n) {
  v <- ctx$p$verify
  rscript <- file.path(R.home("bin"), "Rscript")
  out <- suppressWarnings(system2(rscript, c(shQuote(v$script), shQuote(path), "--expect-allocations", as.character(n)),
                                  stdout = TRUE, stderr = TRUE))
  status <- attr(out, "status")
  if (is.null(status)) status <- 0L
  out <- enc2utf8(as.character(out))
  result <- if (status == 0L) "match" else if (status == 1L && any(grepl("^NG  \\[R\\] 試験 [0-9]+ 割付順", out))) "mismatch" else "error"
  list(status = status, result = result, output = out, allocations = n)
}

# ---------------------------------------------------------------------
# レポート（HTML。表と図）
# ---------------------------------------------------------------------
esc <- function(s) {
  s <- gsub("&", "&amp;", as.character(s), fixed = TRUE)
  s <- gsub("<", "&lt;", s, fixed = TRUE)
  s <- gsub(">", "&gt;", s, fixed = TRUE)
  s <- gsub("\"", "&quot;", s, fixed = TRUE)
  gsub("'", "&#39;", s, fixed = TRUE)
}
num_txt <- function(x) {
  s <- sprintf("%.2f", x)
  sub("\\.$", "", sub("0+$", "", s))
}
pct_txt <- function(x) sprintf("%.1f%%", 100 * x)
q1 <- function(x, p) unname(quantile(x, p, type = 1))
td <- function(x, cls = "") paste0("<td", if (nzchar(cls)) paste0(" class=\"", cls, "\""), ">", x, "</td>")
th <- function(x) paste0("<th>", x, "</th>")
tr <- function(...) paste0("<tr>", paste0(..., collapse = ""), "</tr>")
table_html <- function(head, body) paste0("<table><thead>", tr(vapply(head, th, "")), "</thead><tbody>", paste0(body, collapse = ""), "</tbody></table>")

# 群の差（分子）の分布の要約の行
diff_row <- function(label, x, L, extra = NULL) {
  tr(td(esc(label)), if (!is.null(extra)) td(extra, "n"), td(num_txt(mean(x) / L), "n"), td(num_txt(q1(x, 0.5) / L), "n"),
     td(num_txt(q1(x, 0.95) / L), "n"), td(num_txt(max(x) / L), "n"))
}

# 群の差の分布の棒グラフ（値ごとのくり返しの割合）。値が 12 を超えたら 12 番目から上をまとめる
svg_bars <- function(x, L, title, width = 600, height = 190) {
  tab <- table(x)
  vals <- as.numeric(names(tab))
  frac <- as.numeric(tab) / length(x)
  labels <- vapply(vals, function(v) num_txt(v / L), "")
  if (length(vals) > 12L) {
    frac <- c(frac[1:11], sum(frac[12:length(frac)]))
    labels <- c(labels[1:11], paste0(labels[12], " 以上"))
  }
  n <- length(frac)
  left <- 40; bottom <- 34; top <- 42
  pw <- width - left - 10
  ph <- height - bottom - top
  bw <- pw / n
  ymax <- max(frac)
  bars <- vapply(seq_len(n), function(j) {
    h <- if (ymax > 0) ph * frac[j] / ymax else 0
    x0 <- left + (j - 1) * bw
    paste0("<rect x=\"", sprintf("%.1f", x0 + bw * 0.15), "\" y=\"", sprintf("%.1f", top + ph - h), "\" width=\"", sprintf("%.1f", bw * 0.7),
           "\" height=\"", sprintf("%.1f", h), "\" fill=\"#4c6ef5\"/>",
           "<text x=\"", sprintf("%.1f", x0 + bw / 2), "\" y=\"", sprintf("%.1f", top + ph - h - 4), "\" font-size=\"10\" text-anchor=\"middle\" fill=\"#212529\">",
           sprintf("%.1f", 100 * frac[j]), "</text>",
           "<text x=\"", sprintf("%.1f", x0 + bw / 2), "\" y=\"", sprintf("%.1f", top + ph + 14), "\" font-size=\"11\" text-anchor=\"middle\" fill=\"#212529\">",
           esc(labels[j]), "</text>")
  }, "")
  paste0("<figure><svg xmlns=\"http://www.w3.org/2000/svg\" width=\"", width, "\" height=\"", height, "\" viewBox=\"0 0 ", width, " ", height,
         "\" role=\"img\" aria-label=\"", esc(title), "\">",
         "<text x=\"", left, "\" y=\"14\" font-size=\"12\" font-weight=\"bold\" fill=\"#212529\">", esc(title), "</text>",
         "<line x1=\"", left, "\" y1=\"", top + ph, "\" x2=\"", width - 10, "\" y2=\"", top + ph, "\" stroke=\"#868e96\"/>",
         paste0(bars, collapse = ""),
         "<text x=\"", left + pw / 2, "\" y=\"", height - 4, "\" font-size=\"11\" text-anchor=\"middle\" fill=\"#495057\">群の差（棒の上の数はくり返しの %）</text>",
         "</svg></figure>")
}

report_html <- function(ctx, res, check, elapsed) {
  p <- ctx$p
  nm <- p$names
  L <- ctx$L
  arm_label <- function(code) {
    n <- nm$arms[[code]]
    if (is.null(n) || !nzchar(n)) code else paste0(code, "（", n, "）")
  }
  fname <- function(f) {
    x <- nm$factors[[f]]
    if (is.null(x$label)) ctx$fac[[f]]$item else paste0(x$label, "（", ctx$fac[[f]]$item, "）")
  }
  lname <- function(f, code) {
    x <- nm$factors[[f]]$levels[[code]]
    if (is.null(x) || identical(x, code)) code else x
  }
  d <- ctx$design
  method_rows <- c(tr(th("方式"), td(esc(METHOD_NAMES[[ctx$method]]))),
                   tr(th("群（コード・名前・割付比）"), td(esc(paste(vapply(seq_len(ctx$k), function(j) paste0(arm_label(ctx$arms[j]), " ", ctx$ratios[j]), ""), collapse = "、")))))
  if (ctx$method == "minimization") {
    method_rows <- c(method_rows, tr(th("p_best"), td(esc(p$decimals$p_best))), tr(th("不均衡の指標"), td(esc(KIND_NAMES[[ctx$kind]]))))
  } else {
    method_rows <- c(method_rows, tr(th("ブロックサイズ"), td(esc(paste(ctx$sizes, collapse = "、")))))
  }
  if (ctx$nf > 0L) {
    ws <- p$decimals$weights
    method_rows <- c(method_rows, tr(th("因子"), td(esc(paste(vapply(seq_len(ctx$nf), function(f) {
      w <- if (ctx$method == "minimization") paste0("（重み ", if (is.null(ws[[f]])) "1" else ws[[f]], "）") else ""
      paste0(fname(f), w)
    }, ""), collapse = "、")))))
  }

  # 想定
  fac_rows <- unlist(lapply(seq_len(ctx$nf), function(f) {
    fa <- ctx$fac[[f]]
    if (fa$plain) return(tr(td(esc(fname(f))), td("施設ごと（施設数で均等）"), td("")))
    vapply(seq_len(fa$m), function(l) tr(td(if (l == 1L) esc(fname(f)) else ""), td(esc(lname(f, fa$codes[l]))), td(sprintf("%g%%", fa$prob[l]), "n")), "")
  }))
  site_note <- if (ctx$site_f == 0L) "症例は施設に均等に割り振る（施設は因子ではない。収束戦略の当て方に使う）" else
    if (ctx$fac[[ctx$site_f]]$plain) "施設は因子（施設ごと）。症例は施設に均等に割り振る" else
      "施設は因子（施設群）。施設を水準の割合に比例して施設群に分け、症例は施設群を選んでから群の中の施設に均等に割り振る"

  # バランス
  bal_rows <- c(diff_row("全体", res$overall, L))
  for (f in seq_len(ctx$nf)) {
    fa <- ctx$fac[[f]]
    if (fa$plain && fa$m > 12L) {
      worst <- apply(res$level_diff[[f]], 1, max)
      bal_rows <- c(bal_rows, diff_row(paste0(fname(f), ": 施設の中の差の最大（", fa$m, " 施設）"), worst, L))
    } else {
      for (l in seq_len(fa$m)) bal_rows <- c(bal_rows, diff_row(paste0(fname(f), " = ", lname(f, fa$codes[l])), res$level_diff[[f]][, l], L))
    }
  }
  St <- ncol(res$strata_diff)
  strata_rows <- character()
  if (ctx$nf > 0L) {
    bal_rows <- c(bal_rows, diff_row(paste0("層の中の差の最大（", St, " 層）"), apply(res$strata_diff, 1, max), L))
    if (St <= 30L) {
      ms <- vapply(ctx$fac, function(x) x$m, 0)
      for (s in seq_len(St)) {
        idx <- integer(ctx$nf)
        rem <- s - 1
        for (f in rev(seq_len(ctx$nf))) {
          idx[f] <- rem %% ms[f] + 1
          rem <- rem %/% ms[f]
        }
        name <- paste(vapply(seq_len(ctx$nf), function(f) lname(f, ctx$fac[[f]]$codes[idx[f]]), ""), collapse = "・")
        strata_rows <- c(strata_rows, diff_row(name, res$strata_diff[, s], L, num_txt(mean(res$strata_n[, s]))))
      }
    }
  }
  arm_rows <- vapply(seq_len(ctx$k), function(j) {
    x <- res$total[, j]
    tr(td(esc(arm_label(ctx$arms[j]))), td(num_txt(mean(x)), "n"), td(num_txt(min(x)), "n"), td(num_txt(max(x)), "n"))
  }, "")

  figs <- c(svg_bars(res$overall, L, "全体の群の差"))
  if (ctx$nf > 0L) figs <- c(figs, svg_bars(apply(res$strata_diff, 1, max), L, paste0("層の中の差の最大（", St, " 層）")))
  small <- character()
  for (f in seq_len(ctx$nf)) {
    fa <- ctx$fac[[f]]
    if (fa$plain && fa$m > 12L) next
    for (l in seq_len(fa$m)) small <- c(small, svg_bars(res$level_diff[[f]][, l], L, paste0(fname(f), " = ", lname(f, fa$codes[l])), 300, 160))
  }

  chance <- max(ctx$ratios) / ctx$R
  pred_row <- function(label, x) tr(td(esc(label)), td(pct_txt(mean(x)), "n"), td(pct_txt(unname(quantile(x, 0.025))), "n"),
                                    td(pct_txt(unname(quantile(x, 0.975))), "n"), td(pct_txt(chance), "n"), td(sprintf("%+.1f", 100 * (mean(x) - chance)), "n"))
  rule2 <- if (ctx$method == "minimization") "規則を知る人（その症例の因子で選ばれる確率が最も高い群）" else "規則を知る人（ブロックの残りの枠が最も多い群）"

  v <- p$verify
  check_label <- switch(check$result, match = "一致（違い 0）", mismatch = "不一致", error = "確かめられなかった")
  check_cls <- if (check$result == "match") "ok" else "ng"

  css <- paste0("body{font-family:'Noto Sans JP','Hiragino Sans','Yu Gothic',sans-serif;color:#212529;max-width:980px;margin:24px auto;padding:0 16px;font-size:14px;line-height:1.6}",
                "h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;border-bottom:2px solid #dee2e6;padding-bottom:4px;margin-top:28px}",
                "table{border-collapse:collapse;margin:8px 0 12px;font-size:13px}th,td{border:1px solid #ced4da;padding:4px 8px;text-align:left;vertical-align:top}",
                "thead th{background:#f1f3f5}td.n{text-align:right;font-variant-numeric:tabular-nums}.kv th{background:#f8f9fa;width:220px}",
                ".note{color:#495057;font-size:12.5px}.ok{color:#2b8a3e;font-weight:bold}.ng{color:#c92a2a;font-weight:bold}",
                "pre{background:#f8f9fa;border:1px solid #dee2e6;padding:8px;font-size:12px;white-space:pre-wrap}",
                "figure{margin:4px 0}.small{display:flex;flex-wrap:wrap;gap:4px}@media print{body{margin:0}h2{break-after:avoid}figure,table{break-inside:avoid}}")
  paste0(
    "<!DOCTYPE html><html lang=\"ja\"><head><meta charset=\"utf-8\"><title>", esc(paste0("割付のシミュレーション ", p$study$oid, " ", p$rand$id, " #", p$run$id)),
    "</title><style>", css, "</style></head><body>",
    "<h1>割付のシミュレーション（妥当性レポート）</h1>",
    "<p class=\"note\">DS-09 11 章（URS-RND-011）。spec の割付の設計と想定から割付をくり返して、群間のバランスと予測可能性を数えた。",
    "実際の割付ではない（EDC の割付の記録は使っていない）。</p>",
    "<h2>1. 対象</h2><table class=\"kv\"><tbody>",
    tr(th("試験"), td(esc(paste0(p$study$oid, if (!is.null(p$study$name)) paste0("（", p$study$name, "）") else "")))),
    tr(th("spec の版"), td(esc(p$version$label))),
    tr(th("割付"), td(esc(paste0(p$rand$id, if (!is.null(p$rand$label)) paste0(" ", p$rand$label) else "")))),
    tr(th("設計の digest"), td(paste0("<code>", esc(p$design_digest), "</code>"))),
    tr(th("シミュレーションの番号"), td(esc(p$run$id))),
    tr(th("依頼"), td(esc(paste0(p$run$by, "（", p$run$at, "）")))),
    tr(th("プログラム"), td(esc(paste0("r_simulate.R ", TOOL_VERSION, "（SHA-256 ", p$run$script_sha256, "）、", R.version.string, "、jsonlite ", as.character(packageVersion("jsonlite")))))),
    tr(th("乱数"), td(esc(paste0(paste(RNGkind()[1:2], collapse = "・"), "、シード値 ", ctx$seed)))),
    tr(th("計算の時間"), td(esc(sprintf("%.1f 秒", elapsed)))),
    "</tbody></table>",
    "<h2>2. 割付の設計</h2><table class=\"kv\"><tbody>", paste0(method_rows, collapse = ""), "</tbody></table>",
    "<h2>3. 想定</h2><table class=\"kv\"><tbody>",
    tr(th("症例数"), td(esc(ctx$N))), tr(th("施設数"), td(esc(ctx$S))),
    tr(th("くり返しの回数"), td(esc(format(ctx$reps, big.mark = ",")))),
    tr(th("施設の割り振り"), td(esc(site_note))),
    "</tbody></table>",
    if (ctx$nf > 0L) paste0("<p>因子の水準の割合（因子どうしは独立に選ぶ）</p>", table_html(c("因子", "水準", "割合"), fac_rows)) else "",
    "<h2>4. 群間のバランス</h2>",
    "<p class=\"note\">群の差 = 群ごとの割付数を割付比で割った値の、最大と最小の差（1:1 なら割付数の差）。全症例を割り付けた後の値を、",
    "くり返しごとに数えた分布。中央値と 95% 点は経験分布の値（くり返しの中に実際にある値）。</p>",
    table_html(c("対象", "平均", "中央値", "95% 点", "最大"), bal_rows),
    if (length(strata_rows)) paste0("<p>層ごと（層の症例数はくり返しの平均）</p>", table_html(c("層", "層の症例数", "平均", "中央値", "95% 点", "最大"), strata_rows)) else
      if (ctx$nf > 0L) "<p class=\"note\">層が 30 を超えるため、層ごとの表は出さない（層の中の差の最大だけ）。</p>" else "",
    "<p>群ごとの割付数</p>", table_html(c("群", "平均", "最小", "最大"), arm_rows),
    paste0(figs, collapse = ""),
    if (length(small)) paste0("<p>因子の水準ごとの群の差</p><div class=\"small\">", paste0(small, collapse = ""), "</div>") else "",
    "<h2>5. 予測可能性</h2>",
    "<p class=\"note\">直前までの割付から次の群を当てた割合（症例ごとに当て、くり返しごとの割合の平均と 2.5%・97.5% 点）。",
    "収束戦略は、その施設のそれまでの割付で、割付比で割った数が最も少ない群を当てる。同点はランダム。",
    "偶然 = 割付比の最も大きい群をいつも当てたときの割合。</p>",
    table_html(c("当て方", "当てた割合", "2.5% 点", "97.5% 点", "偶然", "偶然との差（ポイント）"),
               c(pred_row("収束戦略（施設の中）", res$ok1), pred_row(rule2, res$ok2))),
    "<h2>6. 規則の確かめ（r_verify.R との突き合わせ）</h2>",
    "<p>1 回目のくり返しの割付 ", check$allocations, " 件をリプレイの記録（DS-09 10.1）の形で書き出し、レビュー済みの r_verify.R で再計算した。",
    "結果: <span class=\"", check_cls, "\">", esc(check_label), "</span>（終了コード ", check$status, "）</p>",
    "<table class=\"kv\"><tbody>",
    tr(th("r_verify.R"), td(esc(paste0("SHA-256 ", v$sha256, if (isTRUE(v$reviewed)) paste0("（レビュー済みの ", v$version, "）") else "（レビュー済みの版と違う）")))),
    "</tbody></table>",
    "<pre>", esc(paste(check$output, collapse = "\n")), "</pre>",
    "</body></html>\n")
}

# ---------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------
main <- function(args) {
  if (length(args) != 2L || startsWith(args[1], "--")) {
    cat("使い方: Rscript r_simulate.R <条件（JSON）> <出力のフォルダ>\n")
    return(2L)
  }
  started <- proc.time()[["elapsed"]]
  n_self <- self_test()
  ctx <- read_params(args[1])
  out <- args[2]
  if (!dir.exists(out)) fail("出力のフォルダがありません（%s）", out)
  RNGkind("Mersenne-Twister", "Inversion", "Rejection")
  set.seed(ctx$seed)
  done <- 0
  parts <- list()
  records <- NULL
  while (done < ctx$reps) {
    C <- min(ctx$chunk, ctx$reps - done)
    rec <- if (done == 0) replicate(min(ctx$check_reps, C), list(), simplify = FALSE) else NULL
    part <- simulate_chunk(ctx, C, rec)
    if (done == 0) records <- part$records
    part$records <- NULL
    parts[[length(parts) + 1L]] <- part
    done <- done + C
  }
  res <- list(total = do.call(rbind, lapply(parts, `[[`, "total")),
              overall = unlist(lapply(parts, `[[`, "overall")),
              level_diff = lapply(seq_len(ctx$nf), function(f) do.call(rbind, lapply(parts, function(x) x$level_diff[[f]]))),
              strata_diff = do.call(rbind, lapply(parts, `[[`, "strata_diff")),
              strata_n = do.call(rbind, lapply(parts, `[[`, "strata_n")),
              ok1 = unlist(lapply(parts, `[[`, "ok1")), ok2 = unlist(lapply(parts, `[[`, "ok2")))
  replay <- file.path(out, "replay.jsonl")
  con <- file(replay, open = "wb")
  writeLines(enc2utf8(replay_lines(ctx, records)), con, sep = "\n", useBytes = TRUE)
  close(con)
  check <- run_check(ctx, replay, length(records) * ctx$N)
  elapsed <- proc.time()[["elapsed"]] - started
  con <- file(file.path(out, "report.html"), open = "wb")
  writeLines(enc2utf8(report_html(ctx, res, check, elapsed)), con, sep = "", useBytes = TRUE)
  close(con)
  L <- ctx$L
  summary <- list(
    format = "edc-rand-sim-result/1", version = TOOL_VERSION, self_test = n_self, method = ctx$method,
    subjects = ctx$N, sites = ctx$S, reps = ctx$reps, seed = ctx$seed, elapsed_sec = round(elapsed, 1),
    check = list(result = check$result, status = check$status, allocations = check$allocations),
    overall = list(mean = mean(res$overall) / L, median = q1(res$overall, 0.5) / L, p95 = q1(res$overall, 0.95) / L, max = max(res$overall) / L),
    strata_max = if (ctx$nf > 0L) {
      w <- apply(res$strata_diff, 1, max)
      list(mean = mean(w) / L, median = q1(w, 0.5) / L, p95 = q1(w, 0.95) / L, max = max(w) / L)
    },
    levels = lapply(seq_len(ctx$nf), function(f) list(item = ctx$fac[[f]]$item, codes = ctx$fac[[f]]$codes,
                                                       mean = unname(colMeans(res$level_diff[[f]])) / L,
                                                       max = unname(apply(res$level_diff[[f]], 2, max)) / L)),
    arms = lapply(seq_len(ctx$k), function(j) list(code = ctx$arms[j], mean = mean(res$total[, j]))),
    predictability = list(convergence = mean(res$ok1), rule = mean(res$ok2), chance = max(ctx$ratios) / ctx$R)
  )
  writeLines(enc2utf8(as.character(toJSON(summary, auto_unbox = TRUE, digits = 10, null = "null"))), file.path(out, "result.json"), useBytes = TRUE)
  cat(sprintf("OK  [R] r_simulate.R %s: %s 回 × %s 例、突き合わせ %s（%.1f 秒）\n", TOOL_VERSION, ctx$reps, ctx$N, check$result, elapsed))
  0L
}

status <- tryCatch(main(commandArgs(trailingOnly = TRUE)), error = function(e) {
  cat("NG  [R] ", conditionMessage(e), "\n", sep = "")
  1L
})
quit(save = "no", status = status)
