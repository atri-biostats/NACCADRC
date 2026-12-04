# Dropout-aware predictive checks for lcjm_dropout fits ----
#
# Run from reports/latent-class/designs/joint-dropout/ after fitting:
#   Rscript ppc-dropout.R <sample> [n_rep] [M]        # e.g. Rscript ppc-dropout.R sub 200 20
# Uses whichever of fits/lcjm_{none,none_int,class,class_int,re}_<sample>.RDS exist; writes
# fits/ppc_<sample>.RDS and prints a summary.
#
# Each replicate uses one posterior draw of the model parameters (not of the
# participants' random effects or classes, which are conditioned on their
# outcome data and would make the check nearly circular). For every
# participant, a class c and random effects b are drawn in one of two ways:
#   prior    c from the membership model (APOE, age at entry), b from the
#            random-effect distribution: ignores the participant's dropout
#            (the current mpjlcmm checks)
#   dropout  draws from p(c, b | the participant's observed dropout outcome):
#            M candidates (c, b) from the prior, weighted by their dropout
#            likelihood (interval-censored, exact, or censored), one resampled
#            (sampling importance resampling); only for fits with a dropout
#            part
# Outcomes are then simulated at the participant's observed assessments.
# If dropout explains the link between cognitive level and length of
# follow-up, the dropout draws reproduce the observed statistics by
# follow-up group where the prior draws do not.
#
# Statistics per outcome, for the observed data and each replicate (as in
# designs/ppc-design.R): by 5-year bin of age; within-person slopes;
# participant mean level; and by participant group (data/ppc-groups.RDS: number of
# cognitive tests, years of follow-up, last diagnosis, dementia and testing,
# clinical follow-up outcome): mean Q, 90th percentile of the first
# observation, median slope, 90th percentile of participant mean level.

suppressMessages({
  library(tidyverse)
  library(posterior)
})
args <- commandArgs(trailingOnly = TRUE)
sample <- args[1]
n_rep <- if (length(args) >= 2) as.integer(args[2]) else 200
M <- if (length(args) >= 3) as.integer(args[3]) else 20
set.seed(20261109)

sd <- readRDS(file.path("data", sprintf("standata_%s.RDS", sample)))
ids <- readRDS(file.path("data", sprintf("ids_%s.RDS", sample)))
ref <- readRDS(file.path("data", "lcmm_ref.RDS"))
groups <- readRDS(file.path("data", "ppc-groups.RDS"))
# entry cohort by date of entry and UDS version then in use (neuropsychological
# battery changed with UDS v3, March 2015)
entry_dates <- with(readRDS(file.path("data", "dropout.RDS")), tibble(id, date = BIRTHDATE + entry * 365.25))
groups$`Entry cohort` <- as.character(cut(entry_dates$date[match(groups$id, entry_dates$id)],
  as.Date(c("1900-01-01", "2008-01-01", "2015-03-01", "2020-01-01", "2100-01-01")), right = FALSE,
  labels = c("<2008 (UDS1)", "2008-Feb 2015 (UDS2)", "Mar 2015-2019 (UDS3)", "2020+ (UDS3)")))
source("link-data.R")
paths <- set_names(file.path("fits", sprintf("lcjm_%s_%s.RDS", links, sample)), links)
paths <- paths[file.exists(paths)]
stopifnot(length(paths) > 0)
N <- sd$N; J <- sd$J; K <- sd$K; S <- sd$S; Q <- sd$Q
outcome_names <- c(Z1 = "Hippocampal atrophy", Z2 = "Amyloid PET", Z3 = "Tau PET", Z4 = "Memory",
  Z5 = "Executive function")[ref$outcomes]

# observation bookkeeping ----
obs_i <- rep(seq_len(N), sd$subj_block_end - sd$subj_block_start + 1)  # block -> participant
n_b <- sd$block_end - sd$block_start + 1
block <- rep(seq_len(sd$Nblock), n_b)                                    # observation -> block
i_obs <- obs_i[block]
j_obs <- sd$outcome
block_j <- sd$outcome[sd$block_start]
block_i <- obs_i
first <- sd$block_start
age <- sd$age_c + ref$age_center
ac <- age - (rowsum(age, block)[, 1] / n_b)[block]
Saa <- rowsum(ac^2, block)[, 1]
span <- tapply(age, block, function(x) diff(range(x)))
ok <- n_b >= 2 & span >= 1
bin <- cut(age, seq(40, 105, by = 5), right = FALSE)
g_block <- groups[match(ids[block_i], groups$id), setdiff(names(groups), "id"), drop = FALSE]

