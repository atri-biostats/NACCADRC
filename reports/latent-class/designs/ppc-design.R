# Predictive checks for the mpjlcmm design fits (designs/design-helpers.R).
#
# Generalizes mpjlcmm_ppc() in lcmm-clariti-model-comparison.qmd to any
# design: class-membership covariates (APOE, age at entry), trajectory shape
# (lin/ns2/ns3), random effects (cur/int), the UDS v3 terms (-uds common,
# -udsk class-specific, -udsc common with the v3 entry cohort term),
# class-specific random-effect covariance (-nwg), and a Brownian motion
# residual in years since the first visit (-bm). Sourced after the shared qmd
# code and design-helpers.R, with wide_qz <- add_membership_columns(wide_qz)
# and, for a -uds/-udsk/-udsc design, wide_qz <- add_uds_column(wide_qz, ddl_qz).
#
# Replicated data sets are simulated at the fit's estimates for the observed
# participants, ages, covariates, and visit pattern: a class per participant
# from their membership probabilities, random effects per outcome, residual
# noise. Statistics per outcome, for the observed data and each replicate:
#   by_age:  5-year bins of age at the visit: Z percentiles, mean Q = Phi(Z)
#   by_age0: bins of age at entry: each participant's first observation of
#            the outcome (percentiles, mean Q) and median within-person slope
#   slopes:  within-person OLS slope of Z on age (2+ observations spanning
#            1+ year): percentiles and share > 0.1 Z/year
#   level:   participant mean Z: percentiles
#   by_group (when groups is given): for each participant-level grouping
#            variable and level, mean Q of all observations, 90th percentile
#            of Z at the first observation, median within-person slope, and
#            90th percentile of participant mean Z
# class_from = "posterior" draws each participant's class from their
# posterior class probabilities (fit$pprob) instead of their membership
# probabilities. The prior draw ignores any link between class and visit
# pattern (dropout, number of tests), so under informative or MAR dropout
# it can flag misfit that is a property of the check, not of the model.
# re_from = "posterior" (requires class_from = "posterior") also draws each
# participant's random effects from their posterior given their own data and
# drawn class (Gaussian: the model is linear given the class), so replicates
# reuse the person-level effects and only the residual noise is new. Groups
# defined by outcomes (last diagnosis, follow-up, number of tests) then no
# longer flag misfit through selection on the random effects; what remains
# tests the residual and the within-person shape. Class and random effects
# are drawn jointly from their posterior at the estimates. With -bm the
# Brownian motion is drawn from its posterior too (the random effects and the
# motion at the observed visits, by conditioning a prior draw on the data:
# f = f* + A (A + sigma^2 I)^-1 (r - f* - e*), A their prior covariance).

age0_breaks <- c(0, 60, 65, 70, 75, 80, 85, 120)

