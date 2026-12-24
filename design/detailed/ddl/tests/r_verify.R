# =====================================================================
# r_verify.R  割付のリプレイ検証（DS-09 10 章）を R で独立に再計算する（DS-14 6 章、版 0.2）
#
#   Rscript r_verify.R <再計算用の記録（JSON Lines）> [--expect-allocations N]
#
# 入力: verify_replay.py と同じ記録（DS-09 10.1）。1 行 = 1 レコードで、type が design・list・allocation。
# 規則: 記録した u・v・水準と spec の設計だけから、DS-09 5 章の規則で割付を割付順に求め、記録の
#       方式・層・群・ブロック（番号・サイズ・位置）・割付前の割付数・不均衡スコア・最小の群・使った割付表の行と比べる。
#       記録の counts・imbalance・best は比べるだけで、計算には使わない。次の割付の計算には再計算した群を使う。
#       数に入れるのは同じ試験・同じ設計（design_digest）の割付。割付表の行は試験の中で使った順に消費する。
# 厳密さ: 比べる計算はすべて整数で行う。R の数（倍精度）は 2^53 を超えると丸めるため、乱数値（48 ビット）との積と
#       不均衡スコアは 10 進の多倍長整数（下の bi_*）で計算する。p_best・因子の重みは JSON の文字列から 10 進のまま読む。
# 書き方: DS-09 の規則から書いた。DB の関数（09_randomization.sql）・verify_replay.py とは書き方を変えている
#       （割付数を積み上げて持つ、多倍長整数で比べる）。作り手は EDC と同じ（Claude）のため、統計担当者のレビューを
#       経て OQ に使う（DS-14 決定 3・16・19）。
# パッケージ: jsonlite だけ（DS-14 6.4 のリスク評価）。
# 変更履歴:
#   0.1  2026-12-04  最初の版
#   0.2  2026-12-04  0.1 のレビューの指摘 6 件に対応（DS-14 6.3）。① p_best・重みを JSON の場所で取り出す（json_numbers）
#                    ② u・v が 0 以上 2^48 未満の整数か、v を持てる割付か（新しいブロックだけ）を確かめる
#                    ③ 水準の数が因子の数と同じか確かめる ④ 書き換えの検出で、必ず元と違う値にする・群が 1 つなら飛ばす
#                    ⑤ 引数を確かめる（件数がない・数でない・知らない引数は終了コード 2）
#                    ⑥ p_best は 0.5 より大きく 1 以下、重みは 0 より大きいことを確かめる（DB の設計の検査と同じ範囲）
# =====================================================================

suppressPackageStartupMessages(library(jsonlite))

TOOL_VERSION <- "0.2"

# ---------------------------------------------------------------------
# 10 進の多倍長整数（0 以上）。数字を下の桁から並べた整数ベクトル。例: 120 → c(0L, 2L, 1L)
# ---------------------------------------------------------------------
bi_trim <- function(d) {
  n <- length(d)
  while (n > 1L && d[n] == 0L) n <- n - 1L
  d[seq_len(n)]
}

bi <- function(x) {
  if (is.character(x)) {
    s <- x
  } else {
    if (!is.numeric(x) || length(x) != 1L || is.na(x) || x < 0 || x != floor(x) || x >= 2^53) {
      stop("整数として扱えない数です: ", format(x, digits = 17))
    }
    s <- sprintf("%.0f", as.numeric(x))
  }
  if (!grepl("^[0-9]+$", s)) stop("整数として扱えない文字列です: ", s)
  bi_trim(rev(as.integer(strsplit(s, "", fixed = TRUE)[[1]])))
}

bi_str <- function(a) paste(rev(a), collapse = "")

bi_cmp <- function(a, b) {
  if (length(a) != length(b)) return(if (length(a) > length(b)) 1L else -1L)
  i <- which(a != b)
  if (length(i) == 0L) return(0L)
  j <- max(i)
  if (a[j] > b[j]) 1L else -1L
}

bi_carry <- function(x) {
  c <- 0
  for (i in seq_along(x)) {
    t <- x[i] + c
    x[i] <- t %% 10
    c <- t %/% 10
  }
  while (c > 0) {
    x <- c(x, c %% 10)
    c <- c %/% 10
  }
  bi_trim(as.integer(x))
}

