# Compare lcjm_dropout fits with the mpjlcmm fit and with each other ----
#
# Run from reports/latent-class/designs/joint-dropout/:
#   Rscript compare-fits.R <sample>        # sub or full
# Uses whichever of fits/lcjm_{none,none_int,class,class_int,re}_<sample>.RDS exist.
#
#   1. Validation (link = none, none_int): posterior means against the mpjlcmm
#      estimates (data/lcmm_ref.RDS), and modal class agreement.
#   2. Dropout: hazard parameters; association alpha (log hazard ratio per SD
#      of the random effect) with 95% intervals.
#   3. Effect on the classes: class sizes, modal class agreement with the
#      mpjlcmm classes, and the largest difference in each class trajectory
#      (severity quantile scale, ages 55-90) between each fit and link = none.
#   4. Label switching: class-specific parameters by chain.

suppressMessages({
  library(tidyverse)
  library(posterior)
  library(splines)
})
sample <- commandArgs(trailingOnly = TRUE)[1]
# reference: the mpjlcmm fit on the same participants if available
# (fit-lcmm-sub.R writes data/lcmm_ref_sub.RDS), else the full-data fit
ref_path <- file.path("data", sprintf("lcmm_ref_%s.RDS", sample))
if (!file.exists(ref_path)) ref_path <- file.path("data", "lcmm_ref.RDS")
ref <- readRDS(ref_path)
message("mpjlcmm reference: ", ref_path)
source("link-data.R")
paths <- set_names(file.path("fits", sprintf("lcjm_%s_%s.RDS", links, sample)), links)
fits <- map(paths[file.exists(paths)], readRDS)
stopifnot(length(fits) > 0)
J <- length(ref$theta); K <- nrow(ref$theta[[1]]); Q <- ncol(ref$theta[[1]])
outcome_names <- c(Z1 = "Hippocampal atrophy", Z2 = "Amyloid PET", Z3 = "Tau PET", Z4 = "Memory",
  Z5 = "Executive function")[ref$outcomes]

post_mean <- function(f, var) {
  s <- f$summary %>% filter(str_starts(variable, paste0(var, "\\[")))
  setNames(s$mean, s$variable)
}
ref_vec <- function() {
  th <- unlist(map(seq_len(J), function(j) map(seq_len(K), function(k) map(seq_len(Q), function(q)
    set_names(ref$theta[[j]][k, q], sprintf("theta[%d,%d,%d]", j, k, q))))))
  bx <- unlist(map(seq_len(J), function(j) map(seq_along(ref$x_cols), function(p)
    set_names(ref$beta_x[p, j], sprintf("beta_x[%d,%d]", p, j)))))
  gm <- unlist(map(seq_len(K - 1), function(k) map(seq_along(ref$memb_cols), function(p)
    set_names(ref$gamma[p, k], sprintf("gamma[%d,%d]", p, k)))))
  c(th, bx, gm, set_names(ref$sigma_y, sprintf("sigma_y[%d]", seq_len(J))),
    set_names(ref$sd_int, sprintf("sd_int[%d]", seq_len(J))),
    set_names(ref$sd_slp, sprintf("sd_slp[%d]", seq_along(ref$sd_slp))),
    set_names(ref$rho, sprintf("rho[%d]", seq_along(ref$rho))))
}

# 1. validation ----
for (nm in intersect(c("none", "none_int"), names(fits))) {
  r <- ref_vec()
  v <- fits[[nm]]$summary %>% filter(variable %in% names(r)) %>%
    mutate(lcmm = r[variable], z = (mean - lcmm) / sd, group = sub("\\[.*", "", variable))
  cat(sprintf("\n== Validation: link = %s vs mpjlcmm ==\n", nm))
  print(v %>% group_by(group) %>%
    summarise(n = n(), max_abs_diff = max(abs(mean - lcmm)), max_abs_z = max(abs(z)),
      max_rhat = max(rhat), min_ess = min(ess_bulk), .groups = "drop"), n = 20)
  cat("Largest discrepancies (|posterior mean - mpjlcmm| / posterior SD):\n")
  print(v %>% arrange(desc(abs(z))) %>% select(variable, lcmm, mean, sd, z, rhat) %>% head(10))
}