# Data and parameters of a design fit for simulation and prediction: the
# observations in long format (one row per participant, outcome and visit,
# sorted), per-outcome parameters, class means mu_k (rows x K), the common
# fixed effects, and the participant x outcome blocks. Used by design_ppc()
# and designs/check-last-visit.R.
design_setup <- function(fit, d, K) {
  specs <- design_outcome_specs(d)
  blocks <- split_best(fit)$blocks
  person <- wide_qz %>% distinct(id, .keep_all = TRUE) %>% arrange(id)
  if (d$uds != "none") stopifnot("add_uds_column() first" = "uds3" %in% names(wide_qz))
  long <- wide_qz %>% mutate(uds3 = if ("uds3" %in% names(.)) uds3 else 0,
      v3entry = if ("v3entry" %in% names(.)) v3entry else 0,
      mk6240 = if ("mk6240" %in% names(.)) mk6240 else 0) %>%
    select(id, age, age_c, age0, t_entry, any_of(c("te_ns_1", "te_ns_2")), SEX, EDUC, retest4, retest5,
      uds3, v3entry, mk6240, all_of(specs$y)) %>%
    pivot_longer(all_of(specs$y), names_to = "y", values_to = "Z") %>%
    filter(!is.na(Z)) %>%
    mutate(j = match(y, specs$y), i = match(id, person$id),
      retest = case_when(y == "Z4" ~ retest4, y == "Z5" ~ retest5, TRUE ~ 0)) %>%
    arrange(i, j, age) %>%
    mutate(age_r = age_c / d$re_scale)   # the random slope variable (age_cd for -cud)
  X_shape <- cbind(1, shape_basis(d$shape, long$age_c))
  terms <- c("intercept", shape_terms(d$shape))
  par <- map(blocks, function(p) {
    pn <- names(p); vc <- p[grepl("^varcov", pn)]; rt <- grep("^retest", pn, value = TRUE)
    tt <- intersect(c("t_entry", "te_ns_1", "te_ns_2"), sub(" class1$", "", pn))   # -te/-te2/-teh terms
    list(coef = sapply(seq_len(K), function(k) p[paste0(terms, " class", k)]),  # terms x K
      g_f = p[["SEXFemale"]], g_e = p[["EDUC"]], g_r = if (length(rt)) p[[rt]] else 0,
      g_u = if ("uds3" %in% pn) p[["uds3"]] else 0,   # -uds: common UDS v3 offset
      g_uk = if ("uds3 class1" %in% pn) p[paste0("uds3 class", seq_len(K))] else rep(0, K),  # -udsk
      g_c = if ("v3entry" %in% pn) p[["v3entry"]] else 0,   # -udsc
      g_m = if ("mk6240" %in% pn) p[["mk6240"]] else 0,     # -trc
      tt = tt, g_t = if (length(tt)) sapply(seq_len(K), function(k) p[paste0(tt, " class", k)]) else NULL,   # terms x K
      w = c(if (length(grep("^varprop", pn))) p[paste("varprop class", seq_len(K - 1))] else rep(1, K - 1), 1),  # -nwg
      sw = if ("cor1" %in% pn) abs(p[["cor1"]]) else 0,   # -bm: Brownian motion SD per sqrt(year)
      sigma = abs(p[["stderr"]]),
      Sigma = if (length(vc) == 3) matrix(c(vc[1], vc[2], vc[2], vc[3]), 2) else matrix(vc[1], 1))
  })
  # class means for every observation and class (rows x K), computed once
  mu_k <- matrix(0, nrow(long), K)
  for (j in seq_along(par)) {
    rows <- which(long$j == j)
    mu_k[rows, ] <- X_shape[rows, , drop = FALSE] %*% par[[j]]$coef +
      outer(long$uds3[rows], par[[j]]$g_uk)
    if (!is.null(par[[j]]$g_t))
      mu_k[rows, ] <- mu_k[rows, ] + as.matrix(long[rows, par[[j]]$tt]) %*% matrix(par[[j]]$g_t, length(par[[j]]$tt))
  }
  fixed_common <- map_dbl(par, "g_f")[long$j] * (long$SEX == "Female") +
    map_dbl(par, "g_e")[long$j] * long$EDUC + map_dbl(par, "g_r")[long$j] * long$retest +
    map_dbl(par, "g_u")[long$j] * long$uds3 + map_dbl(par, "g_c")[long$j] * long$v3entry +
    map_dbl(par, "g_m")[long$j] * long$mk6240
  sigma_obs <- map_dbl(par, "sigma")[long$j]
  # blocks = participant x outcome
  blk <- paste(long$i, long$j)
  block <- match(blk, unique(blk)); nblock <- max(block)
  first <- !duplicated(block)
  block_j <- long$j[first]
  block_age0 <- cut(long$age0[first], age0_breaks)
  n_b <- tabulate(block, nblock)
  list(specs = specs, person = person, long = long, par = par, mu_k = mu_k,
    fixed_common = fixed_common, sigma_obs = sigma_obs, block = block, nblock = nblock,
    first = first, block_j = block_j, block_age0 = block_age0, n_b = n_b)
}