bi_add <- function(a, b) {
  x <- numeric(max(length(a), length(b)))
  x[seq_along(a)] <- a
  x[seq_along(b)] <- x[seq_along(b)] + b
  bi_carry(x)
}

bi_sub <- function(a, b) {
  if (bi_cmp(a, b) < 0L) stop("引き算の結果が負になります")
  x <- as.numeric(a)
  x[seq_along(b)] <- x[seq_along(b)] - b
  for (i in seq_along(x)) {
    if (x[i] < 0) {
      x[i] <- x[i] + 10
      x[i + 1L] <- x[i + 1L] - 1
    }
  }
  bi_trim(as.integer(x))
}

bi_mul <- function(a, b) {
  if (length(a) < length(b)) {
    t <- a
    a <- b
    b <- t
  }
  x <- numeric(length(a) + length(b))
  for (i in seq_along(b)) {
    if (b[i] != 0L) {
      j <- i:(i + length(a) - 1L)
      x[j] <- x[j] + b[i] * a
    }
  }
  bi_carry(x)
}

# 商と余り（筆算。b > 0）
bi_divmod <- function(a, b) {
  if (bi_cmp(b, 0L) == 0L) stop("0 で割ろうとしました")
  q <- integer(length(a))
  r <- 0L
  for (i in length(a):1L) {
    r <- bi_trim(c(a[i], r))
    k <- 0L
    while (bi_cmp(r, b) >= 0L) {
      r <- bi_sub(r, b)
      k <- k + 1L
    }
    q[i] <- k
  }
  list(q = bi_trim(q), r = r)
}

bi_sum <- function(xs) Reduce(bi_add, xs, bi(0))

TWO48 <- bi("281474976710656")

# 小数の文字列（例 "0.8"・"1"・"1.25"）を 分子/分母（10 のべき）の多倍長整数にする
dec_frac <- function(s) {
  if (!grepl("^[0-9]+(\\.[0-9]+)?$", s)) stop("10 進の小数として読めません: ", s)
  p <- strsplit(s, ".", fixed = TRUE)[[1]]
  f <- if (length(p) == 2L) p[2] else ""
  list(n = bi(paste0(p[1], f)), d = bi(paste0("1", strrep("0", nchar(f)))), places = nchar(f))
}

# 小数第 10 位で四捨五入（g = num / den ≥ 0）。floor((2 × num × 10^10 + den) / (2 × den))
fmt10 <- function(num, den) {
  n <- bi_divmod(bi_add(bi_mul(bi_mul(bi(2), num), bi("10000000000")), den), bi_mul(bi(2), den))$q
  s <- bi_str(n)
  if (nchar(s) < 11L) s <- paste0(strrep("0", 11L - nchar(s)), s)
  paste0(substr(s, 1L, nchar(s) - 10L), ".", substr(s, nchar(s) - 9L, nchar(s)))
}

# 重み付きの選択（DS-09 5.2）。lhs × W < (w1 + … + wi) × span を満たす最初の i（1 から）。
# lhs・span は「u − 区間の始め」と「区間の幅」に同じ数を掛けて整数にしたもの。w は 0 以上の整数（多倍長）のリスト
pick <- function(lhs, span, w) {
  left <- bi_mul(lhs, bi_sum(w))
  c <- bi(0)
  for (i in seq_along(w)) {
    c <- bi_add(c, w[[i]])
    if (bi_cmp(left, bi_mul(c, span)) < 0L) return(i)
  }
  NA_integer_
}

gcd2 <- function(a, b) if (b == 0) a else gcd2(b, a %% b)
lcm2 <- function(a, b) a / gcd2(a, b) * b

exact <- function(x, what) {
  if (any(x >= 2^53)) stop(what, " が倍精度で正確に表せる範囲を超えます")
  x
}

# 乱数値（u・v）は 0 以上 2^48 未満の整数（DS-09 5.2）。そうでなければ NULL
rand48 <- function(x) {
  if (!is.numeric(x) || length(x) != 1L || is.na(x) || x < 0 || x != floor(x) || x >= 2^48) return(NULL)
  bi(x)
}
bad_rand <- function(name, x) {
  if (is.null(x)) sprintf("%s がありません", name) else sprintf("%s（%s）が 0 以上 2^48 未満の整数ではありません", name, show(x))
}

