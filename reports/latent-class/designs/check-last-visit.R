# Out-of-sample check: predict each participant's last observation of each
# outcome from their earlier data, for mpjlcmm design fits.
#
# For every participant x outcome with 2+ observations the last one is held
# out. A participant's class probabilities come from their membership
# covariates and all their remaining observations (every outcome); within a
# class the outcome's observations are jointly Gaussian with the random
# effects (and, for -bm, the Brownian motion) integrated out, so the held-out
# value has a Gaussian predictive distribution given the earlier ones. The
# prediction is the class mixture of these. Scores per held-out value:
#   lpd   log predictive density (higher is better; paired differences
#         between designs on the same held-out values)
#   pit   predictive CDF at the observed value; central 50% / 90% interval
#         coverage = share with |pit - 0.5| < 0.25 / 0.45
#   z     (observed - predictive mean) / predictive SD
#   class_rest  modal class given the retained data only (for stratifying
#         without conditioning on the held-out value)
# by outcome and by the gap between the held-out visit and the one before.
# Parameters are the fits' estimates from all data (the held-out values were
# in the fit), but no participant-level quantity uses them: random effects,
# Brownian motion and class are integrated given the earlier data only. With
# ~100 parameters and ~110,000 observations the leak through the parameters
# is small, and the same for every design.
# No models are fitted.
#
# Run from reports/latent-class/:
#   Rscript designs/check-last-visit.R [design ...]
# Saves designs/ppc/last-visit_K3.RDS.

args <- commandArgs(trailingOnly = TRUE)
designs <- if (length(args)) args else
  c("ns2-cur-age", "ns2-cur-age-uds", "ns2-cur-age-udsc-nwg", "ns2-cur-age-udsc-nwg-bm")
K <- 3

qmd_r <- tempfile(fileext = ".R")
invisible(knitr::purl("lcmm-clariti-model-comparison.qmd", output = qmd_r, quiet = TRUE))
code <- readLines(qmd_r)
suppressMessages(eval(parse(text = code[seq_len(grep("stage1-fit", code)[1] - 1)])))
source(file.path("designs", "design-helpers.R"))
source(file.path("designs", "ppc-design.R"))
wide_qz <- add_membership_columns(wide_qz) %>% add_uds_column(ddl_qz)
options(width = 160)

# hold_out = FALSE keeps every observation and returns the marginal
# log-likelihood instead (equals fit$loglik: a check of the computation).
last_visit_scores <- function(fit, d, K, hold_out = TRUE) {
  list2env(design_setup(fit, d, K), environment())
  log_pi <- log(class_probs(fit, d, K, person))   # participants x K
  y <- long$Z; m_all <- mu_k + fixed_common       # rows x K
  row1 <- which(first)
  ll_rest <- matrix(0, nrow(person), K)           # log-likelihood of the retained data
  held <- vector("list", nblock)
  for (b in seq_len(nblock)) {
    rr <- row1[b] + 0:(n_b[b] - 1); n <- length(rr); p <- par[[block_j[b]]]
    X <- cbind(1, long$age_c[rr])[, seq_len(ncol(p$Sigma)), drop = FALSE]
    tt <- long$t_entry[rr]
    BM <- p$sw^2 * outer(tt, tt, pmin)
    keep <- if (n >= 2 && hold_out) seq_len(n - 1) else seq_len(n)
    mc <- vc <- numeric(K)
    for (k in seq_len(K)) {
      V <- X %*% (p$Sigma * p$w[k]^2) %*% t(X) + BM + diag(p$sigma^2, n)
      r <- y[rr] - m_all[rr, k]
      Vk <- V[keep, keep, drop = FALSE]; L <- chol(Vk)
      u <- backsolve(L, r[keep], transpose = TRUE)
      ll_rest[long$i[rr[1]], k] <- ll_rest[long$i[rr[1]], k] -
        sum(log(diag(L))) - 0.5 * sum(u^2) - 0.5 * length(keep) * log(2 * pi)
      if (n >= 2 && hold_out) {
        a <- backsolve(L, V[keep, n], transpose = TRUE)   # L^-T V_en
        mc[k] <- m_all[rr[n], k] + sum(a * u)
        vc[k] <- V[n, n] - sum(a^2)
      }
    }
    if (n >= 2 && hold_out) held[[b]] <- list(i = long$i[rr[1]], j = block_j[b], y = y[rr[n]], mc = mc, vc = vc,
      gap = long$age[rr[n]] - long$age[rr[n - 1]], n_prior = n - 1)
  }
  lw <- log_pi + ll_rest
  if (!hold_out) { mx <- apply(lw, 1, max); return(sum(mx + log(rowSums(exp(lw - mx))))) }
  wcls <- exp(lw - apply(lw, 1, max)); wcls <- wcls / rowSums(wcls)
  held <- held[!vapply(held, is.null, logical(1))]
  map_dfr(held, function(h) {
    w <- wcls[h$i, ]; s <- sqrt(h$vc)
    m <- sum(w * h$mc); v <- sum(w * (h$vc + h$mc^2)) - m^2
    tibble(id = person$id[h$i], j = h$j, gap = h$gap, n_prior = h$n_prior, y = h$y,
      lpd = log(sum(w * dnorm(h$y, h$mc, s))), pit = sum(w * pnorm(h$y, h$mc, s)),
      z = (h$y - m) / sqrt(v), pred_sd = sqrt(v), class_rest = which.max(w))
  }) %>% mutate(Outcome = c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory",
    "Executive function")[specs$outcome[j]])
}