stats <- function(Z) {
  s <- rowsum(ac * Z, block)[, 1] / Saa
  lev <- rowsum(Z, block)[, 1] / n_b
  qb <- rowsum(pnorm(Z), block)[, 1]
  list(
    by_age = tibble(j = j_obs, bin = bin, Z = Z) %>% filter(!is.na(bin)) %>% group_by(j, bin) %>%
      summarise(n = n(), meanQ = mean(pnorm(Z)), q10 = quantile(Z, 0.1), q50 = median(Z),
        q90 = quantile(Z, 0.9), .groups = "drop") %>% mutate(bin = as.character(bin)),
    slopes = tibble(j = block_j[ok], s = s[ok]) %>% group_by(j) %>%
      summarise(q10 = quantile(s, 0.1), q50 = median(s), q90 = quantile(s, 0.9),
        fast = mean(s > 0.1), .groups = "drop"),
    level = tibble(j = block_j, m = lev) %>% group_by(j) %>%
      summarise(q10 = quantile(m, 0.1), q50 = median(m), q90 = quantile(m, 0.9), .groups = "drop"),
    by_group = map_dfr(names(g_block), function(g)
      tibble(j = block_j, bin = g_block[[g]], qb = qb, nb = n_b, z1 = Z[first], s = s, ok = ok, lev = lev) %>%
        filter(!is.na(bin)) %>% group_by(j, bin) %>%
        summarise(n = n(), meanQ = sum(qb) / sum(nb), q90 = quantile(z1, 0.9),
          slope50 = if (any(ok)) median(s[ok]) else NA_real_, level90 = quantile(lev, 0.9),
          .groups = "drop") %>%
        mutate(group = g, bin = as.character(bin))))
}

# parameters of one posterior draw ----
draw_pars <- function(dr, d) {
  v <- function(var) {
    x <- dr[d, grepl(paste0("^", var, "\\["), colnames(dr))]
    setNames(as.numeric(x), colnames(dr)[grepl(paste0("^", var, "\\["), colnames(dr))])
  }
  th <- v("theta")
  theta <- array(0, c(J, K, Q))
  for (j in seq_len(J)) for (k in seq_len(K)) for (q in seq_len(Q))
    theta[j, k, q] <- th[sprintf("theta[%d,%d,%d]", j, k, q)]
  bx <- v("beta_x"); gm <- v("gamma")
  list(theta = theta,
    beta_x = matrix(bx[sprintf("beta_x[%d,%d]", rep(seq_len(sd$P), J), rep(seq_len(J), each = sd$P))], sd$P, J),
    gamma = matrix(gm[sprintf("gamma[%d,%d]", rep(seq_len(sd$P_pi), K - 1), rep(seq_len(K - 1), each = sd$P_pi))],
      sd$P_pi, K - 1),
    sigma_y = v("sigma_y")[sprintf("sigma_y[%d]", seq_len(J))],
    sd_int = v("sd_int")[sprintf("sd_int[%d]", seq_len(J))],
    sd_slp = v("sd_slp")[sprintf("sd_slp[%d]", seq_len(S))],
    rho = v("rho")[sprintf("rho[%d]", seq_len(S))],
    log_lambda = if (any(grepl("^log_lambda", colnames(dr)))) v("log_lambda")[sprintf("log_lambda[%d]", seq_len(K))],
    log_rho = if (any(grepl("^log_rho", colnames(dr)))) v("log_rho")[sprintf("log_rho[%d]", seq_len(K))],
    beta_w = if (any(grepl("^beta_w", colnames(dr)))) v("beta_w")[sprintf("beta_w[%d]", seq_len(sd$P_w))],
    alpha = if (any(grepl("^alpha", colnames(dr)))) v("alpha")[sprintf("alpha[%d]", seq_len(sl$A))] else rep(0, sl$A))
}