# ---------------------------------------------------------------------
# 記録の読み込み
# ---------------------------------------------------------------------
# JSON の 1 行から、数を元の文字列のまま、場所ごとに取り出す。場所は、キーと配列の番号（1 から）を "\r" でつないだもの
# （例 design → factors → 2 番目 → weight）。文字列の中の文字や、別の場所にある同じ名前のキーは拾わない
json_numbers <- function(s) {
  ch <- strsplit(s, "", fixed = TRUE)[[1]]
  n <- length(ch)
  pos <- 1L
  found <- list()
  fail <- function(msg) stop(sprintf("JSON として読めません（%d 文字目）: %s", pos, msg))
  peek <- function() if (pos <= n) ch[pos] else ""
  ws <- function() while (pos <= n && ch[pos] %in% c(" ", "\t", "\n", "\r")) pos <<- pos + 1L
  text <- function(from, to) paste(ch[from - 1L + seq_len(to - from + 1L)], collapse = "")
  string <- function() {
    if (peek() != "\"") fail("文字列のはずです")
    pos <<- pos + 1L
    from <- pos
    while (pos <= n && ch[pos] != "\"") pos <<- pos + (if (ch[pos] == "\\") 2L else 1L)
    if (pos > n) fail("文字列が閉じていません")
    v <- text(from, pos - 1L)
    pos <<- pos + 1L
    v
  }
  value <- function(path) {
    ws()
    c0 <- peek()
    if (c0 == "{" || c0 == "[") {
      close <- if (c0 == "{") "}" else "]"
      pos <<- pos + 1L
      ws()
      if (peek() == close) {
        pos <<- pos + 1L
        return(invisible(NULL))
      }
      j <- 0L
      repeat {
        j <- j + 1L
        if (c0 == "{") {
          ws()
          k <- string()
          ws()
          if (peek() != ":") fail("「:」がありません")
          pos <<- pos + 1L
          value(c(path, k))
        } else {
          value(c(path, as.character(j)))
        }
        ws()
        c1 <- peek()
        pos <<- pos + 1L
        if (c1 == close) break
        if (c1 != ",") fail(sprintf("「,」か「%s」がありません", close))
      }
    } else if (c0 == "\"") {
      string()
    } else {
      from <- pos
      while (pos <= n && !(ch[pos] %in% c(",", "}", "]", " ", "\t", "\n", "\r"))) pos <<- pos + 1L
      tok <- text(from, pos - 1L)
      if (grepl("^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", tok)) {
        if (length(path) > 0L) found[[paste(path, collapse = "\r")]] <<- tok
      } else if (!(tok %in% c("true", "false", "null"))) {
        fail(sprintf("値 %s", if (nzchar(tok)) tok else "（なし）"))
      }
    }
    invisible(NULL)
  }
  value(character())
  ws()
  if (pos <= n) fail("後ろに余分な文字があります")
  found
}