# 2. dropout ----
for (nm in intersect(c("class", "class_int", "re", "re_int", "re_entry_int", "abs_entry_int"), names(fits))) {
  cat(sprintf("\n== Dropout hazard, link = %s ==\n", nm))
  print(fits[[nm]]$summary %>% filter(str_detect(variable, "^(log_lambda|log_rho|beta_w|alpha)")) %>%
    select(variable, mean, sd, q5, q95, rhat, ess_bulk))
  if (link_base(nm) == "re") {
    a <- fits[[nm]]$summary %>% filter(str_starts(variable, "alpha"))
    cat("Association: hazard ratio (90% interval); per SD of the random effect for re,",
      "per unit of the outcome (per year for slopes) otherwise\n")
    print(tibble(term = assoc_labels[[nm]], HR = exp(a$mean), lo = exp(a$q5), hi = exp(a$q95)) %>%
      mutate(across(where(is.double), ~ round(.x, 2))))
  }
}

# 3. classes ----
cat("\n== Classes ==\n")
cls <- imap_dfr(fits, function(f, nm) tibble(link = nm, id = f$ids, k = max.col(f$class_prob, "first")))
print(cls %>% count(link, k) %>% pivot_wider(names_from = k, values_from = n, names_prefix = "class "))
cat("Agreement with the mpjlcmm modal class:\n")
print(cls %>% inner_join(ref$class, by = "id") %>% group_by(link) %>% summarise(agreement = mean(k == class)))
for (nm in names(fits)) {
  cat(sprintf("Cross-tab mpjlcmm (rows) vs link = %s:\n", nm))
  print(with(cls %>% filter(link == nm) %>% inner_join(ref$class, by = "id"), table(class, k)))
}
curves <- function(f) {
  ages <- seq(55, 90, by = 1)
  B <- cbind(1, matrix(as.numeric(predict(ref$age_basis, ages - ref$age_center)), ncol = Q - 1))
  m <- post_mean(f, "theta")
  map_dfr(seq_len(J), function(j) map_dfr(seq_len(K), function(k) {
    th <- m[sprintf("theta[%d,%d,%d]", j, k, seq_len(Q))]
    tibble(outcome = outcome_names[j], k = k, age = ages, Q = pnorm(drop(B %*% th)))
  }))
}
base_nm <- intersect(c("none_int", "none"), names(fits))[1]   # none_int mixes; sampled none did not
if (!is.na(base_nm) && length(fits) > 1) {
  base <- curves(fits[[base_nm]])
  for (nm in setdiff(names(fits), base_nm)) {
    cat(sprintf("Largest class-curve difference vs link = %s (Q scale, ages 55-90), link = %s:\n", base_nm, nm))
    print(curves(fits[[nm]]) %>% inner_join(base, by = c("outcome", "k", "age"), suffix = c("", "_none")) %>%
      group_by(outcome, k) %>% summarise(max_abs_dQ = round(max(abs(Q - Q_none)), 3), .groups = "drop") %>%
      pivot_wider(names_from = k, values_from = max_abs_dQ, names_prefix = "class "))
  }
}

# 4. label switching ----
cat("\n== Class intercepts at age_center by chain (label switching shows as disagreement) ==\n")
for (nm in names(fits)) {
  vars <- sprintf("theta[%d,%d,1]", rep(seq_len(J), each = K), rep(seq_len(K), J))
  m <- apply(subset_draws(fits[[nm]]$draws, variable = vars), c(2, 3), mean)
  cat("link =", nm, "\n"); print(round(t(m), 2))
}
