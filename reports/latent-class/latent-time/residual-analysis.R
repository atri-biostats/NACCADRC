# Leave-one-outcome-out mismatch scores from an lctjm_v2 fit ----
#
# Run from reports/latent-class/latent-time/:
#   Rscript residual-analysis.R K sample
# e.g. Rscript residual-analysis.R 2 sub
#
# For every participant in the full data (all 8,776, whichever sample the
# model was fit to), and each outcome j they have:
#   1. Posterior over class k and time shift delta given the participant's
#      OTHER outcomes, with the model's population parameters fixed at their
#      posterior medians (delta integrated on a grid).
#   2. Predictive distribution of the participant's mean covariate-adjusted
#      level of outcome j, ebar_ij = mean(Y - X_obs beta_x[, j]):
#        given (k, delta): mean alpha[j,k] + beta_s[j,k] * (mean(t) + delta),
#                          variance tau_j^2 + sigma_j^2 / m;
#      mixed over the leave-outcome-out posterior of (k, delta).
#   3. z_ij = (ebar_ij - predictive mean) / predictive SD.
# z_ij > 0: outcome j is worse than the participant's other outcomes predict
# (e.g. hippocampal atrophy out of proportion to amyloid, tau, and
# cognition). Also saved: each participant's full-data posterior class
# probabilities and posterior mean delta.
#
# Output: fits/residuals_K<K>_<sample>.RDS (one row per participant x outcome).
# Population parameters are fixed at posterior medians, so parameter
# uncertainty is not propagated; the scores are for screening and
# description.

suppressMessages({
  library(cmdstanr)
  library(posterior)
  library(tidyverse)
})
args <- commandArgs(trailingOnly = TRUE)
K <- as.integer(args[1]); sample <- args[2]
fit <- readRDS(file.path("fits", sprintf("lctjm_K%d_%s.RDS", K, sample)))
sd <- readRDS(file.path("data", sprintf("standata_K%d_full.RDS", K)))
ids <- readRDS(file.path("data", sprintf("ids_K%d_full.RDS", K)))
outcomes <- c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory", "Executive function")

# posterior medians of the population parameters
med <- function(v) {
  s <- fit$summary(v, "median")
  idx <- str_match(s$variable, "\\[(.*)\\]")[, 2]
  if (all(is.na(idx))) return(s$median)
  ix <- do.call(rbind, lapply(strsplit(idx, ","), as.integer))
  out <- array(NA_real_, apply(ix, 2, max)); out[ix] <- s$median; out
}
alpha <- matrix(med("alpha"), sd$J, K); beta_s <- matrix(med("beta_s"), sd$J, K)
beta_x <- matrix(med("beta_x"), sd$P, sd$J)
gamma <- if (K > 1) matrix(med("gamma"), sd$P_pi, K - 1) else NULL
sigma_delta <- med("sigma_delta"); sigma_y <- med("sigma_y"); tau <- med("tau")

log_pi <- if (K == 1) matrix(0, sd$N, 1) else {
  eta <- cbind(sd$X_pi %*% gamma, 0); eta - log(rowSums(exp(eta)))
}
grid <- seq(-4.5, 4.5, by = 0.5 / sigma_delta) * sigma_delta  # +-4.5 SD, 0.5-year steps
log_prior_delta <- dnorm(grid, 0, sigma_delta, log = TRUE)
G <- length(grid)

# block log likelihood on the delta grid (G x K), random intercept integrated
block_ll <- function(e, t, j) {
  m <- length(e); s2 <- sigma_y[j]^2; t2 <- tau[j]^2; d <- s2 + m * t2
  sapply(seq_len(K), function(k) {
    a <- e - alpha[j, k] - beta_s[j, k] * t       # residual at delta = 0
    A <- sum(a); B <- sum(a^2); b <- beta_s[j, k]
    sum_r <- A - m * b * grid
    sum_r2 <- B - 2 * b * grid * A + m * b^2 * grid^2
    -0.5 * (m * log(2 * pi) + (m - 1) * log(s2) + log(d) + (sum_r2 - t2 / d * sum_r^2) / s2)
  })
}
logsumexp <- function(x) { mx <- max(x); mx + log(sum(exp(x - mx))) }

e_all <- sd$Y - rowSums(sd$X_obs * t(beta_x[, sd$outcome]))
res <- vector("list", sd$N); post <- vector("list", sd$N)
for (i in seq_len(sd$N)) {
  bl <- sd$subj_block_start[i]:sd$subj_block_end[i]
  info <- lapply(bl, function(b) {
    n <- sd$block_start[b]:sd$block_end[b]
    list(j = sd$outcome[n[1]], e = e_all[n], t = sd$t[n])
  })
  lls <- lapply(info, function(x) block_ll(x$e, x$t, x$j))
  base <- outer(log_prior_delta, log_pi[i, ], "+")           # G x K
  total <- base + Reduce(`+`, lls)
  w_full <- exp(total - logsumexp(total))
  post[[i]] <- tibble(id = ids[i], delta_mean = sum(w_full * grid),
    !!!setNames(as.list(colSums(w_full)), paste0("p", seq_len(K))))
  res[[i]] <- map_dfr(seq_along(info), function(q) {
    x <- info[[q]]; j <- x$j; m <- length(x$e)
    if (length(info) == 1) return(NULL)                      # nothing to predict from
    loo_tot <- total - lls[[q]]
    w <- exp(loo_tot - logsumexp(loo_tot))
    mu <- sapply(seq_len(K), function(k) alpha[j, k] + beta_s[j, k] * (mean(x$t) + grid))
    v <- tau[j]^2 + sigma_y[j]^2 / m
    pm <- sum(w * mu); pv <- sum(w * (v + mu^2)) - pm^2
    tibble(id = ids[i], outcome = outcomes[j], m = m, ebar = mean(x$e),
      pred_mean = pm, pred_sd = sqrt(pv), z = (mean(x$e) - pm) / sqrt(pv))
  })
}
res <- bind_rows(res) %>% left_join(bind_rows(post), by = "id")
saveRDS(res, file.path("fits", sprintf("residuals_K%d_%s.RDS", K, sample)))
message(sprintf("K = %d (%s fit): %d participant-outcome scores for %d participants",
  K, sample, nrow(res), n_distinct(res$id)))
print(res %>% group_by(outcome) %>%
  summarise(n = n(), mean_z = mean(z), sd_z = sd(z), pct_above_2 = 100 * mean(z > 2),
    pct_below_minus2 = 100 * mean(z < -2)), width = 120)