# 設計の行から p_best・重みの文字列を取り出す（JSON の数を倍精度にすると 10 進の値が変わりうるため）。
# 取り出す場所は design → minimization → p_best と design → factors → i 番目 → weight に限る。
# 取り出した数と JSON として読んだ値が合わないとき、範囲の外（p_best は 0.5 より大きく 1 以下、重みは 0 より大きい。
# DB の設計の検査（09_randomization.sql）と同じ）のときは止める
design_decimals <- function(line, d) {
  nums <- json_numbers(line)
  tok <- function(...) nums[[paste(c("design", ...), collapse = "\r")]]
  readable <- function(t, value) !is.null(t) && grepl("^-?[0-9]+(\\.[0-9]+)?$", t) && as.numeric(t) == value
  factors <- d$factors
  weights <- rep("1", length(factors))
  for (i in seq_along(factors)) {
    if (is.null(factors[[i]]$weight)) next
    w <- tok("factors", as.character(i), "weight")
    if (!readable(w, factors[[i]]$weight)) {
      stop(sprintf("設計の因子 %d の重みを 10 進の小数として読めません（%s）", i, if (is.null(w)) "なし" else w))
    }
    if (startsWith(w, "-") || bi_cmp(dec_frac(w)$n, bi(0)) == 0L) {
      stop(sprintf("設計の因子 %d の重み（%s）は 0 より大きくなければなりません", i, w))
    }
    weights[i] <- w
  }
  p <- NULL
  if (!is.null(d$minimization$p_best)) {
    p <- tok("minimization", "p_best")
    if (!readable(p, d$minimization$p_best)) {
      stop(sprintf("設計の p_best を 10 進の小数として読めません（%s）", if (is.null(p)) "なし" else p))
    }
    f <- if (startsWith(p, "-")) NULL else dec_frac(p)
    if (is.null(f) || bi_cmp(bi_mul(bi(2), f$n), f$d) <= 0L || bi_cmp(f$n, f$d) > 0L) {
      stop(sprintf("設計の p_best（%s）は 0.5 より大きく 1 以下でなければなりません", p))
    }
  }
  list(weights = weights, p_best = p)
}

read_records <- function(path) {
  lines <- readLines(path, encoding = "UTF-8", warn = FALSE)
  lines <- sub("\r$", "", lines)
  lines <- lines[nzchar(trimws(lines))]
  lapply(lines, function(ln) {
    r <- parse_json(ln, simplifyVector = FALSE)
    if (identical(r$type, "design")) r$decimals <- design_decimals(ln, r$design)
    r
  })
}

# ---------------------------------------------------------------------
# 比べるための正規の文字列（オブジェクトはキーの順にそろえる）
# ---------------------------------------------------------------------
qstr <- function(s) paste0("\"", gsub("\"", "\\\\\"", s), "\"")
canon <- function(x) {
  if (is.null(x)) return("null")
  if (is.list(x)) {
    nm <- names(x)
    if (!is.null(nm)) {
      o <- order(nm)
      return(paste0("{", paste0(vapply(nm[o], qstr, ""), ":", vapply(x[o], canon, ""), collapse = ","), "}"))
    }
    return(paste0("[", paste0(vapply(x, canon, ""), collapse = ","), "]"))
  }
  if (length(x) != 1L) return(canon(as.list(x)))
  if (is.logical(x)) return(if (isTRUE(x)) "true" else "false")
  if (is.numeric(x)) {
    x <- as.numeric(x)
    return(if (x == floor(x) && abs(x) < 2^53) sprintf("%.0f", x) else format(x, digits = 17))
  }
  if (is.character(x)) return(qstr(x))
  stop("比べられない値です")
}
show <- function(x) if (is.null(x)) "なし" else canon(x)

# ---------------------------------------------------------------------
# 1 つの試験の再計算
# ---------------------------------------------------------------------
# 層の名前（DS-09 4.2）。水準の数が因子の数と違えば NULL（paste0 が短い方を繰り返して使わないように）
stratum_of <- function(d, levels) {
  f <- d$factors
  if (identical(d$method, "permuted_block")) return("*")
  if (length(levels) != length(f)) return(NULL)
  if (length(f) == 0L) return("*")
  paste0(vapply(f, function(x) x$item, ""), "=", levels, collapse = "|")
}