# draw (class, random effects) per participant ----
# z: standardized random effects (J intercepts, then S slopes); returns
# class, b0 (N x J), b1 (N x J)
re_from_z <- function(z, p) {
  b0 <- sweep(z[, seq_len(J), drop = FALSE], 2, p$sd_int, `*`)
  b1 <- matrix(0, nrow(z), J); bstd <- matrix(0, nrow(z), S)
  for (j in seq_len(J)) if (sd$slope_index[j]) {
    s <- sd$slope_index[j]
    bstd[, s] <- p$rho[s] * z[, j] + sqrt(1 - p$rho[s]^2) * z[, J + s]
    b1[, j] <- p$sd_slp[s] * bstd[, s]
  }
  list(b0 = b0, b1 = b1, bstd = bstd)
}
memb_probs <- function(p) {
  eta <- cbind(sd$X_pi %*% p$gamma, 0)
  e <- exp(eta - apply(eta, 1, max)); e / rowSums(e)
}
# sl: the Stan data of the fit's link (link_data), set per fit below.
# assoc_type 0: standardized intercepts and slopes; 1: current value of the
# deviation, log hazard eta + B t (cumulative hazard by Gauss-Legendre, as in
# the Stan model); 2: deviation at entry and slope (raw units); 3: absolute
# value at entry (class curve and covariates at entry + deviation)
dropout_loglik <- function(p, cls, z, re, idx) {
  eta <- drop(sl$W[idx, , drop = FALSE] %*% p$beta_w)
  B <- 0
  a0 <- sl$age0_c[idx]
  for (a in seq_len(sl$A)) {
    j <- sl$assoc_outcome[a]
    if (sl$assoc_type == 0) {
      eta <- eta + p$alpha[a] * (if (sl$assoc_slope[a]) re$bstd[, sl$slope_index[j]] else z[, j])
    } else if (sl$assoc_type == 2 && sl$assoc_slope[a]) {
      eta <- eta + p$alpha[a] * re$b1[, j]
    } else {
      eta <- eta + p$alpha[a] * (re$b0[, j] + re$b1[, j] * a0)
      if (sl$assoc_type == 1) B <- B + p$alpha[a] * re$b1[, j]
      if (sl$assoc_type == 3)
        eta <- eta + p$alpha[a] * (rowSums(sl$X_shape0[idx, , drop = FALSE] * p$theta[j, cls, ]) +
          drop(sl$X_obs0[idx, , drop = FALSE] %*% p$beta_x[, j]))
    }
  }
  ll <- p$log_lambda[cls] + eta; rw <- exp(p$log_rho[cls])
  T <- sl$T[idx]; T_lo <- sl$T_lo[idx]; ev <- sl$event[idx]
  cumhaz <- function(t) {
    acc <- 0
    for (g in seq_along(sl$gl_u)) acc <- acc + sl$gl_w[g] * exp(B * t * sl$gl_u[g]^(1 / rw))
    exp(ll) * t^rw * acc
  }
  H <- cumhaz(T)
  H_lo <- ifelse(T_lo > 0, cumhaz(T_lo), 0)
  case_when(ev == 0 ~ -H,
    ev == 2 ~ ll + log(rw) + (rw - 1) * log(T) + B * T - H,
    TRUE ~ -H_lo + log(-expm1(H_lo - H)))
}
draw_latent <- function(p, mode) {
  pi_m <- memb_probs(p)
  m <- if (mode == "prior") 1 else M
  idx <- rep(seq_len(N), each = m)
  u <- runif(length(idx))
  cls <- 1 + rowSums(u > t(apply(pi_m[idx, , drop = FALSE], 1, cumsum)))
  z <- matrix(rnorm(length(idx) * (J + S)), length(idx))
  re <- re_from_z(z, p)
  if (mode == "dropout") {
    lw <- dropout_loglik(p, cls, z, re, idx)
    w <- exp(lw - ave(lw, idx, FUN = max))
    pick <- vapply(split(seq_along(idx), idx), function(r) r[sample.int(length(r), 1, prob = w[r])], integer(1))
    cls <- cls[pick]; re <- list(b0 = re$b0[pick, , drop = FALSE], b1 = re$b1[pick, , drop = FALSE])
  }
  list(cls = cls, b0 = re$b0, b1 = re$b1)
}
simulate <- function(p, lat) {
  c_obs <- lat$cls[i_obs]
  mu <- numeric(sd$Nobs)
  for (j in seq_len(J)) {
    r <- which(j_obs == j)
    mu[r] <- rowSums(sd$X_shape[r, , drop = FALSE] * p$theta[j, c_obs[r], ]) +
      drop(sd$X_obs[r, , drop = FALSE] %*% p$beta_x[, j])
  }
  mu + lat$b0[cbind(i_obs, j_obs)] + lat$b1[cbind(i_obs, j_obs)] * sd$age_c +
    rnorm(sd$Nobs, 0, p$sigma_y[j_obs])
}

