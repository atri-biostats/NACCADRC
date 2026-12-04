# Prepare data, priors, and initial values for lctjm_v2.stan ----
#
# Run from reports/latent-class/latent-time/:
#   Rscript prep-data.R          # K = 1 to 4
#   Rscript prep-data.R 3        # one K
#
# For each K, writes to data/:
#   standata_K<K>_full.RDS   all participants
#   standata_K<K>_sub.RDS    development subsample: the same participants for
#                            every K (stratified by the mpjlcmm K = 4 classes),
#                            so LOO can compare K
#   inits_K<K>_full.RDS, inits_K<K>_sub.RDS   one list per chain
#   ids_K<K>_full.RDS, ids_K<K>_sub.RDS       participant id for each row of the
#                                             Stan data (Stan index i <-> id)
#
# Uses the same data and severity scale as the mpjlcmm analysis in the parent
# folder (wide_qz from lcmm-clariti-model-comparison.qmd), and its converged
# K-class fit (../fits/mpjlcmm_K<K>.RDS) to center the class-specific priors
# and initialize the chains. Class k in the Stan model starts as mpjlcmm
# class k; class membership itself is not fixed (it is integrated out).

suppressMessages({
  library(tidyverse)
})

args <- commandArgs(trailingOnly = TRUE)
Ks <- if (length(args)) as.integer(args) else 1:4
n_chains <- 4
n_sub <- 1500          # development subsample size
min_per_class <- 150   # ... with at least this many per mpjlcmm class
ref_age <- 70          # t = age - ref_age; alpha[j, k] is class k's level at ref_age
set.seed(20261025)

# Shared setup from the mpjlcmm analysis (run from the parent folder, where
# its data and fits live) ----
here <- getwd()
setwd("..")
qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
mpj <- map(set_names(Ks), ~ readRDS(file.path("fits", sprintf("mpjlcmm_K%d.RDS", .x))))
strata_fit <- readRDS(file.path("fits", "mpjlcmm_K4.RDS"))
setwd(here)
dir.create("data", showWarnings = FALSE)

J <- nrow(outcome_specs)
outcome_names <- c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory",
  "Executive function")[outcome_specs$outcome]
educ_mean <- mean(wide_qz$EDUC)

# Long data, one row per observation, sorted by participant, outcome, age.
# Built from wide_qz so the retest indicators match the mpjlcmm fits.
long <- wide_qz %>%
  select(id, age, SEX, EDUC, APOE_group, retest4, retest5, all_of(outcome_specs$y)) %>%
  pivot_longer(all_of(outcome_specs$y), names_to = "y", values_to = "Y") %>%
  filter(!is.na(Y)) %>%
  mutate(
    j = match(y, outcome_specs$y),
    t = age - ref_age,
    female = as.numeric(SEX == "Female"),
    educ_c = EDUC - educ_mean,
    retest = case_when(y == "Z4" ~ retest4, y == "Z5" ~ retest5, TRUE ~ 0)) %>%
  arrange(id, j, age)
x_cols <- c("female", "educ_c", "retest")

# Stan data for a set of participants ----
make_standata <- function(long, ids, K, priors) {
  d <- long %>% filter(id %in% ids) %>% mutate(i = match(id, ids)) %>% arrange(i, j, age)
  blocks <- d %>% mutate(n = row_number()) %>%
    group_by(i, j) %>% summarise(start = min(n), end = max(n), .groups = "drop") %>%
    arrange(i, j) %>% mutate(b = row_number())
  subj <- blocks %>% group_by(i) %>% summarise(start = min(b), end = max(b), .groups = "drop")
  stopifnot(nrow(subj) == length(ids), all(subj$i == seq_along(ids)))
  person <- wide_qz %>% distinct(id, APOE_group) %>% slice(match(ids, id))
  X_pi <- model.matrix(~ APOE_group, person)
  c(list(
    N = length(ids), J = J, K = K, Nobs = nrow(d), Nblock = nrow(blocks),
    P = length(x_cols), P_pi = ncol(X_pi),
    Y = d$Y, t = d$t, outcome = d$j, X_obs = as.matrix(d[, x_cols]),
    block_start = blocks$start, block_end = blocks$end,
    subj_block_start = subj$start, subj_block_end = subj$end,
    X_pi = unname(X_pi),
    grainsize = max(1L, length(ids) %/% 100L), save_subject_gq = 1L),
    priors)
}