replay_study <- function(allocs, designs, decimals, entries) {
  problems <- character()
  st <- new.env(hash = TRUE)
  key <- function(...) paste(..., sep = "\r")
  got <- function(k, default) {
    v <- get0(k, envir = st, inherits = FALSE)
    if (is.null(v)) default else v
  }

  # 使用中の割付表の行を、層ごとに「表の登録順 → 表の中の順番」に並べる（DS-09 5.5。使用中止の表は使わない）
  active <- Filter(function(e) !isTRUE(e$retired), entries)
  by_stratum <- list()
  if (length(active) > 0L) {
    o <- order(vapply(active, function(e) as.numeric(e$list_id), 0), vapply(active, function(e) as.numeric(e$seq), 0))
    for (e in active[o]) by_stratum[[e$stratum]] <- c(by_stratum[[e$stratum]], list(e))
  }

  seqs <- vapply(allocs, function(a) as.numeric(a$seq), 0)
  for (a in allocs[order(seqs)]) {
    where <- sprintf("試験 %s 割付順 %s（%s）", canon(a$study_id), canon(a$seq), a$allocation_no)
    note <- function(msg) problems <<- c(problems, paste0(where, ": ", msg))
    dg <- a$design_digest
    d <- designs[[dg]]
    if (is.null(d)) {
      note(sprintf("設計 %s… がありません", substr(dg, 1L, 12L)))
      next
    }
    arms <- vapply(d$arms, function(x) x$code, "")
    ratios <- vapply(d$arms, function(x) as.numeric(x$ratio), 0)
    if (any(ratios != floor(ratios)) || any(ratios < 1)) {
      note("割付比が 1 以上の整数ではありません")
      next
    }
    k <- length(arms)
    levels <- vapply(a$levels, function(x) as.character(x), "")
    method <- d$method
    stratum <- stratum_of(d, levels)
    if (is.null(stratum)) {
      note(sprintf("水準の数（%d）が因子の数（%d）と違います", length(levels), length(d$factors)))
      next
    }
    exp <- list(method = method, stratum = stratum)

    if (method %in% c("permuted_block", "stratified_block")) {
      bk <- key("block", dg, stratum)
      s <- got(bk, NULL)
      total <- sum(ratios)
      if (is.null(s) || s$used >= s$size) {
        # 新しいブロック: v でブロックサイズを選ぶ（DS-09 5.3）
        v <- rand48(a$v)
        if (is.null(v)) {
          note(paste0("新しいブロックの ", bad_rand("v", a$v)))
          next
        }
        sizes <- vapply(d$block_sizes, as.numeric, 0)
        if (length(sizes) == 0L || any(sizes != floor(sizes)) || any(sizes < 1)) {
          note("設計の block_sizes が 1 以上の整数の並びではありません")
          next
        }
        i <- as.numeric(bi_str(bi_divmod(bi_mul(v, bi(length(sizes))), TWO48)$q)) + 1
        s <- list(no = if (is.null(s)) 1 else s$no + 1, size = sizes[i], used = 0, cnt = rep(0, k))
      } else if (!is.null(a$v)) {
        note("ブロックの途中なのに v があります")
      }
      if (s$size %% total != 0) {
        note("ブロックサイズが割付比の合計の倍数ではありません")
        next
      }
      w <- s$size * ratios / total - s$cnt
      u <- rand48(a$u)
      if (is.null(u)) {
        note(bad_rand("u", a$u))
        next
      }
      if (any(w < 0)) {
        note("ブロックの残りの枠が負です")
        next
      }
      i <- pick(u, TWO48, lapply(w, bi))
      if (is.na(i)) {
        note("乱数値 u が範囲の外です")
        next
      }
      exp <- c(exp, list(arm = arms[i], block_no = s$no, block_size = s$size, block_pos = s$used + 1,
                         counts = setNames(as.list(s$cnt), arms)))
      s$used <- s$used + 1
      s$cnt[i] <- s$cnt[i] + 1
      assign(bk, s, envir = st)

    } else if (method == "minimization") {
      fac <- d$factors
      nf <- length(fac)
      if (nf == 0L) {
        note("最小化法の設計に因子がありません")
        next
      }
      u <- rand48(a$u)
      if (is.null(u)) {
        note(bad_rand("u", a$u))
        next
      }
      if (!is.null(a$v)) note("最小化法なのに v があります（v はブロック法で新しいブロックを始めるときだけ）")
      dec <- decimals[[dg]]
      if (is.null(dec$p_best)) {
        note("設計に minimization.p_best がありません")
        next
      }
      kind <- if (is.null(d$minimization$imbalance)) "range" else d$minimization$imbalance
      # 割付前の割付数（因子 × 群。その症例と同じ水準）
      n <- t(vapply(seq_len(nf), function(f) got(key("min", dg, f, levels[f]), rep(0, k)), numeric(k)))
      # x_j = (n_j + [j = q]) / ratio_j を L（比の最小公倍数）倍して整数 a_j にする
      L <- Reduce(lcm2, ratios)
      scale <- L / ratios
      # 重みを同じ小数の桁にそろえて整数にする（重み = wn_f / 10^places）
      places <- max(vapply(dec$weights, function(x) dec_frac(x)$places, 0))
      wn <- lapply(dec$weights, function(x) {
        f <- dec_frac(x)
        bi_mul(f$n, bi(paste0("1", strrep("0", places - f$places))))
      })
      den <- switch(kind,
                    range = bi(L),
                    marginal_sum = bi(L),
                    variance = bi_mul(bi(k * (k - 1)), bi_mul(bi(L), bi(L))),
                    NULL)
      if (is.null(den) || k < 2L) {
        note(sprintf("不均衡の指標 %s は知りません", kind))
        next
      }
      den <- bi_mul(den, bi(paste0("1", strrep("0", places))))
      g <- lapply(seq_len(k), function(q) {
        bi_sum(lapply(seq_len(nf), function(f) {
          x <- exact((n[f, ] + (seq_len(k) == q)) * scale, "割付数")
          d_f <- switch(kind,
                        range = bi(max(x) - min(x)),
                        marginal_sum = bi(exact(sum(abs(outer(x, x, "-"))) / 2, "不均衡")),
                        variance = bi_sub(bi_mul(bi(k), bi_sum(lapply(x, function(v) bi_mul(bi(v), bi(v))))),
                                          bi_mul(bi(sum(x)), bi(sum(x)))))
          bi_mul(wn[[f]], d_f)
        }))
      })
      gmin <- g[[1L]]
      for (q in seq_len(k)) if (bi_cmp(g[[q]], gmin) < 0L) gmin <- g[[q]]
      best <- which(vapply(g, function(x) bi_cmp(x, gmin) == 0L, TRUE))
      p <- dec_frac(dec$p_best)
      in_best <- seq_len(k) %in% best
      zero <- bi(0)
      if (length(best) == k) {
        i <- pick(u, TWO48, lapply(ratios, bi))
      } else if (bi_cmp(bi_mul(u, p$d), bi_mul(p$n, TWO48)) < 0L) {
        # U < p_best: 最小の群から（u' = u / p_best）
        i <- pick(bi_mul(u, p$d), bi_mul(p$n, TWO48), lapply(seq_len(k), function(j) if (in_best[j]) bi(ratios[j]) else zero))
      } else {
        # それ以外: 最小でない群から（u' = (u − p_best × 2^48) / (1 − p_best)）
        i <- pick(bi_sub(bi_mul(u, p$d), bi_mul(p$n, TWO48)), bi_mul(bi_sub(p$d, p$n), TWO48),
                  lapply(seq_len(k), function(j) if (in_best[j]) zero else bi(ratios[j])))
      }
      if (is.na(i)) {
        note("乱数値 u が範囲の外です")
        next
      }
      exp <- c(exp, list(arm = arms[i],
                         counts = lapply(seq_len(nf), function(f) setNames(as.list(n[f, ]), arms)),
                         imbalance = setNames(lapply(g, fmt10, den), arms),
                         best = as.list(arms[best])))
      for (f in seq_len(nf)) {
        v <- n[f, ]
        v[i] <- v[i] + 1
        assign(key("min", dg, f, levels[f]), v, envir = st)
      }

    } else if (method == "list") {
      pk <- key("ptr", stratum)
      ptr <- got(pk, 0) + 1
      ents <- by_stratum[[stratum]]
      if (is.null(ents) || ptr > length(ents)) {
        note(sprintf("層 %s の割付表の行が尽きているはずです", stratum))
        next
      }
      e <- ents[[ptr]]
      i <- match(e$arm, arms)
      if (is.na(i)) {
        note(sprintf("割付表の群 %s が設計にありません", e$arm))
        next
      }
      ck <- key("list", dg, stratum)
      cnt <- got(ck, rep(0, k))
      exp <- c(exp, list(arm = e$arm, list_id = e$list_id, list_seq = e$seq, counts = setNames(as.list(cnt), arms)))
      if (!is.null(e$rand_no) && nzchar(e$rand_no) && !identical(a$allocation_no, e$rand_no)) {
        note(sprintf("割付番号が割付表（%s）と違います", e$rand_no))
      }
      if (!is.null(a$u)) note("割付表方式なのに u があります")
      if (!is.null(a$v)) note("割付表方式なのに v があります")
      assign(pk, ptr, envir = st)
      cnt[i] <- cnt[i] + 1
      assign(ck, cnt, envir = st)

    } else {
      note(sprintf("方式 %s は知りません", method))
      next
    }

    for (nm in names(exp)) {
      if (!identical(canon(a[[nm]]), canon(exp[[nm]]))) {
        note(sprintf("%s が違います（記録 %s、再計算 %s）", nm, show(a[[nm]]), show(exp[[nm]])))
      }
    }
  }
  problems
}