# run ----
observed <- stats(sd$Y)
label <- function(x) x %>% mutate(Outcome = outcome_names[j])
res <- list(observed = map(observed, label), replicated = list())
for (nm in names(paths)) {
  sl <- link_data(sd, nm, sample)
  f <- readRDS(paths[[nm]])
  dr <- as_draws_matrix(f$draws)
  draws <- sample.int(nrow(dr), n_rep, replace = nrow(dr) < n_rep)
  modes <- if (link_base(nm) == "none") "prior" else c("prior", "dropout")
  for (mode in modes) {
    t0 <- Sys.time()
    reps <- map(seq_len(n_rep), function(r) {
      p <- draw_pars(dr, draws[r])
      stats(simulate(p, draw_latent(p, mode)))
    })
    key <- paste(nm, mode)
    res$replicated[[key]] <- map(set_names(names(observed)), function(part)
      map_dfr(seq_along(reps), ~ mutate(reps[[.x]][[part]], draw = .x)) %>% label())
    message(sprintf("%s: %d replicates in %s", key, n_rep, format(round(Sys.time() - t0, 1))))
  }
}
saveRDS(res, file.path("fits", sprintf("ppc_%s.RDS", sample)))

# summary ----
cmp <- function(part, stats_, keys) imap_dfr(res$replicated, function(rp, key) {
  o <- res$observed[[part]]; if ("n" %in% names(o)) o <- filter(o, n >= 30)
  r <- rp[[part]] %>% pivot_longer(all_of(stats_), names_to = "stat") %>% filter(!is.na(value)) %>%
    group_by(across(all_of(c(keys, "stat")))) %>%
    summarise(m = mean(value), s = sd(value), lo = quantile(value, .025), hi = quantile(value, .975), .groups = "drop")
  o %>% pivot_longer(all_of(stats_), names_to = "stat", values_to = "obs") %>% inner_join(r, by = c(keys, "stat")) %>%
    mutate(z = (obs - m) / s, outside = obs < lo | obs > hi, run = key, part = part)
})
all <- bind_rows(
  cmp("by_age", c("q10", "q50", "q90", "meanQ"), c("Outcome", "bin")),
  cmp("slopes", c("q10", "q50", "q90", "fast"), "Outcome"),
  cmp("level", c("q10", "q50", "q90"), "Outcome"),
  cmp("by_group", c("meanQ", "q90", "slope50", "level90"), c("Outcome", "group", "bin")))
options(width = 200)
cat("\nOutside the 95% predictive interval / statistics [RMS standardized discrepancy]\n")
print(all %>% group_by(run, part) %>%
  summarise(cell = sprintf("%d/%d [%.1f]", sum(outside), n(), sqrt(mean(z^2))), .groups = "drop") %>%
  pivot_wider(names_from = part, values_from = cell) %>% as.data.frame())
cat("\nCognition by group: mean Q observed / replicated (z)\n")
for (o in c("Memory", "Executive function")) {
  cat("\n", o, "\n")
  print(all %>% filter(part == "by_group", stat == "meanQ", Outcome == o) %>%
    mutate(cell = sprintf("%.2f/%.2f (%+.0f)", obs, m, z)) %>%
    select(group, bin, run, cell) %>% pivot_wider(names_from = run, values_from = cell) %>%
    as.data.frame(), row.names = FALSE, right = FALSE)
}