# Priors and initial values from the mpjlcmm fit ----
# Each class's mpjlcmm trajectory (male, mean education, first assessment) is
# approximated by a straight line in age over the class's 5th-95th percentile
# of observed ages: its value at ref_age gives alpha_mean[j, k] and its slope
# beta_s_mean[j, k] (floored at a small positive value, since slopes are
# nonnegative in the Stan model).
mpjlcmm_priors <- function(fit, K) {
  b <- fit$best; nb <- names(b)
  cls <- if (K == 1) rep(1L, nrow(fit$pprob)) else fit$pprob$class
  classes <- tibble(id = fit$pprob$id, k = cls)
  starts <- which(nb == if (K == 1) "intercept" else "intercept class1")
  if (K > 1) starts <- starts[-1]              # first is class membership
  ends <- c(starts[-1] - 1, length(b))
  ranges <- long %>% inner_join(classes, by = "id") %>% group_by(k) %>%
    summarise(lo = quantile(age, 0.05), hi = quantile(age, 0.95), .groups = "drop")
  alpha_mean <- beta_s_mean <- matrix(0, J, K)
  beta_x_mean <- matrix(0, length(x_cols), J, dimnames = list(x_cols, outcome_specs$y))
  sigma_y <- tau <- numeric(J)
  for (j in seq_len(J)) {
    p <- b[starts[j]:ends[j]]; pn <- names(p)
    beta_x_mean["female", j] <- p["SEXFemale"]
    beta_x_mean["educ_c", j] <- p["EDUC"]
    rt <- grep("^retest", pn, value = TRUE)
    if (length(rt)) beta_x_mean["retest", j] <- p[rt]
    sigma_y[j] <- abs(p["stderr"])
    tau[j] <- sqrt(p[grepl("^varcov", pn)][1])
    for (k in seq_len(K)) {
      sfx <- if (K == 1) "" else paste0(" class", k)
      ages <- seq(ranges$lo[k], ranges$hi[k], length.out = 50)
      B <- predict(age_basis$ns2, ages - age_center)
      z <- p[paste0("intercept", sfx)] + B[, 1] * p[paste0("ns2_1", sfx)] +
        B[, 2] * p[paste0("ns2_2", sfx)] + p["EDUC"] * educ_mean
      line <- coef(lm(z ~ I(ages - ref_age)))
      alpha_mean[j, k] <- line[1]
      beta_s_mean[j, k] <- max(line[2], 0.005)
    }
  }
  gamma_mean <- if (K == 1) matrix(0, 4, 0) else
    sapply(seq_len(K - 1), function(k) b[grepl(paste0(" class", k, "$"), nb)][1:4])
  list(
    priors = list(
      alpha_mean = alpha_mean, alpha_sd = 0.5,
      beta_s_mean = beta_s_mean, beta_s_sd = 0.05,
      beta_x_mean = unname(beta_x_mean), beta_x_sd = 0.25,
      gamma_mean = unname(gamma_mean), gamma_sd = 1,
      sigma_delta_scale = 10, sigma_y_scale = 1, tau_scale = 1),
    sigma_y = sigma_y, tau = tau, classes = classes)
}

make_inits <- function(pr, N, K) {
  map(seq_len(n_chains), function(ch) list(
    alpha = pr$priors$alpha_mean + matrix(rnorm(J * K, 0, 0.05), J, K),
    beta_s = pmax(pr$priors$beta_s_mean * exp(rnorm(J * K, 0, 0.1)), 0.005),
    beta_x = pr$priors$beta_x_mean,
    gamma = pr$priors$gamma_mean,
    sigma_delta = 3,
    delta_raw = rnorm(N, 0, 0.1),
    sigma_y = pmax(pr$sigma_y, 0.05),
    tau = pmax(pr$tau, 0.05)))
}

# Development subsample, the same for every K: stratified by the mpjlcmm
# K = 4 modal classes, proportional with at least min_per_class per class.
strata <- tibble(id = strata_fit$pprob$id, k = strata_fit$pprob$class)
sizes <- count(strata, k) %>%
  mutate(take = pmin(n, pmax(min_per_class, round(n_sub * n / sum(n)))))
ids_sub <- strata %>% inner_join(sizes, by = "k") %>% group_by(k) %>%
  group_modify(~ slice_sample(.x, n = first(.x$take))) %>% ungroup() %>%
  pull(id) %>% sort()
ids_full <- sort(unique(long$id))

for (K in Ks) {
  pr <- mpjlcmm_priors(mpj[[as.character(K)]], K)
  for (sample in c("full", "sub")) {
    ids <- if (sample == "full") ids_full else ids_sub
    sd <- make_standata(long, ids, K, pr$priors)
    saveRDS(sd, file.path("data", sprintf("standata_K%d_%s.RDS", K, sample)))
    saveRDS(make_inits(pr, length(ids), K), file.path("data", sprintf("inits_K%d_%s.RDS", K, sample)))
    saveRDS(ids, file.path("data", sprintf("ids_K%d_%s.RDS", K, sample)))
    message(sprintf("K = %d, %s: N = %d, Nobs = %d, Nblock = %d", K, sample, sd$N, sd$Nobs, sd$Nblock))
  }
  message("K = ", K, " prior means: alpha (rows = outcomes, cols = classes)")
  print(round(pr$priors$alpha_mean, 2))
  message("beta_s (Z per year)")
  print(round(pr$priors$beta_s_mean, 3))
}