design_ppc <- function(fit, d, K, n_rep = 200, seed = 20261106, class_from = c("prior", "posterior"),
  groups = NULL, re_from = c("prior", "posterior")) {
  class_from <- match.arg(class_from)
  re_from <- match.arg(re_from)
  stopifnot("re_from = 'posterior' needs class_from = 'posterior'" = re_from == "prior" || class_from == "posterior")
  set.seed(seed)
  list2env(design_setup(fit, d, K), environment())
  pi_mat <- if (class_from == "prior") class_probs(fit, d, K, person) else
    as.matrix(fit$pprob[match(person$id, fit$pprob$id), paste0("probYT", seq_len(K))])
  ac <- long$age - (rowsum(long$age, block)[, 1] / n_b)[block]
  Saa <- rowsum(ac^2, block)[, 1]
  span <- tapply(long$age, block, function(x) diff(range(x)))
  if (re_from == "posterior") {
    # posterior of b = (intercept, slope on age_r) per block and class k:
    # precision P = Sigma_k^-1 + X'X / sigma^2, Sigma_k = w_k^2 Sigma (w = 1
    # without -nwg), mean = P^-1 X'(Z - mu_k - fixed) / sigma^2; a 1 x 1 Sigma
    # (int) uses the intercept only. Kept as the 2 x 2 elements (blocks x K),
    # with zero slope terms for int.
    x <- long$age_r; s2 <- sigma_obs[first]^2
    Sx <- rowsum(x, block)[, 1]; Sxx <- rowsum(x^2, block)[, 1]
    has_slope <- map_lgl(par, ~ ncol(.x$Sigma) == 2)[block_j]
    Si <- map(par, ~ solve(.x$Sigma))
    si11 <- map_dbl(Si, ~ .x[1, 1])[block_j]
    si12 <- map_dbl(Si, ~ if (ncol(.x) == 2) .x[1, 2] else 0)[block_j]
    si22 <- map_dbl(Si, ~ if (ncol(.x) == 2) .x[2, 2] else 1)[block_j]
    resid_k <- long$Z - mu_k - fixed_common   # rows x K
    v11 <- v12 <- v22 <- m1 <- m2 <- matrix(0, nblock, K)
    for (k in seq_len(K)) {
      w2 <- map_dbl(par, ~ .x$w[k])[block_j]^2
      p11 <- si11 / w2 + n_b / s2
      p12 <- if_else(has_slope, si12 / w2 + Sx / s2, 0)
      p22 <- if_else(has_slope, si22 / w2 + Sxx / s2, 1)
      det <- p11 * p22 - p12^2
      v11[, k] <- p22 / det; v12[, k] <- -p12 / det; v22[, k] <- if_else(has_slope, p11 / det, 0)
      r1 <- rowsum(resid_k[, k], block)[, 1] / s2
      r2 <- if_else(has_slope, rowsum(x * resid_k[, k], block)[, 1] / s2, 0)
      m1[, k] <- v11[, k] * r1 + v12[, k] * r2
      m2[, k] <- v12[, k] * r1 + v22[, k] * r2
    }
    # Cholesky of V: [l11 0; l21 l22]
    l11 <- sqrt(v11); l21 <- v12 / l11; l22 <- sqrt(pmax(v22 - l21^2, 0))
  }
  any_bm <- any(map_dbl(par, "sw") > 0)
  if (any_bm) {
    sw_obs <- map_dbl(par, "sw")[long$j]
    dt <- long$t_entry - c(0, head(long$t_entry, -1)) * !first   # BM increments, from W(0) = 0
    stopifnot(all(dt >= 0))
  }
  if (re_from == "posterior" && any_bm) {
    # f = X b + W at the observed visits of a block has prior covariance
    # A_k = X Sigma_k X' + sw^2 min(t, t'); store H_k = A_k (A_k + sigma^2 I)^-1
    # per block and class, grouped by the number of visits
    row1 <- which(first)
    Hg <- map(sort(unique(n_b)), function(n) {
      bl <- which(n_b == n)
      rows <- outer(row1[bl], 0:(n - 1), "+")
      H <- map(seq_len(K), function(k) {
        arr <- array(0, c(length(bl), n, n))
        for (b in seq_along(bl)) {
          rr <- rows[b, ]; p <- par[[block_j[bl[b]]]]; Sk <- p$Sigma * p$w[k]^2
          X <- cbind(1, long$age_r[rr])[, seq_len(ncol(Sk)), drop = FALSE]
          A <- X %*% Sk %*% t(X) + p$sw^2 * outer(long$t_entry[rr], long$t_entry[rr], pmin)
          arr[b, , ] <- A %*% solve(A + diag(p$sigma^2, n))
        }
        arr
      })
      list(blocks = bl, rows = rows, H = H)
    })
    apply_H <- function(r, kb) {   # H_k r for every block, kb the block's class
      out <- numeric(length(r))
      for (g in Hg) {
        n <- ncol(g$rows); dm <- matrix(r[g$rows], nrow(g$rows))
        for (k in seq_len(K)) {
          s <- which(kb[g$blocks] == k)
          if (!length(s)) next
          for (i in seq_len(n))
            out[g$rows[s, i]] <- rowSums(matrix(g$H[[k]][s, i, ], length(s)) * dm[s, , drop = FALSE])
        }
      }
      out
    }
  }
  ok <- n_b >= 2 & span >= 1
  bin <- cut(long$age, seq(40, 105, by = 5), right = FALSE)
  if (!is.null(groups)) {
    gvars <- setdiff(names(groups), "id")
    g_block <- groups[match(person$id[long$i[first]], groups$id), gvars, drop = FALSE]
  }
  stats <- function(Z) {
    s <- rowsum(ac * Z, block)[, 1] / Saa
    lev <- rowsum(Z, block)[, 1] / n_b
    qb <- rowsum(pnorm(Z), block)[, 1]
    out <- list(
      by_age = tibble(j = long$j, bin = bin, Z = Z) %>% filter(!is.na(bin)) %>% group_by(j, bin) %>%
        summarise(n = n(), meanQ = mean(pnorm(Z)), q10 = quantile(Z, 0.1), q50 = median(Z),
          q90 = quantile(Z, 0.9), .groups = "drop"),
      by_age0 = tibble(j = block_j, bin = block_age0, Z = Z[first], s = s, ok = ok) %>%
        group_by(j, bin) %>%
        summarise(n = n(), meanQ = mean(pnorm(Z)), q50 = median(Z), q90 = quantile(Z, 0.9),
          slope50 = median(s[ok]), .groups = "drop"),
      slopes = tibble(j = block_j[ok], s = s[ok]) %>% group_by(j) %>%
        summarise(q10 = quantile(s, 0.1), q25 = quantile(s, 0.25), q50 = median(s),
          q75 = quantile(s, 0.75), q90 = quantile(s, 0.9), fast = mean(s > 0.1), .groups = "drop"),
      level = tibble(j = block_j, m = rowsum(Z, block)[, 1] / n_b) %>% group_by(j) %>%
        summarise(q10 = quantile(m, 0.1), q50 = median(m), q90 = quantile(m, 0.9), .groups = "drop"))
    if (!is.null(groups)) out$by_group <- map_dfr(gvars, function(g)
      tibble(j = block_j, bin = g_block[[g]], qb = qb, nb = n_b, z1 = Z[first], s = s, ok = ok, lev = lev) %>%
        filter(!is.na(bin)) %>% group_by(j, bin) %>%
        summarise(n = n(), meanQ = sum(qb) / sum(nb), q90 = quantile(z1, 0.9),
          slope50 = if (any(ok)) median(s[ok]) else NA_real_, level90 = quantile(lev, 0.9),
          .groups = "drop") %>%
        mutate(group = g, bin = as.character(bin)))
    out
  }
  # prior draw of the random effects (+ Brownian motion) at every visit; kb:
  # class of each block
  draw_prior_f <- function(kb) {
    re <- matrix(0, nblock, 2)
    for (j in seq_along(par)) {
      bj <- which(block_j == j); S <- par[[j]]$Sigma
      re[bj, seq_len(ncol(S))] <- par[[j]]$w[kb[bj]] *
        matrix(rnorm(length(bj) * ncol(S)), ncol = ncol(S)) %*% chol(S)
    }
    f <- re[block, 1] + re[block, 2] * long$age_r
    if (any_bm) f <- f + ave(rnorm(nrow(long)) * sw_obs * sqrt(dt), block, FUN = cumsum)
    f
  }
  sim <- function() {
    cls <- 1 + rowSums(runif(nrow(pi_mat)) > t(apply(pi_mat, 1, cumsum)))
    mu <- mu_k[cbind(seq_len(nrow(long)), cls[long$i])]
    kb <- cls[long$i[first]]
    f <- if (re_from == "prior") draw_prior_f(kb) else if (!any_bm) {
      kk <- cbind(seq_len(nblock), kb)
      u1 <- rnorm(nblock); u2 <- rnorm(nblock)
      re1 <- m1[kk] + l11[kk] * u1
      re2 <- m2[kk] + l21[kk] * u1 + l22[kk] * u2
      re1[block] + re2[block] * long$age_r
    } else {
      f_star <- draw_prior_f(kb)
      e_star <- rnorm(nrow(long), 0, sigma_obs)
      f_star + apply_H(resid_k[cbind(seq_len(nrow(long)), kb[block])] - f_star - e_star, kb)
    }
    mu + fixed_common + f + rnorm(nrow(long), 0, sigma_obs)
  }
  observed <- stats(long$Z)
  reps <- map(seq_len(n_rep), ~ stats(sim()))
  outcome_names <- c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory",
    "Executive function")[specs$outcome]
  map(set_names(names(observed)), function(part) list(
    observed = observed[[part]] %>% mutate(Outcome = outcome_names[j]),
    replicated = map_dfr(seq_along(reps), ~ mutate(reps[[.x]][[part]], draw = .x)) %>%
      mutate(Outcome = outcome_names[j])))
}

# Cached predictive checks for a design fit (designs/ppc/<design>_K<K>.RDS);
# path: the fit to use (defaults to the design's final fit)
design_ppc_cached <- function(id, K, path = design_fit_path(id, K), n_rep = 200) {
  out <- file.path(ppc_dir, paste0(id, "_K", K, ".RDS"))
  if (file.exists(out) && file.mtime(out) > file.mtime(path)) return(readRDS(out))
  dir.create(dirname(out), showWarnings = FALSE)
  res <- design_ppc(readRDS(path), parse_design(id), K, n_rep = n_rep)
  saveRDS(res, out)
  res
}
