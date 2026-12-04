# Posterior predictive checks for an lctjm_v2 fit ----
#
# Run from reports/latent-class/latent-time/:
#   Rscript ppc.R K sample [n_draws]
# e.g. Rscript ppc.R 3 full 200
#
# Replicated data sets are simulated from the posterior for the participants,
# ages, covariates, and visit pattern of the fitted sample. Each replicate
# draws new latent quantities for every participant (a "mixed" replicate):
#   class c_i ~ Categorical(pi_i)      from their APOE group
#   delta_i   ~ N(0, sigma_delta)
#   u_ij      ~ N(0, tau_j)            per participant and outcome
#   Y_rep     = alpha[j, c] + beta_s[j, c] (t + delta_i) + x beta_x[, j] + u_ij + e,
#               e ~ N(0, sigma_j)
# so the check asks whether the model regenerates the data's distributions
# without knowing anyone's class or time shift.
#
# Statistics, per outcome, for the observed and each replicated data set:
#   - by 5-year age bin: mean of Z and of Q = Phi(Z), and 10th, 50th, 90th
#     percentiles of Z;
#   - within-person annualized change (OLS slope of Z on age, participants
#     with 2+ observations of the outcome spanning at least 1 year):
#     10th, 25th, 50th, 75th, 90th percentiles and the share declining
#     faster than 0.1 Z/year;
#   - participant-level means of Z (first-to-last observations averaged):
#     10th, 50th, 90th percentiles.
# Saves fits/ppc_K<K>_<sample>.RDS.

suppressMessages({
  library(cmdstanr)
  library(posterior)
  library(tidyverse)
})
args <- commandArgs(trailingOnly = TRUE)
K <- as.integer(args[1]); sample <- args[2]
n_draws <- if (length(args) > 2) as.integer(args[3]) else 200
set.seed(20261106)
outcomes <- c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory", "Executive function")

fit <- readRDS(file.path("fits", sprintf("lctjm_K%d_%s.RDS", K, sample)))
sd <- readRDS(file.path("data", sprintf("standata_K%d_%s.RDS", K, sample)))
dm <- as_draws_matrix(fit$draws(c("alpha", "beta_s", "beta_x", "gamma", "sigma_delta", "sigma_y", "tau")))
dm <- dm[sample(ndraws(dm), n_draws), ]

# observation-level indices
n_per_block <- sd$block_end - sd$block_start + 1
block_of_obs <- rep(seq_len(sd$Nblock), n_per_block)
subj_of_block <- rep(seq_len(sd$N), sd$subj_block_end - sd$subj_block_start + 1)
subj_of_obs <- subj_of_block[block_of_obs]
age <- sd$t + 70
j_obs <- sd$outcome
bin <- cut(age, seq(40, 105, by = 5), right = FALSE)

# within-person slopes: blocks with 2+ observations spanning >= 1 year
t_bar <- rowsum(sd$t, block_of_obs)[, 1] / n_per_block
tc <- sd$t - t_bar[block_of_obs]
Stt <- rowsum(tc^2, block_of_obs)[, 1]
span <- tapply(sd$t, block_of_obs, function(x) diff(range(x)))
slope_ok <- n_per_block >= 2 & span >= 1
j_block <- sd$outcome[sd$block_start]

stats_one <- function(Y) {
  by_age <- tibble(j = j_obs, bin = bin, Y = Y) %>% filter(!is.na(bin)) %>%
    group_by(j, bin) %>%
    summarise(n = n(), mean = mean(Y), meanQ = mean(pnorm(Y)), q10 = quantile(Y, 0.1),
      q50 = median(Y), q90 = quantile(Y, 0.9), .groups = "drop")
  slope <- rowsum(tc * Y, block_of_obs)[, 1] / Stt
  slopes <- tibble(j = j_block[slope_ok], s = slope[slope_ok]) %>% group_by(j) %>%
    summarise(n = n(), q10 = quantile(s, 0.1), q25 = quantile(s, 0.25), q50 = median(s),
      q75 = quantile(s, 0.75), q90 = quantile(s, 0.9), fast = mean(s > 0.1), .groups = "drop")
  level <- tibble(j = j_block, m = rowsum(Y, block_of_obs)[, 1] / n_per_block) %>% group_by(j) %>%
    summarise(q10 = quantile(m, 0.1), q50 = median(m), q90 = quantile(m, 0.9), .groups = "drop")
  list(by_age = by_age, slopes = slopes, level = level)
}

col <- function(name) dm[, grep(paste0("^", name, "\\["), colnames(dm)), drop = FALSE]
replicate_one <- function(d) {
  alpha <- matrix(col("alpha")[d, ], sd$J, K); beta_s <- matrix(col("beta_s")[d, ], sd$J, K)
  beta_x <- matrix(col("beta_x")[d, ], sd$P, sd$J)
  sigma_y <- col("sigma_y")[d, ]; tau <- col("tau")[d, ]; sigma_delta <- dm[d, "sigma_delta"]
  if (K > 1) {
    gamma <- matrix(col("gamma")[d, ], sd$P_pi, K - 1)
    eta <- cbind(sd$X_pi %*% gamma, 0); p <- exp(eta - apply(eta, 1, max)); p <- p / rowSums(p)
    # class by inverse CDF on each participant's prior class probabilities
    cp <- t(apply(p, 1, cumsum)); cls <- 1 + rowSums(runif(sd$N) > cp)
  } else cls <- rep(1L, sd$N)
  delta <- rnorm(sd$N, 0, sigma_delta)
  u <- rnorm(sd$Nblock, 0, tau[j_block])
  c_obs <- cls[subj_of_obs]
  mu <- alpha[cbind(j_obs, c_obs)] + beta_s[cbind(j_obs, c_obs)] * (sd$t + delta[subj_of_obs]) +
    rowSums(sd$X_obs * t(beta_x[, j_obs]))
  mu + u[block_of_obs] + rnorm(sd$Nobs, 0, sigma_y[j_obs])
}

t0 <- Sys.time()
observed <- stats_one(sd$Y)
reps <- map(seq_len(n_draws), function(d) stats_one(replicate_one(d)))
bind_reps <- function(part) map_dfr(seq_along(reps), ~ mutate(reps[[.x]][[part]], draw = .x))
out <- map(set_names(c("by_age", "slopes", "level")), function(part) list(
  observed = observed[[part]] %>% mutate(Outcome = outcomes[j]),
  replicated = bind_reps(part) %>% mutate(Outcome = outcomes[j])))
saveRDS(out, file.path("fits", sprintf("ppc_K%d_%s.RDS", K, sample)))
message(sprintf("K = %d, %s: %d replicated data sets in %s", K, sample, n_draws,
  format(round(Sys.time() - t0, 1))))

# quick summary: observed statistic and its posterior predictive p-value
pp <- function(part, stat) {
  inner_join(out[[part]]$observed %>% select(any_of(c("j", "bin")), obs = all_of(stat)),
    out[[part]]$replicated %>% select(any_of(c("j", "bin", "draw")), rep = all_of(stat)),
    by = intersect(c("j", "bin"), names(out[[part]]$observed))) %>%
    group_by(across(any_of(c("j", "bin")))) %>%
    summarise(obs = first(obs), rep_med = median(rep), p = mean(rep >= obs), .groups = "drop") %>%
    mutate(Outcome = outcomes[j], stat = stat)
}
print(bind_rows(map(c("q10", "q50", "q90", "fast"), ~ pp("slopes", .x))) %>%
  select(Outcome, stat, obs, rep_med, p), n = Inf)