res <- map_dfr(set_names(designs), function(id) {
  t0 <- Sys.time()
  out <- last_visit_scores(readRDS(design_fit_path(id, K)), parse_design(id), K)
  message(sprintf("%s: %d held-out values, %s", id, nrow(out), format(round(Sys.time() - t0, 1))))
  out
}, .id = "design") %>%
  mutate(design = factor(design, designs),
    Outcome = factor(Outcome, c("Hippocampal atrophy", "Amyloid PET", "Tau PET", "Memory", "Executive function")),
    gap_bin = cut(gap, c(0, 1.5, 3, Inf), labels = c("<1.5 y", "1.5-3 y", "3+ y")))
dir.create(ppc_dir, showWarnings = FALSE, recursive = TRUE)
saveRDS(res, file.path(ppc_dir, sprintf("last-visit_K%d.RDS", K)))

ref <- tail(designs, 1)
cat("\n== Mean log predictive density per held-out value; difference from", ref,
  "(paired, SE), positive = better than", ref, "\n")
paired <- res %>% select(design, Outcome, id, lpd) %>%
  left_join(res %>% filter(design == ref) %>% select(Outcome, id, lpd_ref = lpd), by = c("Outcome", "id"))
print(paired %>% group_by(Outcome, design) %>%
  summarise(n = n(), lpd = mean(lpd), diff = mean(lpd - lpd_ref), se = sd(lpd - lpd_ref) / sqrt(n()),
    sum_diff = sum(lpd - lpd_ref), .groups = "drop") %>%
  mutate(cell = if_else(design == ref, sprintf("%.3f", lpd), sprintf("%.3f (%+.3f, %.3f; sum %+.0f)", lpd, diff, se, sum_diff))) %>%
  select(Outcome, n, design, cell) %>% pivot_wider(names_from = design, values_from = cell) %>% as.data.frame(),
  right = FALSE, row.names = FALSE)
cat("\nTotal over outcomes, difference in summed lpd from", ref, "\n")
print(paired %>% group_by(design) %>% summarise(sum_diff = round(sum(lpd - lpd_ref), 1),
  se = round(sqrt(n()) * sd(lpd - lpd_ref), 1), .groups = "drop") %>% as.data.frame(), row.names = FALSE)

cat("\n== Calibration: central 50% / 90% interval coverage and SD of z (ideal 0.50 / 0.90 / 1.00)\n")
cal <- function(x) sprintf("%.2f / %.2f / %.2f", mean(abs(x$pit - 0.5) < 0.25), mean(abs(x$pit - 0.5) < 0.45), sd(x$z))
print(res %>% group_by(Outcome, design) %>% group_modify(~ tibble(cell = cal(.x))) %>% ungroup() %>%
  pivot_wider(names_from = design, values_from = cell) %>% as.data.frame(), right = FALSE, row.names = FALSE)

cat("\n== By gap to the previous visit: mean lpd difference from", ref, "(SE), and", ref, "90% coverage\n")
print(paired %>% left_join(res %>% filter(design == ref) %>% select(Outcome, id, gap_bin, pit), by = c("Outcome", "id")) %>%
  filter(design != ref) %>% group_by(Outcome, gap_bin, design) %>%
  summarise(n = n(), cell = sprintf("%+.3f (%.3f)", mean(lpd - lpd_ref), sd(lpd - lpd_ref) / sqrt(n())),
    cov90_ref = round(mean(abs(pit - 0.5) < 0.45), 2), .groups = "drop") %>%
  pivot_wider(names_from = design, values_from = cell) %>% as.data.frame(), right = FALSE, row.names = FALSE)