verify <- function(records) {
  types <- vapply(records, function(r) if (is.null(r$type)) "" else r$type, "")
  bad <- setdiff(unique(types), c("design", "list", "allocation"))
  if (length(bad) > 0L) stop("知らないレコードの種類: ", paste(bad, collapse = ", "))
  sid <- function(r) canon(r$study_id)
  allocs <- records[types == "allocation"]
  problems <- character()
  for (s in sort(unique(vapply(allocs, sid, "")))) {
    ds <- records[types == "design" & vapply(records, sid, "") == s]
    designs <- setNames(lapply(ds, function(r) r$design), vapply(ds, function(r) r$design_digest, ""))
    decimals <- setNames(lapply(ds, function(r) r$decimals), vapply(ds, function(r) r$design_digest, ""))
    entries <- records[types == "list" & vapply(records, sid, "") == s]
    mine <- allocs[vapply(allocs, sid, "") == s]
    problems <- c(problems, replay_study(mine, designs, decimals, entries))
  }
  list(n = length(allocs), problems = problems)
}

# ---------------------------------------------------------------------
# 多倍長整数の自己検査（既知の答え）
# ---------------------------------------------------------------------
self_test <- function() {
  t <- c(
    bi_str(bi_mul(TWO48, TWO48)) == "79228162514264337593543950336",
    bi_str(bi_add(bi("999999999999999999"), bi(1))) == "1000000000000000000",
    bi_str(bi_sub(bi("1000000000000000000"), bi(1))) == "999999999999999999",
    {
      r <- bi_divmod(bi_add(bi_mul(TWO48, TWO48), bi(5)), TWO48)
      bi_str(r$q) == "281474976710656" && bi_str(r$r) == "5"
    },
    fmt10(bi(2), bi(3)) == "0.6666666667",
    fmt10(bi(1), bi(2)) == "0.5000000000",
    fmt10(bi(25), bi(2)) == "12.5000000000",
    pick(bi("140737488355327"), TWO48, list(bi(1), bi(1))) == 1L,
    pick(bi("140737488355328"), TWO48, list(bi(1), bi(1))) == 2L,
    bi_cmp(bi_mul(bi(2^52 + 1), bi(2^52 + 1)), bi_mul(bi(2^52), bi(2^52 + 2))) > 0L,
    {
      # 文字列の中の "weight" と、場所の違う同じ名前のキーを区別する（0.2）
      j <- json_numbers('{"a":{"weight":1.50,"s":"x \\"weight\\": 9"},"c":[{"weight":2e0},[]],"n":null,"t":[true,"]"]}')
      identical(sort(names(j)), sort(c("a\rweight", "c\r1\rweight"))) && j[["a\rweight"]] == "1.50" && j[["c\r1\rweight"]] == "2e0"
    },
    {
      f <- dec_frac("1.50")
      bi_str(f$n) == "150" && bi_str(f$d) == "100" && f$places == 2L
    }
  )
  if (!all(t)) stop("多倍長整数の自己検査が失敗しました（", paste(which(!t), collapse = ","), "）")
}

# ---------------------------------------------------------------------
main <- function(args) {
  # 引数の誤りは終了コード 2（件数の指定の誤りで、件数を確かめないまま合格にしないため）
  usage <- function(msg = NULL) {
    if (!is.null(msg)) cat("NG  [R] ", msg, "\n", sep = "")
    cat("使い方: Rscript r_verify.R <記録（JSON Lines）> [--expect-allocations N]\n")
    2L
  }
  if (length(args) < 1L) return(usage())
  if (startsWith(args[1], "--")) return(usage("最初の引数は記録のファイルにしてください"))
  path <- args[1]
  rest <- args[-1]
  expect <- NA_integer_
  if (length(rest) > 0L) {
    if (rest[1] != "--expect-allocations" || length(rest) > 2L) {
      return(usage(sprintf("知らない引数です（%s）", paste(rest, collapse = " "))))
    }
    if (length(rest) < 2L) return(usage("--expect-allocations の後に件数がありません"))
    expect <- if (grepl("^[0-9]{1,9}$", rest[2])) as.integer(rest[2]) else NA_integer_
    if (is.na(expect)) return(usage(sprintf("--expect-allocations の件数は 0 以上の整数にしてください（%s）", rest[2])))
  }

  self_test()
  cat(sprintf("OK  [R] r_verify.R %s（%s、jsonlite %s）の多倍長整数の自己検査\n",
              TOOL_VERSION, R.version.string, as.character(packageVersion("jsonlite"))))
  records <- read_records(path)
  res <- verify(records)
  if (length(res$problems) > 0L) {
    for (p in head(res$problems, 20L)) cat("NG  [R] ", p, "\n", sep = "")
    cat(sprintf("NG  [R] %d 件の違い（割付 %d 件）\n", length(res$problems), res$n))
    return(1L)
  }
  if (!is.na(expect) && res$n != expect) {
    cat(sprintf("NG  [R] 割付の件数が違う（期待 %d、実際 %d）\n", expect, res$n))
    return(1L)
  }
  types <- vapply(records, function(r) r$type, "")
  methods <- sort(unique(vapply(records[types == "allocation"], function(r) r$method, "")))
  cat(sprintf("OK  [R] 割付 %d 件を記録の u・v・水準と設計から再計算し、すべて一致した（方式: %s）\n",
              res$n, paste(methods, collapse = ", ")))

  # 記録を 1 か所書き換えると検出できること（群・乱数値・不均衡スコア）
  idx <- which(types == "allocation")
  # 試験・設計ごとの群（書き換えた群は、その割付の設計にある別の群にする）
  arms_of <- list()
  for (r in records[types == "design"]) {
    arms_of[[paste(canon(r$study_id), r$design_digest)]] <- vapply(r$design$arms, function(x) x$code, "")
  }
  tamper <- list(
    "群" = function(r) {
      others <- setdiff(arms_of[[paste(canon(r$study_id), r$design_digest)]], r$arm)
      if (length(others) == 0L) return(NULL) # 群が 1 つの設計では書き換えられない
      r$arm <- others[1]
      r
    },
    "乱数値（u）" = function(r) {
      if (is.null(r$u)) return(NULL)
      r$u <- (r$u + 2^47) %% 2^48
      r
    },
    "不均衡スコア" = function(r) {
      if (is.null(r$imbalance) || length(r$imbalance) == 0L) return(NULL)
      # 必ず元の値と違う値にする
      r$imbalance[[1]] <- if (identical(r$imbalance[[1]], "9.9999999999")) "8.8888888888" else "9.9999999999"
      r
    }
  )
  for (label in names(tamper)) {
    detected <- FALSE
    applicable <- FALSE
    for (j in idx) {
      changed <- tamper[[label]](records[[j]])
      if (is.null(changed)) next
      applicable <- TRUE
      t <- records
      t[[j]] <- changed
      if (length(verify(t)$problems) > 0L) {
        detected <- TRUE
        break
      }
      # 乱数値を変えても同じ群になる割付がある（ブロックの最後の 1 枠など）。次の割付で試す
    }
    if (!applicable) {
      cat(sprintf("--  [R] %sの書き換え: 対象の割付がない（その値を記録する方式の割付がない）\n", label))
      next
    }
    if (!detected) {
      cat(sprintf("NG  [R] %sの書き換えを検出できなかった\n", label))
      return(1L)
    }
    cat(sprintf("OK  [R] %sの書き換えを検出できた\n", label))
  }
  0L
}

status <- tryCatch(main(commandArgs(trailingOnly = TRUE)), error = function(e) {
  cat("NG  [R] ", conditionMessage(e), "\n", sep = "")
  1L
})
quit(save = "no", status = status)
